# Homenas security design

MOS NAS (Devuan-based, RAM root filesystem; persistent config under `/boot/config`, which is mounted non-executable). **Storage and the home Docker stacks**: holds the data pools and the backup copies (kaywoz/home0ps#255), runs the infra, apps, media and storage stacks (`docker-compose/homenas/`). Builds on the [global baseline](../SECURITY.md); this file lists only what is specific to this role.

Containers are deployed from [MOS templates](https://github.com/kaywoz/mos-templates) (generic, upstream defaults); the hardening and addresses added at deploy time are recorded in [`config-files/mos/containers.md`](../config-files/mos/containers.md). Onboarding to Dozzle/Beszel: [`docker-compose/monitoring/observed-hosts.md`](../docker-compose/monitoring/observed-hosts.md). Build-out: kaywoz/home0ps#174, monitoring kaywoz/home0ps#138.

**Status legend:** controls without a marker are in place and verified; *(planned)* items are tracked in the linked issue; *(untested)* items are configured but not yet confirmed on the host; *(unverified)* items haven't been checked on the host at all.

## Network exposure

| Risk | Control |
|---|---|
| Over-broad tailnet access | `tag:storage` + `tag:observed` + `tag:ssh`. Inbound from the tailnet: privusers and the Mac mini reach everything (`*`, admins of this host); lab hypervisors only NFSv4 `tcp:2049` (ISO export, the only lab → home path); the monitoring host tcp:45876 (Beszel agent) and tcp:2375 (read-only socket proxy). The old home automation `tcp:*` grant and its tag were removed (kaywoz/home0ps#233) |
| Docker API exposure | `docker-socket-proxy` (`CONTAINERS`, `INFO`, `EVENTS`; `POST=0`) on **bridge**, published on `127.0.0.1:2375` only, exposed on the tailnet address via `tailscale serve --tcp=2375`. Never host networking: the proxy listens on all interfaces of its namespace. Read from the monitoring host and locally (`_ping` OK, Dozzle shows the host, 2026-11-08); write refused (`POST`→403) and LAN refused *(untested)* |
| Beszel agent listening | Host networking (upstream requirement for interface stats), `LISTEN` bound to the tailnet IP only, so not on the LAN; pushes to `svc:beszel` (verified in the hub, 2026-11-08) |
| Media library exposure | rclone crypt mount is read-only and bound read-only into the media stack's containers (`config-files/mos/media-mount.sh`, kaywoz/home0ps#197) |
| Zone VLANs → host (UniFi) | VLANs 13, 24 and 31 may not open connections to the homenas's own address (zone default block, no exceptions). Verified 2026-11-18 from throwaway macvlan containers on VLAN 13 and VLAN 31: SSH, HTTP/HTTPS (MOS UI), SMB, NFS and the rclone remote-control port all refused or timed out; gateway and internet reachable (kaywoz/home0ps#322). VLAN 24 not tested (no Docker network there) |
| Host → macvlan containers (UniFi) | The host reaches its own macvlan containers only through the router. Two narrow allow policies, source the homenas's address only: → the VLAN 31 macvlan block, TCP 5797 and 8001 (archiver UIs); → Jellyfin's VLAN 13 address, TCP 8096. Everything else between the zones stays default-blocked. VLAN 31 path verified 2026-11-18 with device isolation on (HTTP 200 on 5797); Jellyfin's rule *(untested until Jellyfin runs)* |
| VLAN 31 lateral movement | UniFi device isolation on VLAN 31: clients reach only the gateway, so containers on other hosts' VLAN 31 addresses can't be reached from here (or reach here) at layer 2; cross-host service traffic goes over Tailscale with a grant (G9). Doesn't cover macvlan containers on the same host (the two archivers) |
| Host firewall | None: MOS ships no firewall tooling. The ACL and loopback bindings are the controls. Containers on plain bridges can reach the host's listeners: accepted (every TCP listener needs a login or is tailnet-only; NFS exports, if enabled, never cover Docker subnets; kaywoz, 2026-11-17). A MOS firewall plugin is parked *(kaywoz/home0ps#339)* |

## Authentication

| Risk | Control |
|---|---|
| SSH access | `tag:ssh` is set; Tailscale SSH per the global baseline (privusers, admin account, 24h check, never root) *(unverified on this host: `tailscale debug prefs`, sshd config)* |
| MOS web UI | MOS's own login *(unverified: reachability and auth not reviewed)* |
| Apps stack UIs (phase 1, since 2026-11-19) | Each UI only via its Tailscale Service (`svc:cannoncommander`, `svc:atuin`, `svc:hedgedoc`, `svc:filestash`, `svc:rackpeek`; admins by grant), ports on `127.0.0.1` only (`apps-stack.sh --verify`, 2026-11-22). Own logins on top: CannonCommander's admin password set in `config.yaml` (600), re-applied at every start; Atuin with registration closed after the first account (verified 2026-11-22); HedgeDoc without self-registration or anonymous notes, its one account created with `bin/manage_users`; Filestash's admin password set at first start (both done 2026-11-22). RackPeek has **no login**: the grant is the only control (A-Q11). mediasort has no Service: `127.0.0.1:8089` with a bearer token, called by the mover on this host |

## Containment

| Risk | Control |
|---|---|
| Docker control via monitoring tools | Only the socket proxy mounts `docker.sock`; the Beszel agent reads Docker through it (`DOCKER_HOST=tcp://127.0.0.1:2375`), Dozzle reads it remotely; `POST=0` |
| Container compromise | Socket proxy: `--read-only`, tmpfs `/run` + `/tmp`, `no-new-privileges`, 64 MB, 100 pids. Beszel agent: uid 65534, `--read-only`, `--cap-drop ALL`, `no-new-privileges`, 128 MB, 50 pids. No `userns-remap` (Docker as MOS ships it; see "Container escape") |
| LXC filling the pool | No disk limit yet (btrfs simple quota idea parked in kaywoz/home0ps#174) |
| Central Docker management | **Arcane** (`kr-ccp-arcane-0101`, infra stack, #352): this host's Docker UI and git-sync deployer, **full local socket** (≈ root here; README E9). Manages only this host, no agents elsewhere; UI only via `svc:arcane` (admins), `127.0.0.1:3552`; own login with passkeys (OIDC later); git sync pull-only from `main`, no webhook, so nothing inbound; encryption key and first admin password as files (600, 2202). Compromise of Arcane or its login = root on this host. MOS runs the infra stack itself, so Arcane comes back with MOS autostart *(untested on host)* |

## Secrets

| Risk | Control |
|---|---|
| Cloud credentials | One rclone config for all remotes (`filen`, `filen-crypt`, `putio`): `/boot/optional/plugins/rclone/rclone.conf` (MOS rclone plugin), only on the host, never in git or in the LXC; mode `600`, owner root (verified 2026-11-09). `media-mount.env` host-local *(mode unverified)* |
| Beszel key/token | Set at deploy time in the MOS template, never in git |
| Off-site copies 3 and 4 (rclone, #255) | Crypt remotes `he-sto-storagebox-0101` and `st-sto-s3-0101` in the shared rclone config above, each over an inline connection string, written by `offsite-copy.sh --setup` (passwords via `read -s` or `op read`, never on a command line). Crypt passwords also in 1Password, vault `home0ps`: without them the copies can't be read. Storage Box: a subaccount limited to `offsite/`, SSH key and pinned host key in `/boot/config/home0ps/offsite-copy/` (600); the subaccount password is only used once to install the key. Storadera: a key with List, Read, Write on one bucket, no Delete *(untested on host)* |
| Kopia client (appdata and boot stick backup, #475) | Password of `mover@<hostname>` persisted by Kopia in `<appdata>/home0ps/kopia-backup/config/` (root, 600), typed into Kopia's own prompt at setup (never on a command line or in env), also in 1Password (`kopia-mover-<host>`). The server certificate's SHA256 fingerprint is pinned at connect. The repository password stays with the server *(untested on host)* |
| put.io remote (rclone) | Own put.io OAuth app (not rclone's shared client ID); client secret and token only in the host's rclone config `/boot/optional/plugins/rclone/rclone.conf` (the shared config above; never in git or chat). put.io tokens don't expire: revoke the app's authorization in put.io if one leaks, then `rclone authorize` again. Headless setup: `rclone authorize "putio" <client_id> <client_secret>` on a machine with a browser, token pasted on the host only (2026-11-09). A token exposed during setup was revoked *(unverified)* |

## Detection

| Risk | Control |
|---|---|
| Silent host failure | Beszel agent (push, SSH pull fallback on the tailnet IP) |
| Container logs | Visible in Dozzle via the socket proxy (read-only, live only) |
| Media mover (`media-sort.py`) | Hourly cron on this host (#260): asks the classifier (mediasort in the apps stack on this host, `127.0.0.1:8089`; names only, bearer token from `appdata/home0ps/media-sort.token`, 600) and `rclone moveto`s each new download into a library. Credentials never leave this host. **No delete against libraries:** no `sync`/`purge`/`delete` on library folders; existing targets are never overwritten (collisions and duplicates are parked in a dated holding folder **on the download remote**, `<download-remote>:_sort/dupes/YYYY-MM-DD/`, by a server-side move, so they are never transferred). Junk-file cleanup (`._*`, `.DS_Store`, `Thumbs.db`) and removal of dated holding folders older than 30 days run daily. Every job is a dry run until its `RUN_*` switch is set; Ctrl-C/kill stops rclone cleanly, and a move cut short is recorded (`appdata/home0ps/media-sort.inprogress`) and finished by the next run, so no item is left split; log in `/var/log/media-sort.log` (visible in the MOS UI; RAM, so capped at 2 MB by the script and lost on reboot); ping to the home0ps Healthchecks (`svc:healthchecks`, not the cloud service) with the run summary; daily Slack digest of the last 24 h via an incoming webhook whose URL is a secret file (`appdata/home0ps/media-sort.slack`, 600, root; anyone with the URL can post to that channel) *(untested on host)* |
| Media mount failure | `media-mount.sh` from cron at boot and every 5 minutes as a watchdog (remounts a dead mount); each run pings its Healthchecks check, `/fail` when the mount can't come up, alerting to Slack (kaywoz/home0ps#449) |
| NIC receive wedge (replacement host) | The replacement host's onboard RTL8126A on `r8169`, linked at 5G, stops receiving frames over roughly 100–500 B after loss bursts at the switch's 5G→2.5G step-down. SSH, SMB, NFS and the UI hang while ping still answers (kaywoz/home0ps#310). `config-files/mos/nic-watchdog.sh` runs from cron every minute: small ping OK but 1000 B ping to the gateway failing twice → interface down/up and default route restored. At most 4 bounces per hour, 10 min cooldown after a bounce that didn't help. Bounces logged persistently in `/boot/config/home0ps/nic-watchdog.events`. Healthchecks ping optional. Runs from the MOS UI's cron jobs section. Verified on the replacement host 2026-11-16: two forced wedges at 5G, each cleared ~12 s after detection *(replacement host not in service yet)* |
| Container escape (replacement host) | **No userns-remap** (kaywoz, 2026-11-17): Docker as MOS ships it, like comparable NAS platforms; the earlier boot hook is retired (`archive/config-files/mos/`). Containers run as distinct non-root uids with `cap_drop: [ALL]` and `no-new-privileges`, except five that run as root (= host root): Homey and Time Machine (on VLAN macvlans, no path to the host's addresses), the Scrutiny collector (NVMe SMART, runs seconds a day), the Docker socket proxy (`POST=0`) and the Kopia backup client (`DAC_READ_SEARCH` only, read-only mounts, minutes a day). Register with reasons: `docker-compose/homenas/README.md` E1–E10. In place for the running stacks (infra, apps phase 1, 2026-11-22); none of the four root containers runs yet *(planned for the media and storage stacks)* |
| Host logs off-box | Not shipped to the log pipeline yet *(planned)* |
| Disk loss in the pool (copy 1 of the backup chain, #255) | SnapRAID, one parity disk: nightly sync, weekly full scrub and weekly restore test from parity (`config-files/mos/snapraid-run.sh`, kaywoz/home0ps#438), each with a Healthchecks check alerting to Slack (kaywoz/home0ps#115, tested end to end 2026-11-29) |
| Off-site copies deleted from a compromised homenas (#255) | Copy 3: `config-files/mos/offsite-copy.sh --target storagebox`, daily `rclone sync` of `2.backup`, changed and deleted files kept 7 days in `_changed/<date>`; the Storage Box's daily snapshots (20 kept) are managed in `iac/hetzner` through the Hetzner API, which the homenas holds no token for. Copy 4: `--target s3`, weekly `rclone copy` of `3.archive`, each upload under object lock COMPLIANCE for 7 days (Storadera rejects GOVERNANCE, 2026-12-02), key without Delete; old versions are removed only by a weekly GitHub Actions job with its own key. Monthly `cryptcheck` and restore test per copy; Healthchecks checks alerting to Slack. Copy 3 seeded and restored from the admin Mac with only the 1Password values (subaccount and crypt passwords), sha256 matching, 2026-12-02; copy 4 *(seeding)* |
| Appdata and boot stick lost or overwritten (copy 1, #475) | `config-files/mos/kopia-backup.sh`: daily Kopia snapshots of appdata and `/boot` into the encrypted repository in `2.backup/kopia`, as the append-only user `mover@<hostname>` (no delete, policies read-only; retention applied by the server). Apps and media stacks, Time Machine and RustFS stopped for the appdata snapshot. Weekly restore test of one appdata folder by sha256; both with Healthchecks checks alerting to Slack. Client container: root with `DAC_READ_SEARCH` only, read-only mounts, `proxy-kopia` only, minutes a day (README E10). The MOS Backup plugin's plain archives (incl. `rclone.conf`) are removed after 14 days side by side *(untested on host)* |
| Parity disk health (SMART) | Scrutiny collector daily at 03:00; hub on the monitoring host and Slack alert *(planned, kaywoz/home0ps#103)* |

## Accepted risks (this role)

- Admins' devices (privusers, the Mac mini) can also read the socket proxy on 2375, unlike on the other hosts: they have `*` to `tag:storage` anyway.
- Container env vars are readable through the socket proxy (`CONTAINERS=1`).
- `LISTEN` on the tailnet IP: the Beszel agent fails to start until Tailscale is up after boot and retries via its restart policy.
- Off-site copies: root here can overwrite or delete what the subaccount holds and overwrite Storadera objects; history is the 20 Storage Box snapshots and the 7-day locked versions. COMPLIANCE locks can't be shortened or removed by anyone under S3 rules; that Storadera enforces this for a key with Write (it maps PutObjectRetention to Write) is *(unverified)*. A wrong upload stays billable for 7 days. Unfinished multipart uploads can't be aborted without Delete.
- SnapRAID: one parity disk, on the weakest drive; a second disk failure before a rebuild finishes loses the failed disks' data, and changes since the last nightly sync have no parity. Copies 2–4 (#255) cover both. Excluded folders (appdata, `/system/`, `/4.media/`) rely on the backup chain or the remote.

## Open issues

- Host firewall: a MOS plugin — kaywoz/home0ps#339; Tailscale SSH as the only SSH path — kaywoz/home0ps#219
- Healthchecks register incl. the media mount watchdog — kaywoz/home0ps#225
- Homenas app UIs (`svc:archivebox`, `svc:archivewarrior`, `svc:scrutiny`, `svc:kopia`, `svc:rustfs`) are defined in the policy and `iac/tailscale-services/` but not served on the host (2026-11-07): planned or stale — to decide
- Separate cloud account for the media library — kaywoz/home0ps#197
- Review: sshd/Tailscale SSH state, MOS UI exposure, update mechanism
