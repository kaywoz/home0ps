<p align="center"><img src="files/pix/krypinet-logo-small.PNG" alt="krypi.net logo" width="180"></p>

<h1 align="center">home0ps</h1>

Personal home-lab and home-ops repo: Docker Compose service stacks, infrastructure-as-code (OpenTofu), bootstrap/provisioning scripts, and supporting diagrams for a self-hosted environment.

![Static Badge](https://img.shields.io/badge/Free_&_Open_source-GPL_V3-green)

![home0ps status](https://raw.githubusercontent.com/kaywoz/home0ps/badges/status.svg)

Service health from Gatus, refreshed up to hourly; GitHub's scheduler can skip hours ([per-check badges](https://github.com/kaywoz/home0ps/tree/badges)).

> [!IMPORTANT]
> The content of this repository is provided "as is", with no guarantee that the information is complete or error-free.
> The techniques and tools discussed here come with inherent risks.
> The author takes absolutely no responsibility for possible consequences due to the use of the related software.

## Design principles

- **kiss** (because I always overcomplicate everything)
- **self-hosted within reason** (take the hardware as far as it goes, reach out to cloud when there is a determined need)
- **privacy first** (software should honor privacy, encrypt everything)
- **cloud-agnostic** (cheapest and best is the way to go)
- **secure** (authentication, zero-trust, encryption, logging, backup etc)
- **container-first** (for deployability, transferability etc.)
- **accessible** (usability wherever I'm at)
- **monitored** (monitoring, alerting, tracking, the good stuff)

## Repository layout

| Path              | What's in it                                                                                           |
|-------------------|---------------------------------------------------------------------------------------------------------|
| `docker-compose/` | Active service stacks, one subfolder per stack with its own `compose.yaml`; [`CONTAINERS.md`](docker-compose/CONTAINERS.md) registers every container name; retired stacks are in `archive/docker-compose/` |
| `iac/`            | Infrastructure as code, one folder per area: `iac/hetzner/`, `iac/cloudflare/`, `iac/tailscale/`, `iac/tailscale-services/` (see below) |
| `.github/workflows/` | One path-scoped deploy pipeline per `iac/` area, plus `build-mediasort.yml` (builds the media classifier image to ghcr.io), `lint-compose.yml` (compose lint gate, bind mounts only), `retired-pr.yml`, `retired-issues.yml` and `retired-sweep.yml` (retired-references checks on PRs and issues, plus a weekly sweep), `readme-weekly.yml` (weekly README refresh), `check-gatus.yml` (renders the Gatus checks from git on PRs, read-only), `publish-badges.yml` (hourly Gatus health badges for this README, over the tailnet as an ephemeral `tag:ci` node), and `storadera-cleanup.yml` (weekly removal of old object versions in the off-site S3 bucket, with a guard against mass changes)     |
| `config-files/`   | Bootstrap/setup scripts and dotfiles for `linux` and `win` hosts (the Pi build is archived in `archive/config-files/rpi/`); `ubuntu/` (`baseline.sh` for every Ubuntu or Debian host, `docker-host.sh` for Docker hosts, `beszel-agent.sh` hardens a native Beszel agent, `monitoring-stack.sh` lays out, serves and verifies the monitoring stack, `gatus-sync.sh` renders the Gatus checks from `main` every 15 min, `homelable-sync.sh` runs Homelable's daily git sync, `kopia-backup.sh` sets up append-only Kopia backups to the homenas; curl-able, `--dry-run`/`--verify`/`--only`/`--skip`; both also run inside unprivileged LXC guests); `mos/` (`arcane-stack.sh`, `infra-stack.sh`, `apps-stack.sh` and `storage-stack.sh` prepare, serve and verify the homenas Docker stacks, `kopia-backup.sh` runs the daily append-only Kopia backup of appdata and the boot stick, `offsite-copy.sh` makes off-site copies 3 (Storage Box) and 4 (S3), `media-mount.sh` keeps the read-only rclone media mount up, `snapraid-run.sh` runs the nightly SnapRAID sync, weekly scrub and restore test, `media-sort.py` moves new downloads into the libraries, `nic-watchdog.sh` clears the onboard NIC's receive wedge, `containers.md` holds the MOS container deploy settings); `unifi/` (`switch-ports.md`, draft switch port plan, not decided); `logging/` (persistent, sealed journald + Docker journald driver, same on every host); `shell/` (`gadz.zsh`, an ephemeral remote-shell helper, and its `install.sh`); `tpot/` (host steps and log export/summary for the LLM honeypot, now torn down) |
| `files/scripts/`  | Standalone install/maintenance scripts (rclone backup, Time Machine snapshot purge, Windows bootstrap); retired ones in `archive/files/scripts/` |
| `files/pix/`, `images/` | Logo and image assets used in this README and in diagrams                                         |
| `d2/`             | [d2](https://d2lang.com/)-format architecture, threat-modeling, and SOC-process diagrams                |
| `archive/`        | Retired docs, diagrams and config (e.g. NetBird), kept for reference and not actively maintained          |
| `CLAUDE.md`, `.claude/rules/`, `.claude/skills/`, `.claude/hooks/`, `MISTAKES.md` | Working rules for AI-assisted changes (area rules load only when that area's files are opened; the PR and board routine and the MOS host steps are skills; hooks check pushes, PRs and GitHub writes for PII, compose edits for lint, and text for retired references), and the log of past mistakes those rules come from |
| `NAMING.md`       | Naming standard: `-y` names for physical hardware (never in git), `<site>-<type><platform><env>-<service>-<GGMM>` for everything logical |

## Services (docker-compose stacks)

| Stack        | Image(s) | What it is |
|--------------|----------|------------|
| `monitoring` | `twinproduction/gatus`, `henrygd/beszel`, `henrygd/beszel-agent`, `amir20/dozzle`, `tecnativa/docker-socket-proxy`, `healthchecks/healthchecks`, `ghcr.io/pouzor/homelable-*` | Hardened monitoring stack: Gatus status page, Beszel hub + local agent, Dozzle log viewer (local host plus remote hosts' read-only socket proxies listed in `.env`; onboarding in [`observed-hosts.md`](docker-compose/monitoring/observed-hosts.md)), Healthchecks job heartbeats, Homelable inventory, network map and docs (scans, UniFi import, MCP, daily git sync), read-only Docker socket proxy. UIs bind to `127.0.0.1` and are published as Tailscale Services (`svc:gatus`, `svc:beszel`, `svc:dozzle`, `svc:healthchecks`, `svc:homelable`, `svc:homelable-mcp`). Host-specific values and generated secrets live in `.env` (see `.env.example`); one-time `*-setup.sh` scripts create them. |

The `homenas` stacks (arcane, infra, apps, media, storage) live under [`docker-compose/homenas/`](docker-compose/homenas/README.md). The media classifier image is built from `docker-compose/homenas/apps/mediasort/` (`build-mediasort.yml`). Retired stacks are archived in `archive/docker-compose/`:

| Stack (`homenas/`) | Image(s) | What it is |
|--------------------|----------|------------|
| `arcane` | `ghcr.io/getarcaneapp/manager` | Arcane alone, run as a MOS stack: the homenas's Docker UI and pull-only git-sync deployer, published as `svc:arcane`. |
| `infra` | `cloudflare/cloudflared`, `ghcr.io/pocket-id/pocket-id`, `ghcr.io/tinyauthapp/tinyauth`, `tecnativa/docker-socket-proxy`, `henrygd/beszel-agent` | An Arcane project: cloudflared, Pocket ID (OIDC with passkeys, `svc:pocket-id`) and Tinyauth (forward-auth via Pocket ID, `svc:tinyauth`); the socket proxy and Beszel agent are off until monitoring is back. |
| `apps` | `ghcr.io/kaywoz/mediasort`, `atuinsh/atuin`, `hedgedoc`, `machines/filestash`, `aptacode/rackpeek`, `junkerderprovinz/cannoncommander`, plus paperless-ngx, Immich and the archivers behind compose profiles | Phase 1 (bridge-only apps) is built and verified; the profile apps aren't deployed yet. |
| `storage` | `kopia/kopia`, `mbentley/timemachine`, `rustfs/rustfs`, `ghcr.io/analogj/scrutiny` (collector, behind a `cron` profile) | Backup server, Time Machine target and S3 storage. |
| `media` | `jellyfin/jellyfin`, `gotson/komga`, `ghcr.io/athombv/homey-shs` | Not deployed yet. |

Earlier stacks were retired to [`archive/docker-compose/`](archive/docker-compose/README.md).

## Architecture

| Role | Hardware | Purpose | Network | Status |
|------|----------|---------|---------|--------|
| Monitoring host | Intel N305 (8 cores, 64 GB, 1 TB NVMe, 4× 2.5GbE), Ubuntu 26.04 LTS | Observation-only: metrics, logs, health; changes nothing elsewhere | Monitoring VLAN (access port, tagged VLANs blocked) | Built |
| Homenas | MOS NAS | Storage, pulls backups; runs the home Docker stacks (`docker-compose/homenas/`: arcane, infra, apps phase 1 and storage built, media not yet) | VLAN 31 | In progress |
| Lab (not home0ps) | 2× XCP-ng hosts | Risky / experimental / `privileged` workloads as VMs | — | Separate |

- **Access, two planes:** admin UIs are Tailscale Services (`svc:<app>` on 443, `ts.net` certs) behind per-service ACL grants; user-facing apps go through Cloudflare Tunnel + Access (outbound-only connectors). The planes are independent; Tailscale is break-glass.
- **Network:** UniFi with a zone-based firewall; every network is its own zone with internet-only egress, admin stations reach all. VLAN 13 IoT (Tailscale subnet routers planned), VLAN 31 Docker hosts, VLAN 51 former DMZ (being retired), a dedicated monitoring VLAN. DNS via Cloudflare + ControlD, no self-hosted DNS.
- **Logs:** journald on every host (Docker `journald` driver), persistent and sealed, kept on the host ([`config-files/logging/`](config-files/logging/)). No off-box shipping today; kaywoz/home0ps#180 is the plan.
- **Alerting:** Slack, so delivery doesn't depend on the monitoring host; Healthchecks.io watches the monitor itself.
- **Security:** global baseline in [`SECURITY.md`](SECURITY.md), one summary per host role in [`security/`](security/).

## Network & hardware topology

![Homelab network and hardware topology](d2/homelab-topology.svg)

Two XCP-ng hypervisors (Hypervisor1: 24t/128GB/6TB nvme/2TB ssd, Hypervisor2: 24t/112GB/6TB nvme/2TB ssd), a NAS running MOS, an Intel N305 monitoring node (8t/64GB/1TB nvme; Gatus, Beszel hub, Healthchecks, Dozzle; built with [`config-files/ubuntu/baseline.sh`](config-files/ubuntu/baseline.sh)), and cloud storage spread across OneDrive (1TB), Filen (200GB), Storadera S3 (1TB), Hetzner S3 (1TB), Hetzner Storagebox (5TB), and Put.io (100GB). Source diagram: [`d2/homelab-topology.d2`](d2/homelab-topology.d2).

## Infrastructure as code (`iac/`)

One folder per area, one workflow per folder. A change under `iac/<area>/` triggers only that area's workflow, and each workflow gets only the secrets it needs.

| Area | What it manages | Workflow | PR | Merge to `main` |
|------|-----------------|----------|----|-----------------|
| [`iac/cloudflare/`](iac/cloudflare/README.md) | DNS records (OpenTofu) | `deploy-cloudflare-dns.yml` | fmt, validate, plan | apply, **after a manual approver** (`environment: production`) |
| `iac/hetzner/` | Hetzner Cloud (OpenTofu) | `deploy-hetzner.yml` | fmt, validate, plan | apply, no approver |
| `iac/tailscale/` | Tailscale ACL policy (`policy.hujson`) | `deploy-tailscale-acl.yml` | ACL test | apply, **no approver -- merging is deploying** |
| `iac/tailscale-services/` | Tailscale Services (`tailscale_service`, OpenTofu) | `deploy-tailscale-services.yml` | fmt, validate, plan | apply, **no approver -- merging is deploying** |

- **`iac/cloudflare/`** -- DNS records for `krypi.net`, `m41w423mu572un.xyz`, and `obviousphish.com`. Zones are created manually in the dashboard; OpenTofu only looks them up and manages records. Also holds the internal reverse-proxy wildcards (`*.<id>.int.krypi.net` -> Tailscale IP, DNS-only), driven by `proxies.yaml` -- see [`iac/cloudflare/README.md`](iac/cloudflare/README.md).
- **`iac/hetzner/`** -- Hetzner Cloud provider config (`hcloud` pinned exactly, lock file committed) and the Storage Box for off-site copy 3 (`storagebox.tf`: BX21 in `hel1`, daily snapshots kept 20 days, delete protection, one SFTP subaccount for the homenas). The honeypot server was torn down and its config archived in `archive/iac/hetzner-tpot/`. `deploy-hetzner.yml` also has a manual `workflow_dispatch` input (`replace`) to rebuild one resource.
- **`iac/tailscale/`** -- the tailnet ACL policy, applied with [`tailscale/gitops-acl-action`](https://github.com/tailscale/gitops-acl-action). Login identities and local account names are `${...}` placeholders in the committed file, filled from GitHub secrets at runtime; the rendered file exists only on the ephemeral runner. The PR test job is the only gate; the policy's `tests` block checks that trusted devices and privusers reach `tag:proxy` on 80/443/81 and are denied unrelated ports elsewhere. The latter fails if the break-glass catch-all grant is left enabled. Monitoring is pull-based over the tailnet (`tag:monitoring`); the one exception is `tag:observed` hosts, which may push to `svc:healthchecks` and `svc:beszel` only, each with its own grant and ACL test. `tag:ci` (ephemeral GitHub Actions nodes for `publish-badges.yml`) may reach `svc:gatus` on 443 only.
- **`iac/tailscale-services/`** -- Tailscale Services, one map entry per service in `services.tf` (currently gatus, beszel, dozzle, healthchecks, homelable and its MCP endpoint, one `cockpit-<device>` per host, the homenas stack UIs (Arcane, Pocket ID, Tinyauth, Jellyfin, Komga, paperless, Immich, Kopia, RustFS console and S3 API, and others)), each served at `https://<name>.<tailnet>.ts.net`. The host still advertises the service with `tailscale serve --service=svc:<name>`; who may reach it and auto-approval live in `iac/tailscale/policy.hujson`. Uses its own Services-only OAuth client.
- **Retired:** NetBird -- config in `archive/netbird/`.
- **README refresh:** `readme-weekly.yml` runs Mondays (and on manual dispatch). If anything landed on `main` in the last 7 days, Claude checks this README against the repo, and if it needed changes opens a PR with a summary of the week and merges it right away; the run fails if anything other than `README.md` was touched.

### State and providers

- OpenTofu state lives in S3-compatible object storage, one state key per area (e.g. `hetzner/terraform.tfstate`). Backends use partial configuration: only `key` is in `backend.tf`; endpoint and bucket come from secrets at `tofu init`.
- Providers are pinned to an exact version and each root module commits its `.terraform.lock.hcl`; provider upgrades go in their own PR.

### Secrets

No credentials, bucket names or personal identities are committed. Code only references `var.*` / `${{ secrets.* }}`; values live in GitHub repository secrets. Tokens are least-privilege (Cloudflare: DNS on the named zones; Tailscale: one OAuth client scoped to the policy file, a separate one scoped to Services).

| Workflow | Secrets |
|----------|---------|
| `deploy-cloudflare-dns.yml` | `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ACCOUNT_ID`, state: `S3_ENDPOINT`, `S3_BUCKET`, `HETZNER_ACCESS_KEY_ID`, `HETZNER_SECRET_ACCESS_KEY` |
| `deploy-hetzner.yml` | `HCLOUD_TOKEN`, `HETZNER_STORAGEBOX_PASSWORD`, `HETZNER_STORAGEBOX_SUBACCOUNT_PASSWORD`, state: `S3_ENDPOINT`, `S3_BUCKET`, `HETZNER_ACCESS_KEY_ID`, `HETZNER_SECRET_ACCESS_KEY` |
| `deploy-tailscale-acl.yml` | `TS_OAUTH_CLIENT_ID`, `TS_OAUTH_SECRET`, `TS_TAILNET`, placeholders: `TS_PRIVUSER`, `TS_GUEST`, `LOCAL_UNIX_ACCOUNT`; optional `SLACK_WEBHOOK_URL` (only used when repo variable `SLACK_NOTIFY=true`) |
| `deploy-tailscale-services.yml` | `TS_SERVICES_OAUTH_CLIENT_ID`, `TS_SERVICES_OAUTH_SECRET`, state: `S3_ENDPOINT`, `S3_BUCKET`, `HETZNER_ACCESS_KEY_ID`, `HETZNER_SECRET_ACCESS_KEY` |
| `build-mediasort.yml` | none beyond the built-in `github.token` (pushes to ghcr.io) |
| `publish-badges.yml` | `TS_BADGES_OAUTH_CLIENT_ID`, `TS_BADGES_OAUTH_SECRET` (OAuth client for `tag:ci` only), `HC_BADGES_PING_URL`; repo variable `BADGES_ENABLED=true` turns it on |
| `check-gatus.yml` | none |
| `readme-weekly.yml` | `CLAUDE_CODE_OAUTH_TOKEN` (plus the built-in `github.token`) |
| `storadera-cleanup.yml` | `STORADERA_BUCKET`, `STORADERA_CLEANUP_ACCESS_KEY_ID`, `STORADERA_CLEANUP_SECRET_ACCESS_KEY` (List, Read, Delete), `HCIO_STORADERA_CLEANUP_URL`, `SLACK_WEBHOOK_ALERTS_HOME` |

## Contributing / changing things

- One branch and one PR per change and per area (`feat/<area>-<slug>`, `fix/<area>-<slug>`, `chore/<slug>`). Nothing is pushed straight to `main`.
- Read the plan's summary line (`N to add, N to change, N to destroy`), not the job colour; the PR states what's expected.
- AI-assisted work follows [`CLAUDE.md`](CLAUDE.md); lessons from past mistakes are logged in [`MISTAKES.md`](MISTAKES.md).

## Not yet documented

- Detailed IP addressing / VLAN assignment (the topology diagram above shows link speeds and physical layout, not the addressing scheme)
- Backup and disaster-recovery plan

## Acknowledgments

Thanks to the people behind the open-source projects home0ps runs: their maintainers, or the volunteer community that runs them. Corporations and enterprises aren't listed.

- [ArchiveBox](https://github.com/ArchiveBox/ArchiveBox) by [pirate](https://github.com/pirate)
- [ArchiveTeam Warrior](https://github.com/ArchiveTeam/warrior-dockerfile) by [the ArchiveTeam volunteers](https://github.com/ArchiveTeam)
- [Atuin](https://github.com/atuinsh/atuin) by [ellie](https://github.com/ellie)
- [Beszel](https://github.com/henrygd/beszel) by [henrygd](https://github.com/henrygd)
- [CannonCommander](https://github.com/junkerderprovinz/cannoncommander) by [junkerderprovinz](https://github.com/junkerderprovinz)
- [docker-timemachine](https://github.com/mbentley/docker-timemachine) by [mbentley](https://github.com/mbentley)
- [Dozzle](https://github.com/amir20/dozzle) by [amir20](https://github.com/amir20)
- [Filestash](https://github.com/mickael-kerjean/filestash) by [mickael-kerjean](https://github.com/mickael-kerjean)
- [Gatus](https://github.com/TwiN/gatus) by [TwiN](https://github.com/TwiN)
- [GuessIt (used by mediasort)](https://github.com/guessit-io/guessit) by [Toilal](https://github.com/Toilal)
- [Healthchecks](https://github.com/healthchecks/healthchecks) by [cuu508](https://github.com/cuu508)
- [HedgeDoc](https://github.com/hedgedoc/hedgedoc) by [the HedgeDoc community](https://github.com/hedgedoc)
- [Homelable](https://github.com/Pouzor/homelable) by [Pouzor](https://github.com/Pouzor)
- [Immich](https://github.com/immich-app/immich) by [alextran1502](https://github.com/alextran1502)
- [Jellyfin](https://github.com/jellyfin/jellyfin) by [the Jellyfin community](https://github.com/jellyfin)
- [Komga](https://github.com/gotson/komga) by [gotson](https://github.com/gotson)
- [Kopia](https://github.com/kopia/kopia) by [jkowalski](https://github.com/jkowalski)
- [Paperless-ngx](https://github.com/paperless-ngx/paperless-ngx) by [the paperless-ngx community](https://github.com/paperless-ngx)
- [Pocket ID](https://github.com/pocket-id/pocket-id) by [stonith404](https://github.com/stonith404)
- [RackPeek](https://github.com/Timmoth/RackPeek) by [Timmoth](https://github.com/Timmoth)
- [rclone](https://github.com/rclone/rclone) by [ncw](https://github.com/ncw)
- [Scrutiny](https://github.com/AnalogJ/scrutiny) by [AnalogJ](https://github.com/AnalogJ)
- [SnapRAID](https://github.com/amadvance/snapraid) by [amadvance](https://github.com/amadvance)
- [Tinyauth](https://github.com/tinyauthapp/tinyauth) by [steveiliop56](https://github.com/steveiliop56)

## License

Please refer to the license of each product mentioned in this guide.

Otherwise, the **GPL v3** license applies.

[General Public License (GPL) v3](https://www.gnu.org/licenses/gpl-3.0.en.html)

This program is free software: you can redistribute it and/or modify it under the terms of the GNU
General Public License as published by the Free Software Foundation, either version 3 of the
License, or (at your option) any later version.

This program is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without
even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
General Public License for more details.

You should have received a copy of the GNU General Public License along with this program. If not,
see <http://www.gnu.org/licenses/>.
