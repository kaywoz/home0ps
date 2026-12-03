# home0ps security design (global baseline)

Shared controls for every home0ps system. Each host role adds its own summary in [`security/`](security/) covering only what differs: exposed services, exemptions, role-specific risks.

> **Standard:** every system and service is covered by this file plus its role file (risk → control, accepted risks, open issues). Update them **in the same change** that alters the system. Goal: feed the factual parts automatically from scan results and config (kaywoz/home0ps#102).

| Role | Summary |
|---|---|
| Monitoring host (Intel N305) | [`security/monitoring.md`](security/monitoring.md) |
| Apps (apps stack on the homenas) | [`security/homenas.md`](security/homenas.md); the earlier apps host/VM design is in [`archive/security/apps.md`](archive/security/apps.md) |
| Homenas (MOS NAS) | [`security/homenas.md`](security/homenas.md) |
| Honeypot (untrusted, not home0ps production; Hetzner server retired 2026-11-12, moving to HOSTKEY) | [`security/honeypot.md`](security/honeypot.md) |
| Lab (XCP-ng) | `security/lab.md` — later, not home0ps production |

## Access model

Two independent planes:

- **Admin plane: Tailscale.** Admin UIs are Tailscale Services (`svc:<app>` on 443, `ts.net` certs), reachable only through explicit grants in `iac/tailscale/policy.hujson`. Tailscale is also the break-glass path.
- **User plane: Cloudflare Tunnel + Access.** User-facing apps sit behind outbound-only `cloudflared` connectors next to the apps, with Access in front.

## Network exposure

| Risk | Control |
|---|---|
| Lateral movement between systems | UniFi zone-based firewall: each network is its own zone with internet-only egress; only admin stations reach all zones |
| Services reachable from LAN/internet | Containers publish on `127.0.0.1` only; admin UIs via Tailscale Services, user apps via Cloudflare Tunnel |
| Over-broad tailnet access | Per-service and per-flow grants, tag-based identities, ACL `tests` run on every policy PR |
| Policy mistakes | Policy in git, `test` job gates every PR; merge = deploy (no approver, by choice) |
| Personal data or device names published by AI-assisted changes | Rules in `CLAUDE.md` §4, plus the `pii-guard` Claude Code hook (`.claude/hooks/`): blocks Claude's `git push`, `gh pr`/`gh issue` and GitHub writes that contain a `-y` device name, an email address or a word from a local private list. Claude only; commits made outside Claude are not checked |

## Authentication

| Risk | Control |
|---|---|
| SSH brute force | Keys only, no root, no passwords, no forwarding |
| Tailscale SSH | Only privusers (no tagged sources), only the admin account, never `root` (`sudo` on the host), `check` re-auth every 24h; enabled per host with `tailscale set --ssh`; sshd stays as break-glass; `sshTests` in the policy |
| Access after reaching the tailnet | Every app has its own login; tailnet access alone grants nothing |
| Attacker-created accounts | Self-registration disabled in every app |
| One login per admin UI, phishing-resistant | Pocket ID (passkeys only) is the one OIDC provider for admin UIs; apps without a usable login sit behind Tinyauth, which signs in only via Pocket ID. Both tier 0 on the homenas, beside Arcane ([`security/homenas.md`](security/homenas.md)) |

## Containment (container standard)

| Risk | Control |
|---|---|
| Container escape to root | `userns-remap` daemon-wide; exemptions only where technically required, listed per role. **Homenas: no remap** (Docker as MOS ships it; root containers named per role, kaywoz 2026-11-17) |
| Privilege escalation, persistence | Non-root `user`, `read_only` + `tmpfs`, `cap_drop: [ALL]`, `no-new-privileges` (also daemon-wide) |
| App-to-app spread | One bridge network per app; `internal: true` where possible; `icc: false` |
| Docker control via tooling | Only `docker-socket-proxy` mounts `docker.sock`, `POST=0` — except Arcane on the homenas, tier 0, full local socket ([`security/homenas.md`](security/homenas.md)) |
| Resource exhaustion | `mem_limit`, `pids_limit` on every container |

## Platform

| Risk | Control |
|---|---|
| Known vulnerabilities | `unattended-upgrades` with automatic reboot |
| Kernel exploitation / info leaks | `kptr_restrict=2`, `dmesg_restrict=1`, `unprivileged_bpf_disabled=1`, `rp_filter=1` |
| Unused attack surface | Unneeded packages purged per role |

## Secrets

| Risk | Control |
|---|---|
| Leak via repository | `.env`, `*.env`, secret YAML, private keys and Terraform state are gitignored; only `*.example` templates are committed |
| Leak via files on hosts | Secret files `600`, owned by the container's host UID (remapped where remap is used) |
| Exposure via `docker inspect` | Secrets as files where the app supports it |
| Exposed credentials | Rotate after any disclosure — open: kaywoz/home0ps#114 |

## Detection and integrity

| Risk | Control |
|---|---|
| Log loss / tampering | Persistent journal (capped, 30 days), Forward Secure Sealing, verification key off-host |
| Blind spots | Docker `journald` log driver: one journal covers host and containers |
| Evidence loss on compromise | **Accepted gap** while off-box shipping is benched (kaywoz/home0ps#207): logs stay in each host's journal only. Sealing shows tampering, not deletion of the whole journal. Replacement planned in kaywoz/home0ps#180 |
| Unnoticed problems | Alerts to Slack (cloud, so delivery doesn't depend on any home0ps host) — kaywoz/home0ps#115 |

## Recovery

| Risk | Control |
|---|---|
| Slow or inconsistent rebuild | Hardening scripts with `--verify`, rebuild checklists, compose and IaC in git |
| Persistence after compromise | Rebuild, never clean; restore data; rotate all secrets |

## Improbable risks

| Risk | Control |
|---|---|
| Someone utters the forbidden word (`sudo !!`) at Sunday brunch, summoning the Dogcat of Unscheduled Maintenance, which halts every container and demands a towel | The Dogcat is unionised and contractually barred from working Sundays, and only answers requests signed with a hardware key. A towel has been left lying around for it; whoever picks it up trips the alarm. (The towel is a **canary token**; its location is deliberately not recorded anywhere in git — kaywoz/home0ps#104.) |

## Accepted risks (all systems)

- No off-box copy of logs (no shipping today; plan in kaywoz/home0ps#180): a compromised host can delete its own journal.
- Images on `:latest`: unvetted upstream changes (compensated by Diun kaywoz/home0ps#101 and Trivy kaywoz/home0ps#102).
- Some apps only take secrets as env vars (visible via `docker inspect` / the socket proxy).
- Slack sees alert text: alerts carry host/service/state only. Webhook URLs are bearer secrets.

## Open issues

- Vulnerability scanning feeding these summaries — kaywoz/home0ps#102
- Canary token — kaywoz/home0ps#104
- Rotate credentials exposed during planning — kaywoz/home0ps#114
- Automated summary upkeep: derive exposed services, exemptions and images from `compose.yaml`, `daemon.json` and the Tailscale policy, so drift is detected rather than discovered
