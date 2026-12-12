#!/usr/bin/env python3
"""gatus-render.py: Gatus checks from git (gatus/checks.toml says what and how).

  gatus-render.py --src REPO --check                 CI: inputs parse, every service and record is
                                                     checked or skipped; exit 1 otherwise
  gatus-render.py --src REPO --suffix TAILNET.ts.net [--peers STATUS.json]
                                                     print services.yaml for Gatus to stdout; with
                                                     --peers, also ICMP checks for every tailnet peer
                                                     an ICMP grant from tag:monitoring covers

REPO is a home0ps tree (checkout or extracted archive). The tailnet suffix is never in git: the
monitoring host passes its MagicDNS suffix at run time (gatus-sync.sh, CLAUDE.md §8).
Stdlib only (Python 3.11+, tomllib).
"""
import argparse
import ipaddress
import json
import pathlib
import re
import sys
import tomllib

SERVICES_YAML = "iac/tailscale-services/services.yaml"
SERVICES_TF = "iac/tailscale-services/services.tf"
POLICY = "iac/tailscale/policy.hujson"
CHECKS = "docker-compose/monitoring/gatus/checks.toml"
WEB_TYPES = {"A", "AAAA", "CNAME"}


def services(root):
    """{name (without svc:): comment}: the registry YAML if present, else the services.tf map."""
    y = root / SERVICES_YAML
    if y.exists():   # flat map under "services:", one `name: "comment"` per line
        names, inside = {}, False
        for line in y.read_text().splitlines():
            if re.match(r"^services:\s*(#.*)?$", line):
                inside = True
                continue
            if inside and re.match(r"^\S", line):
                break
            m = re.match(r'^\s+"?([a-z0-9-]+)"?\s*:\s*"?([^"#]*)"?', line) if inside else None
            if m:
                names[m.group(1)] = m.group(2).strip()
        return names
    text = (root / SERVICES_TF).read_text()
    m = re.search(r"services\s*=\s*\{(.*?)\n\s*\}", text, re.S)
    if not m:
        sys.exit(f"{SERVICES_TF}: no `services = {{ ... }}` map")
    return dict(re.findall(r'^\s*"?([a-z0-9-]+)"?\s*=\s*"([^"]*)"', m.group(1), re.M))


def hujson(text):
    """HuJSON -> JSON: drop // and /* */ comments outside strings, then trailing commas."""
    out, i, n, in_str = [], 0, len(text), False
    while i < n:
        c = text[i]
        if in_str:
            out.append(c)
            if c == "\\":
                out.append(text[i + 1]); i += 1
            elif c == '"':
                in_str = False
        elif c == '"':
            in_str = True; out.append(c)
        elif text.startswith("//", i):
            while i < n and text[i] != "\n":
                i += 1
            continue
        elif text.startswith("/*", i):
            i = text.index("*/", i) + 2
            continue
        else:
            out.append(c)
        i += 1
    return json.loads(re.sub(r",(\s*[}\]])", r"\1", "".join(out)))


def granted(root):
    """svc:<name> that tag:monitoring may reach on tcp:443, from the policy's grants."""
    ok = set()
    for g in hujson((root / POLICY).read_text()).get("grants", []):
        if "tag:monitoring" not in g.get("src", []):
            continue
        if not any(p in ("*", "tcp:*", "tcp:443") for p in g.get("ip", [])):
            continue
        ok |= {d[4:] for d in g.get("dst", []) if d.startswith("svc:")}
    return ok


def icmp_targets(root):
    """dst entries of tag:monitoring grants that allow ICMP (tags, hosts aliases, IPs/CIDRs, "*")."""
    pol = hujson((root / POLICY).read_text())
    hosts, out = pol.get("hosts", {}), set()
    for g in pol.get("grants", []):
        if "tag:monitoring" in g.get("src", []) and any(p in ("*", "icmp:*") for p in g.get("ip", [])):
            out |= {hosts.get(d, d) for d in g.get("dst", []) if not d.startswith("svc:")}
    return out


def pinged(peer, targets, extra, skip_tags):
    """A tailnet peer is pinged when an ICMP grant covers it and it is infrastructure: a tagged peer
    (user devices such as phones are untagged and sleep), or an address listed under [hardware] hosts."""
    tags, ips = set(peer.get("Tags") or []), set(peer.get("TailscaleIPs") or [])
    if tags & skip_tags:
        return False
    if not (tags or ips & extra):
        return False
    if "*" in targets or tags & targets or ips & targets:
        return True
    for ip in ips:
        for t in targets:
            try:
                if ipaddress.ip_address(ip) in ipaddress.ip_network(t, strict=False):
                    return True
            except ValueError:
                pass
    return False


def records(root, zone):
    """(name, type, proxied, content) per cloudflare_dns_record in records_<zone>.tf."""
    path = root / f"iac/cloudflare/records_{zone}.tf"
    text = path.read_text()
    blocks = re.findall(r'^resource "cloudflare_dns_record" "[^"]+" \{\n(.*?)^\}', text, re.S | re.M)
    total = text.count('resource "cloudflare_dns_record"')
    if len(blocks) != total:
        sys.exit(f"{path}: parsed {len(blocks)} of {total} records")
    out = []
    for b in blocks:
        f = dict(re.findall(r'^\s*(\w+)\s*=\s*"?([^"\n]*?)"?\s*$', b, re.M))
        name = zone if f.get("name", "@") == "@" else f"{f['name']}.{zone}"
        out.append((name, f.get("type", ""), f.get("proxied") == "true", f.get("content", "")))
    return out


def plan(root, peers=None):
    """(endpoints, errors). Endpoints carry a {suffix} placeholder for tailnet URLs.
    peers: `tailscale status --json` of the monitoring host (only on the host; names never in git)."""
    cfg = tomllib.loads((root / CHECKS).read_text())
    skip, over = cfg.get("skip", {}), cfg.get("override", {})
    tn, pub = cfg["tailnet"], cfg["public"]
    eps, errors, seen = [], [], set()

    def ep(key, name, group, url, base, extra=None, desc=""):
        seen.add(key)
        o = over.get(key, {})
        e = {"name": name, "group": group, "url": url + o.get("url-path", ""), "key": key,
             "interval": base["interval"], "conditions": o.get("conditions", base["conditions"]),
             "description": desc}
        e.update(extra or {})
        eps.append(e)

    have = granted(root)
    svcs = services(root)
    for s, comment in svcs.items():
        key = f"svc:{s}"
        if s in have:
            ep(key, s, "tailnet", f"https://{s}.{{suffix}}", tn,
               {"client": {"dns-resolver": tn["dns-resolver"]}} if tn.get("dns-resolver") else None,
               f"svc:{s}: {comment}" if comment else f"svc:{s}")
        elif key not in skip:
            errors.append(f"{key}: no tag:monitoring tcp:443 grant in {POLICY} and no [skip] entry in {CHECKS}")

    for zone in pub["zones"]:
        for name, typ, proxied, content in records(root, zone):
            if any(label.startswith("_") for label in name.split(".")):
                continue
            if typ == "MX":
                ep(name + "#mx", f"{name} MX", "public", pub["nameserver"],
                   {"interval": pub["interval"],
                    "conditions": ["[DNS_RCODE] == NOERROR", f"[BODY] == {content.rstrip('.')}."]},
                   {"dns": {"query-name": name, "query-type": "MX"}}, f"mail for {name} (MX)")
            elif typ in WEB_TYPES and name not in skip and (proxied or name in over):
                ep(name, name, "public", f"https://{name}", pub, None, f"public site {name}")
            elif typ in WEB_TYPES and name not in skip:
                errors.append(f"{name}: unproxied {typ} record: add an [override] (to check it) or a [skip] entry in {CHECKS}")

    hw = cfg.get("hardware", {})
    targets = icmp_targets(root)
    aliases = hujson((root / POLICY).read_text()).get("hosts", {})
    extra = set()
    for h in hw.get("hosts", []):
        if h in aliases:
            extra.add(aliases[h])
        else:
            errors.append(f"[hardware] hosts: {h} is not in the policy's hosts list")
    skip_tags = set(hw.get("skip-tags", []))
    st = peers or {}
    # the monitoring host itself is under "Self", not "Peer"; pinging its own address needs no grant
    nodes = [(p, targets) for p in st.get("Peer", {}).values()] + ([(st["Self"], {"*"})] if st.get("Self") else [])
    for peer, tg in sorted(nodes, key=lambda n: n[0].get("HostName", "")):
        v4 = [ip for ip in peer.get("TailscaleIPs") or [] if ":" not in ip]
        if v4 and pinged(peer, tg, extra, skip_tags):
            name = peer.get("HostName") or v4[0]
            ep(f"peer:{name}", name, "hardware", f"icmp://{v4[0]}",
               {"interval": hw.get("interval", "2m"), "conditions": ["[CONNECTED] == true"]},
               None, f"tailnet device {name} not answering ping")

    # maintenance windows: no alerts while a planned job stops services (e.g. the homenas backup)
    for w in cfg.get("maintenance", []):
        for key in w.get("checks", []):
            if key not in seen:
                errors.append(f"[[maintenance]] {w.get('name')}: {key} matches no check")
        win = {k: w[k] for k in ("start", "duration") if k in w}
        if w.get("every"):
            win["every"] = w["every"]
        if set(win) < {"start", "duration"}:
            errors.append(f"[[maintenance]] {w.get('name')}: start and duration are required")
        for e in eps:
            if e["key"] in w.get("checks", []) or e["group"] in w.get("groups", []):
                e.setdefault("maintenance", []).append(win)

    for key in skip:
        if key in seen:
            print(f"note: {key} is checked; its [skip] entry can go", file=sys.stderr)
    for key in over:
        if key not in seen:
            errors.append(f"[override.\"{key}\"] in {CHECKS} matches no check")
    return eps, errors


def gatus_key(group, name):
    """Gatus's endpoint key (config/key/key.go): <group>_<name>, lowercased, separators replaced by -."""
    def san(v):
        v = v.strip().lower()
        for c in "/_.,  #+&":
            v = v.replace(c, "-")
        return v
    return f"{san(group)}_{san(name)}"


def q(v):
    return json.dumps(v)   # a JSON string is a valid YAML double-quoted scalar


def yaml(eps, suffix, timezone, reminder):
    lines = ["# GENERATED by gatus-render.py from home0ps main: don't edit (gatus-sync.sh replaces it)",
             "endpoints:"]
    for e in eps:
        lines += [f"  - name: {q(e['name'])}", f"    group: {q(e['group'])}",
                  f"    url: {q(e['url'].replace('{suffix}', suffix))}", f"    interval: {e['interval']}"]
        for k in ("client", "dns"):
            if k in e:
                lines.append(f"    {k}:")
                lines += [f"      {sk}: {q(sv)}" for sk, sv in e[k].items()]
        lines.append("    conditions:")
        lines += [f"      - {q(c)}" for c in e["conditions"]]
        if e.get("maintenance"):
            lines.append("    maintenance-windows:")
            for w in e["maintenance"]:
                lines += [f"      - start: {q(w['start'])}", f"        duration: {w['duration']}",
                          f"        timezone: {q(timezone)}"]
                if w.get("every"):
                    lines.append(f"        every: [{', '.join(w['every'])}]")
        lines += ["    alerts:", "      - type: slack"]
        if e.get("description"):
            lines.append(f"        description: {q(e['description'])}")
        if reminder:
            lines.append(f"        minimum-reminder-interval: {q(reminder)}")
    return "\n".join(lines) + "\n"


def main():
    a = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    a.add_argument("--src", required=True, type=pathlib.Path)
    a.add_argument("--suffix", help="tailnet MagicDNS suffix, e.g. example.ts.net")
    a.add_argument("--check", action="store_true")
    a.add_argument("--list", metavar="GROUPS",
                   help="comma-separated groups: print [{group, name, key}] as JSON (badges; no hardware)")
    a.add_argument("--timezone", default="UTC",
                   help="IANA zone for maintenance windows: the monitoring host's own (gatus-sync.sh)")
    a.add_argument("--peers", type=pathlib.Path, help="`tailscale status --json` output: ICMP checks for granted peers")
    args = a.parse_args()
    peers = json.loads(args.peers.read_text()) if args.peers else None
    eps, errors = plan(args.src, peers)
    for e in errors:
        print(f"error: {e}", file=sys.stderr)
    if errors:
        sys.exit(1)
    if args.list:
        groups = set(args.list.split(","))
        if "hardware" in groups:
            sys.exit("--list: hardware is never published (device names)")
        print(json.dumps([{"group": e["group"], "name": e["name"], "key": gatus_key(e["group"], e["name"])}
                          for e in eps if e["group"] in groups], indent=1))
        return
    if args.check:
        n = {g: sum(e["group"] == g for e in eps) for g in ("tailnet", "public", "hardware")}
        print(f"ok: {n['tailnet']} tailnet, {n['public']} public, {n['hardware']} hardware checks")
        for e in eps:
            print(f"  {e['group']:8} {e['name']}")
        return
    if not args.suffix or not re.fullmatch(r"[a-z0-9.-]+\.ts\.net", args.suffix):
        sys.exit("--suffix: a MagicDNS suffix (*.ts.net) is required to render")
    if not re.fullmatch(r"[A-Za-z0-9_+/-]+", args.timezone):
        sys.exit("--timezone: an IANA zone name, e.g. Area/City")
    reminder = tomllib.loads((args.src / CHECKS).read_text()).get("alerts", {}).get("reminder", "")
    sys.stdout.write(yaml(eps, args.suffix, args.timezone, reminder))


if __name__ == "__main__":
    main()
