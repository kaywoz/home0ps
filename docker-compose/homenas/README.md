# Proposal: Docker stacks on the replacement homenas

> **Status (2026-11-22; split 2026-12-03):** **arcane** runs as a MOS stack (Arcane alone); **infra** (cloudflared, Pocket ID, Tinyauth) is an Arcane project since the split ([Split of the infra stack](#split-of-the-infra-stack-2026-12-03); both `--verify` ok on the host the same day, except the Services and the Tinyauth client secret, which wait on the Tailscale PR). **apps phase 1** runs as an Arcane project since 2026-11-19; `apps-stack.sh --verify` all ok on 2026-11-22 (Atuin registration closed). **storage** runs as the Arcane project `storage` since 2026-11-22; Time Machine is discovered on VLAN 11 and the Mac mini's first backup is running; the Kopia repository is created once with the script's next steps. **media** and the apps profiles (paperless, Immich, archivers) are not deployed yet. Everything else in this README is the design those stacks follow.
>
> **Phase 1 approved (kaywoz, 2026-11-19):** the apps stack's bridge-only apps (mediasort, CannonCommander, Atuin, HedgeDoc, Filestash, RackPeek) are built first; paperless, Immich and the archivers wait behind compose profiles. Host steps: [`config-files/mos/apps-stack.sh`](../../config-files/mos/apps-stack.sh).
>
> **Decided 2026-11-17 (kaywoz):** Docker runs directly on MOS and **all** stacks go there: no LXC and no VM stays. The #310 tests are done; verdict "viable, with conditions". Later the same day the design was cut back to need and proportionality ([Baseline](#baseline)).

| Stack | File | Apps | Replaces |
|---|---|---|---|
| **media** | [`media/compose.yaml`](media/compose.yaml) | Jellyfin, Komga, Homey | the retired media LXC |
| **arcane** | [`arcane/compose.yaml`](arcane/compose.yaml) | Arcane (MOS stack, deploys the others) | split from infra (2026-12-03) |
| **infra** | [`infra/compose.yaml`](infra/compose.yaml) | cloudflared, Pocket ID, Tinyauth, the box's socket proxy and Beszel agent | the retired infra VM; the proxy and agent move from MOS-template deploys |
| **apps** | [`apps/compose.yaml`](apps/compose.yaml) | mediasort, paperless-ngx, CannonCommander, Immich, ArchiveBox, ArchiveTeam Warrior, Atuin, HedgeDoc, Filestash, RackPeek | the apps VM |
| **storage** | [`storage/compose.yaml`](storage/compose.yaml) | Kopia, Time Machine, RustFS, Scrutiny collector (once a day from MOS cron) | new (#43, #39, #103) |

The MOS UI is the homenas's only management portal and its Docker UI (#312; Dockhand-home retires, I-Q1). The app lineup is kaywoz's (2026-11-16, from his GitHub stars, `kaywoz/mos-templates` and the MOS Hub catalogue). Off the table for now: Ollama, copyparty, the S3 alternatives to RustFS.

## Baseline

kaywoz, 2026-11-17: "if we simply want to deploy stacks with reasonable defaults which are safe [...] what do we actually need to do". The earlier draft (userns-remap, a macvlan zone per VLAN, per-zone Tailscale sidecars, an infra stack owning every network) cost hours of platform workarounds for little risk reduction (MISTAKES.md, homenas proportionality). The design is now what comparable NAS platforms do, plus the per-container standard:

| | Synology / UGREEN / Unraid / TrueNAS apps | This design |
|---|---|---|
| Docker daemon | as shipped, root, no remap | **as MOS ships it**, no remap, no boot hooks |
| Containers | often root, `PUID`/`PGID` | non-root `user:` where the image allows, `cap_drop: [ALL]`, `no-new-privileges`, memory and pid limits (CLAUDE.md §8) |
| Networks | bridge, ports on the host IP | one bridge per app, **ports on `127.0.0.1`**; macvlan only where layer 2 or isolation is needed |
| Remote access | vendor relay or reverse proxy | **the host's own `tailscale serve`**, one Service per admin UI, grants per Service |

What each dropped layer would have bought, and why it went:

| Dropped | Threat | Already covered by | What it cost |
|---|---|---|---|
| userns-remap | container root escaping to host root | non-root uids, `cap_drop: [ALL]` and `no-new-privileges` on all but four containers (E3–E6); a kernel exploit gets root either way | boot hook + cron guard (MOS keeps `/etc` in RAM), re-owning all appdata to 165536+N, five exemptions, a group bug after a reboot, and Docker found running on RAM after restarts outside MOS (cause not confirmed) |
| macvlan zones + sidecars | containers egressing or reachable on the wrong VLAN | Tailscale grants per Service, the apps' own logins, UniFi (#322) | two sidecars and auth keys, cross-stack networks, a boot-order dependency, no host access to the containers |
| `read_only` at any cost | writes to the image filesystem | non-root already blocks most | per-app workarounds; now: kept where it works, **dropped at build where it doesn't** (no workaround, noted in the stack's table) |

**Where the effort goes instead:** #255 (an offsite copy host root can't delete: the most likely serious loss on a NAS is data and backups wiped together) and #322 (UniFi).

## Common design

### Networks and access
- **Default:** each app gets a plain bridge `proxy-<app>` and publishes its UI on `127.0.0.1`. The host serves it: `tailscale serve --service=svc:<app> http://127.0.0.1:<port>`. Every Service is advertised by the homenas's own node (`tag:storage`). Databases and Redis sit on an internal `<app>-backend` bridge with the app only.
- **Each stack owns its networks.** No `external:` networks, so stacks start in any order.
- **macvlan only where needed**, each owned by the one stack that uses it, no host IP on the VLAN:

  | Network | Stack | Containers | Why |
  |---|---|---|---|
  | `media-vlan13` | media | Jellyfin, Homey | layer 2 on VLAN 13: Apple TV playback and discovery, Homey's device bridging |
  | `apps-vlan31` | apps | ArchiveBox, ArchiveTeam Warrior | they fetch arbitrary URLs: they leave through VLAN 31 under internet-only UniFi rules and can't reach the host directly (A-Q12, G8) |
  | `clients-vlan11` | storage | Time Machine | SMB on 445 next to MOS's own Samba; discovery on the trusted clients' VLAN (S-Q2) |

- **Reaching macvlan containers:** the host can't talk to its own macvlan children directly (a kernel restriction), but it can through the router: the host sends to the container's VLAN address via its gateway, UniFi routes it, and it comes back in tagged on the VLAN. So `svc:jellyfin`, `svc:archivebox` and `svc:archivewarrior` target the containers' VLAN addresses. Needs one UniFi allow rule, the homenas → those addresses and ports (8096, 5797, 8001); #322's block of VLAN → homenas doesn't affect replies. **To verify before the build** (test (d)).
- **What bridges allow:** a container on a plain bridge has egress via the host and can reach the MOS host's own listeners through the bridge gateway. Accepted (S-Q1): every host TCP listener needs a login or is tailnet-only.
- **Considered and not used:** the MOS "Docker Local Host Access" plugin (tested in #310 §7d: one shim on the main interface only, no help for VLAN containers); tsdproxy and DockTail (both still need a path to every container; parked).

### Container standard and MOS specifics
- **Applied everywhere** unless a stack's table says otherwise: non-root `user:`, `read_only` + `tmpfs` where it works, `cap_drop: [ALL]`, `no-new-privileges`, `mem_limit`, `cpus`, `pids_limit`, healthcheck where the image has one, secrets as files (600, owned by the uid in `user:`), images on `:latest` (one exception, E7). `restart`, `cap_drop: [ALL]`, `no-new-privileges` and log rotation come from each stack file's `x-hardened` anchor (`<<: *hardened`); a service with a register exception keeps its own lines and takes `logging: *logging` only. An app waits for its database or Redis with `depends_on: condition: service_healthy`.
- **No userns-remap** (kaywoz, 2026-11-17). A uid in `user:` is the same uid on the host, so appdata and secret files are owned by it. Distinct uids per service keep one app out of another's data.

  | Range | Stack | uids |
  |---|---|---|
  | 20xx | media | 2001 Jellyfin, 2002 Komga (Homey: root, E3) |
  | 21xx | apps | 2104 mediasort, 2105 paperless, 2106 paperless Redis, 2111 Immich server, 2112 Immich ML, 2113 Immich Postgres, 2114 Immich Valkey, 2121 Atuin, 2123 HedgeDoc; CannonCommander runs as the Samba-only data user (A-Q2) |
  | image uids | apps | ArchiveBox 911, ArchiveTeam Warrior 1000, RackPeek 1654, Filestash its image's own user, 1000 (its startup check, 2026-12-02; A-Q10) |
  | 22xx | arcane, infra | 2202 Arcane (drops to it, E9); 2201 cloudflared, 2203 Pocket ID, 2204 Tinyauth; Beszel agent 65534; socket proxy root (E6) |
  | 23xx | storage | 2301 Kopia, 2302 RustFS, 2303 Time Machine share owner (the process is root, E4) |

- **Paths:** MOS's root filesystem is RAM. All data lives under variables pointing at the pool; no relative paths. Two kinds (kaywoz, 2026-11-19):
  - **Docker's own files** (appdata, the stacks' compose and `.env`, host scripts): the disk path **outside mergerfs**, `/var/mergerfs/merger-nvme/disk1/…` (`${APPDATA}`).
  - **What a service stores as an application** (backups, buckets, photos, documents, shares): the pool **through mergerfs**, `/mnt/merger-nvme/…` (`${BACKUPS}`, `${S3DATA}`, `${TIMEMACHINE}`, `${PHOTOS}`, …), like any other program writing to the NAS.
- **App data** (kaywoz, 2026-11-18): `APPDATA` is MOS's own appdata folder, `/var/mergerfs/merger-nvme/disk1/mos-docker/appdata` (as in `/boot/config/docker.json`), the same for every stack. Always the disk path, outside mergerfs (see Paths), never the `/mnt/merger-nvme/…` pool mount, even though both show the same files. The box starts fresh where possible: no app data is carried over from the old host's `appdata` unless a stack's migration step says so.
- **One file per stack** (G2); each folder is one MOS stack.
- **Monitoring:** one read-only socket proxy (`POST=0`) and one Beszel agent see every container. Dozzle reads this host through the proxy (no Dozzle agent: it would need the full socket). The guests' proxies, Hawser agents and native Beszel agents retire with the guests.
- **Logs:** MOS has no journald (Devuan) and keeps no Docker daemon config, so each stack file sets `json-file` with rotation (10 MB × 3 per container, `x-logging`) until G5 picks the driver. Container logs go to the monitoring host (G5); Dozzle for live viewing.

### MOS: deploy, restarts, NIC and backups (from #310)

**Deploy procedure:**
1. Put the secret files and data folders on the pool, owned by each service's uid (tables per stack).
2. **arcane** is a MOS stack: paste `compose.yaml` and `.env` in the MOS UI, **autostart on**. **infra, media, apps and storage** go through **Arcane** (kaywoz, 2026-11-19): one project per stack, a pull-only git sync of `docker-compose/homenas/<stack>/compose.yaml` from `main`, the stack's `.env` values in the Arcane project. Each project lives in `${APPDATA}/arcane/projects/<stack>/`, which is also its compose working directory, so relative paths and `env_file` resolve there (2026-12-12). The host script per stack (`config-files/mos/<stack>-stack.sh`) prepares folders, secrets and the `.env` values first.
3. Add the host's `tailscale serve --service=…` lines for the stack's Services.
4. Later changes: merge to `main`; Arcane's sync picks them up for its stacks within 15 min (its sync interval, kaywoz, 2026-12-12), or redeploy the project in Arcane at once. The MOS UI lists **arcane** as a stack and the containers Arcane deployed as plain containers, which it can also start and stop. The arcane stack is edited in the MOS UI (MOS keeps two copies of each MOS stack, the boot stick's and appdata's `compose_<stack>/`; an edit on disk leaves the stick copy stale). The repo's file stays the source of truth; what runs is checked against it with a `diff` (CLAUDE.md §2).

**Restarts:** MOS stacks come back through **MOS autostart**. **Arcane projects with `restart: unless-stopped` come back too** (reboot test, 2026-11-19: a throwaway Arcane project with `unless-stopped` was up again after the reboot, next to the infra stack), so the stack files keep `unless-stopped`. Start and restart Docker **only from the MOS UI** (or a reboot): a restart of the init script by hand doesn't bring the stacks back, and Docker isn't guaranteed to come up on MOS's data-root mount (2026-11-17: it ran on RAM after a manual restart).

**NIC watchdog:** every macvlan container (Jellyfin, Homey, the archivers, Time Machine) hangs off the built-in NIC, as does the host's own Tailscale. A receive wedge takes them off the network until the watchdog clears it, about a minute end to end. Whether `<nic>.<vlan>` and the containers recover after the watchdog's down/up is test (b).

**Backups of appdata and the boot stick** (#475, kaywoz 2026-12-02): SnapRAID excludes appdata and Docker's folders (live data; #310), so appdata is protected only by the backup chain: Kopia snapshots into the repository in `2.backup/kopia` (copy 1, encrypted, under SnapRAID) → copies 2–4 (#255).
- [`config-files/mos/kopia-backup.sh`](../../config-files/mos/kopia-backup.sh) on the boot stick, MOS UI cron daily 03:00, restore test Thursdays 12:00. Client `mover@<hostname>` (made with `config-files/ubuntu/kopia-backup.sh --server <host>`): append-only, retention 14 daily / 8 weekly / 12 monthly applied by the server.
- The client is a short-lived container per command, `kr-ccp-kopiabackup-0101` (E10), on `proxy-kopia`, reaching `kr-ccp-kopia-0101` directly with the server certificate's fingerprint pinned; no tailnet grant involved.
- The apps and media stacks, Time Machine RustFS, Pocket ID and Tinyauth (SQLite; kaywoz, 2026-12-03) are stopped for the appdata snapshot (seconds to minutes) and started again right after, dependencies first; the Kopia server, Arcane and cloudflared stay up.
- Healthchecks: `kopia-backup-<host>` (1 d + 3 h grace), `kopia-restore-<host>` (7 d + 6 h).
- Cut-over: the MOS Backup plugin (03:00, plain gzip, one copy kept) runs next to it for 14 days, then is disabled and its archives in `2.backup/<host>/` are deleted (they hold `rclone.conf` with every crypt key).

**SnapRAID** (#438, 2026-11-28): MOS generates `/boot/config/snapraid/merger-nvme.conf` (one parity disk, the 970 EVO Plus; data d1–d3) but schedules nothing.
- Excluded: appdata and Docker (`/appdata/`, `/docker/`, `/mos-docker/`, `/system/` with Docker, LXC and VMs), rclone mount and cache, `/4.media/` (the rclone media cache, re-fetched from the remote), temp and OS junk names. `2.backup` is protected; the script refuses to run if it's excluded.
- [`config-files/mos/snapraid-run.sh`](../../config-files/mos/snapraid-run.sh) on the boot stick, two MOS UI cron lines: sync nightly at 04:30 (`-h`), full scrub on Sundays after the sync; restore test (64 MiB deleted and restored from parity) Wednesdays at 05:30. Time Machine and RustFS are stopped while SnapRAID runs; a sync with soft errors only runs once more.
- Healthchecks: `snapraid-sync-<host>` (1 d + 3 h grace), `snapraid-scrub-<host>` (7 d + 2 h), `snapraid-restore-<host>` (7 d + 3 h).
- First run 2026-11-28: initial sync about 2 h, full scrub 2.2 TB in 30 min, restore test ok, `--verify` all ok.

**Off-site copies 3 and 4** (#255, 2026-11-30): [`config-files/mos/offsite-copy.sh`](../../config-files/mos/offsite-copy.sh) on the boot stick, encrypted with rclone crypt.
- Copy 3, `--target storagebox`: daily 06:00 `rclone sync` of `2.backup` to the Storage Box (`iac/hetzner`), at most 4 h; changed files in `_changed/<date>` for 7 days. Time Machine and RustFS are stopped while it runs.
- Copy 4, `--target s3`: Saturdays 06:00 `rclone copy` of `3.archive` to Storadera, object lock COMPLIANCE 7 days, key without Delete; old versions removed by the weekly GitHub Actions job.
- `--check` (cryptcheck) on the 1st (storagebox) and 2nd (s3), `--restore-test` on the 8th and 9th, all at 12:00. Runs wait for each other and for `snapraid-run.sh`.
- Healthchecks: `offsite-storagebox-<host>` (1 d + 6 h grace), `offsite-s3-<host>` (7 d + 12 h), `offsite-<target>-check-<host>` and `offsite-<target>-restore-<host>` (31 d + 1 d each). A run stopped at the 4 h limit pings `/log` only, so a copy that never completes goes down.

## Stack 1 — media

| App | Container | Network | Served as |
|---|---|---|---|
| Jellyfin | `kr-ccp-jellyfin-0101` | `media-vlan13`, fixed address | `svc:jellyfin` → its VLAN 13 address, 8096 |
| Komga | `kr-ccp-komga-0101` | `proxy-komga`, `127.0.0.1:25600` | `svc:komga` |
| Homey SHS | `kr-ccp-homey-0101` | `media-vlan13`, fixed address | its own app/cloud (no Service) |

| Service | Deviation | Why |
|---|---|---|
| Jellyfin | `/dev/dri/renderD128` + `group_add` render GID | hardware transcoding (Jellyfin's Intel docs: no privileged, no capabilities) |
| Jellyfin | every port open on VLAN 13 (8096, 7359/udp; keep HTTPS and DLNA off) | VLAN 13 clients play locally; egress via VLAN 13 |
| Komga | `/tmp` tmpfs with `exec` | the SQLite JDBC driver loads its native library from `/tmp` |
| Komga | plain bridge, egress via the host (M-Q2) | metadata downloads; no layer-2 need |
| Homey | **E3:** root, `read_only`, `no-new-privileges`, `cap_drop: [ALL]` + `SETUID`, `SETGID`, `SYS_CHROOT`, `CHOWN` | the hardening tested in #229 (core and Matter daemon run as uid 0). Without remap that is host root; on the macvlan it can't reach the host's addresses (M-Q1) |
| Homey | fixed macvlan address instead of `network_mode: host` | host network would be the homenas's own network; mDNS on the macvlan segment to verify |

**Tailscale follow-ups:** `svc:jellyfin` and `svc:komga` exist; their auto-approval moves from `tag:media` to `tag:storage`. Retire the Hawser grant to `tag:media` and the LXC's monitoring grants with the LXC.
**UniFi follow-up:** allow the homenas → Jellyfin's address, tcp:8096 (for `svc:jellyfin`).

**Migration from the retired media LXC:**
1. Back up `jellyfin/config`, `komga/config`, `homey/` (`jellyfin/cache` is rebuilt).
2. Re-own the restored data to 2001 (Jellyfin) and 2002 (Komga): the LXC's files carry its mapped uids.
3. **Homey: start empty and re-pair** (#229: restored data crashed the Matter daemon); its cloud backup first.
4. `media-mount.sh` already starts or restarts these containers after a remount (`CONTAINERS` in its env file).
5. Start the stack with the LXC stopped; reuse Jellyfin's VLAN 13 address so Apple TV keeps pointing at it.
6. Check playback with hardware transcoding, Homey devices, both Services, Dozzle. Keep the LXC stopped for a week, then archive it.

## Stack 2 — arcane and infra

Two stacks since 2026-12-03 (kaywoz): **arcane** is the MOS stack with Arcane alone (MOS autostart); **infra** is an Arcane project (pull-only git sync from `main`, so a merge deploys it). Arcane can't git-deploy a stack it runs in (its `RedeployProject` refuses with `ErrSelfRedeployBlocked`, and a git sync then pulls the files without applying them), so it can't sit in infra. Host steps: [`arcane-stack.sh`](../../config-files/mos/arcane-stack.sh) and [`infra-stack.sh`](../../config-files/mos/infra-stack.sh).

| App | Stack | Container | Network | Serves |
|---|---|---|---|---|
| Arcane | arcane | `kr-ccp-arcane-0101` | `proxy-arcane`, `127.0.0.1:3552` | `svc:arcane`: the homenas's Docker UI and the git-sync deployer for the infra, media, apps and storage stacks (#352) |
| cloudflared | infra | `kr-ccp-cloudflared-0101` | own bridge, egress only | the Cloudflare Tunnel for user-facing apps (§8's second access plane) |
| Pocket ID | infra | `kr-ccp-pocketid-0101` | `proxy-pocketid`, `pocketid-backchannel`, `127.0.0.1:1411` | `svc:pocket-id`: the OIDC provider for home0ps admin UIs, passkeys only (#487) |
| Tinyauth | infra | `kr-ccp-tinyauth-0101` | `proxy-tinyauth`, `pocketid-backchannel`, `127.0.0.1:3003` | `svc:tinyauth`: forward-auth for apps with no or weak login, sign-in only via Pocket ID (#489) |
| socket proxy | infra | `kr-ccp-socketproxy-0101` | bridge, `127.0.0.1:2375` | read-only Docker API for Dozzle and the Beszel agent (`tailscale serve --tcp=2375`, tag:monitoring only) |
| Beszel agent | infra | `kr-ccp-beszelagent-0101` | host network | host metrics and container stats, `LISTEN` on the tailnet IP only |

| Service | Deviation | Why |
|---|---|---|
| Arcane | **E9:** full Docker socket; starts as root and drops to `PUID`/`PGID` 2202 (no `user:`); not `read_only`, no `cap_drop`: it runs with Docker's default capabilities and logs no permission errors (2026-12-12), a narrower set is untested; `cgroup: host` | a deployer needs to create containers (≈ root on the box, like MOS's own UI); the start-as-root setup and `cgroup: host` are upstream's documented way (getarcane.app installation docs) |
| cloudflared | metrics pinned to `127.0.0.1:20241` | container builds otherwise bind `0.0.0.0` |
| Tinyauth | token and userinfo URLs on the container name over `pocketid-backchannel` (`internal: true`); only the browser's authorize URL uses the tailnet name | Tinyauth checks no ID token (v5.2.0 `oauth_service.go`), so the back-channel needs no tailnet hairpin or grant. Pocket ID's `INTERNAL_APP_URL` stays unset so its discovery document stays usable from other hosts |
| Tinyauth | lint suppression CL-0020 (**E11**) | its keys `…CLIENTSECRETFILE` and `…TOKENURL` miss the linter's `_FILE`/`_URL` exemptions; the values are a file path and a URL |
| socket proxy | **E6:** root, no `cap_drop` | it opens `docker.sock`; `POST=0` is the control, as today |
| Beszel agent | `network_mode: host` | upstream requirement for interface stats; key and token as files |
| socket proxy, Beszel agent | compose profile `monitoring`, off | they only feed the monitoring host, which isn't running now (kaywoz, 2026-11-18); started with the profile once it's back |

**Secrets:** Arcane's encryption key and first admin password as files (`ARCANE_ENCRYPTION_KEY_FILE`, `ARCANE_DEFAULT_ADMIN_PASSWORD_FILE`, owned 2202; Arcane's `config.go` marks both `options:"file"`); Pocket ID's encryption key (`ENCRYPTION_KEY_FILE`, owned 2203; `options:"file"` in its `env_config.go`), generated by the script; Tinyauth's client secret from Pocket ID (`…CLIENTSECRETFILE`, owned 2204), read with `read -s` by `infra-stack.sh --client-secret` (an empty placeholder until then, so the stack starts); Tinyauth's sign-in whitelist (`…WHITELISTFILE`, owned 2204, one email per line: PII, so a host file, never git), written by `infra-stack.sh --whitelist` (an empty placeholder admits nobody: Tinyauth's ACL policy is `deny`, and v5.2.0 `IsEmailWhitelisted` treats an empty list as abstain); the tunnel token as a file (`TUNNEL_TOKEN_FILE`; never `TUNNEL_TOKEN`, env vars are readable through the socket proxy); the Beszel `key` and `token` (owned 65534).

**Decisions** (kaywoz, 2026-11-17):
- **I-Q1:** Dockhand-home retires for home. **Updated 2026-11-19 (kaywoz, #352):** Arcane is the homenas's Docker UI and deploys the media, apps and storage stacks by git sync; the MOS UI stays the hardware portal and runs this infra stack (MOS autostart). Dockhand-lab is unaffected. **Updated 2026-12-03 (kaywoz):** Arcane moves to its own MOS stack `arcane`; infra becomes an Arcane project like the others.
- **I-Q2:** a public app is reached by cloudflared joining that app's `proxy-<app>` network. Jellyfin, if ever public: a UniFi rule from cloudflared's egress to Jellyfin's address, 8096 only.
- **I-Q3 — open (tbd):** no app is public yet; cloudflared joins no app network until one is picked.
- **I-Q4 — superseded by the baseline:** no sidecars; the host serves every Service.

### Split of the infra stack (2026-12-03)

kaywoz, 2026-12-03: the MOS stack "infra" (Arcane, cloudflared, Pocket ID, Tinyauth) becomes the MOS stack **arcane** (Arcane) and the Arcane project **infra** (the rest). Container names, uids, data, secrets and Tailscale Services stay; nothing is copied. Done once, on the homenas:

1. `arcane-stack.sh` and `infra-stack.sh` (both keep every existing secret; they render `arcane-stack/mos.env` + `compose.yaml` and `infra-stack/arcane.env`).
2. A copy of `${APPDATA}/{arcane,pocketid,tinyauth,cloudflared}` first (root, 600, deleted after step 5): that MOS's stack delete leaves appdata alone is *unverified*. Then MOS UI: stop and delete the stack "infra" (its containers and networks go). The compose project name "infra" must be free before Arcane uses it.
3. MOS UI: new stack "arcane" from `arcane-stack/`, autostart on, start. Arcane comes back with its data.
4. Arcane: project "infra", pull-only git sync of `docker-compose/homenas/infra/compose.yaml` from `main`, environment from `infra-stack/arcane.env`; deploy.
5. `arcane-stack.sh --verify` and `infra-stack.sh --verify`: each container in its project, limits set, no MOS label left on the infra containers.

Downtime: Arcane for the minutes between 2 and 3; cloudflared, Pocket ID and Tinyauth until 4. None is in use yet (no public app, I-Q3; no sign-in yet).

**Pocket ID and Tinyauth, after the first start (UI, not scriptable):** at `https://pocket-id.<tailnet>.ts.net/setup` create the first admin and register a passkey (whoever reaches `/setup` first becomes admin: only admins have a grant, and the Service isn't served until the stack runs). Create the group `admins` and the OIDC client for Tinyauth: custom client ID `tinyauth`, confidential, PKCE on, callback `https://tinyauth.<tailnet>.ts.net/api/oauth/callback/pocketid`, allowed user groups `admins` only (a generated client ID instead goes in `infra-stack.conf` as `TINYAUTH_CLIENT_ID` and the Arcane project's env). Then `infra-stack.sh --client-secret` and `infra-stack.sh --whitelist` (your Pocket ID email, exactly as Pocket ID shows it). Self-signup stays off (Pocket ID's default). The script prints the exact steps with the tailnet name filled in.

**Arcane, after the first start (UI, not scriptable):** sign in with the admin password file's value and change it; add a passkey; add this repo as a Git repository (public, no credential) and one **pull-only** sync per stack (`docker-compose/homenas/<stack>/compose.yaml`, branch `main`), each with its `.env` values set in the project. Push and pull-and-push stay off.

**Tailscale follow-ups:** `svc:arcane` (Service, auto-approval for `tag:storage`, admin grant: own PRs). The socket proxy's serve and grant stay. Retire `svc:dockhand`, the Hawser grants and tests, and the infra VM's monitoring grants. **Cloudflare:** tunnel, hostnames and Access policies once I-Q3 is decided.

**Migration:** the MOS-template socket proxy (`-0301`) and Beszel agent (`-0201`) ran on the old storage box and keep their names there; this box gets its own, group 01, when the `monitoring` profile is switched on (the agent needs its key and token as files first). Keep Dockhand's data for rollback only; retire the infra VM after the rollback window.

## Stack 3 — apps

**Phase 1** (kaywoz, 2026-11-19): with `COMPOSE_PROFILES` empty, only mediasort, CannonCommander, Atuin, HedgeDoc, Filestash and RackPeek start. Profiles: `paperless` and `immich` after #255, `archivers` after tests (b), (c) and #322, `immich-ml` off. Host steps: [`config-files/mos/apps-stack.sh`](../../config-files/mos/apps-stack.sh) (`--dry-run`, then apply, `--serve`, `--verify`).

| App | Container | Network / port | Served as |
|---|---|---|---|
| mediasort | `kr-ccp-mediasort-0101` | `127.0.0.1:8089` | the mover on this host calls it directly; no Service |
| paperless-ngx | `kr-ccp-paperless-0101` + `-paperlessredis-0101` | `127.0.0.1:8000` | `svc:paperless` |
| CannonCommander | `kr-ccp-cannoncommander-0101` | `127.0.0.1:8080` | `svc:cannoncommander` |
| Immich | `kr-ccp-immich-0101`, `-immichml-0101`, `-immichdb-0101`, `-immichredis-0101` | `127.0.0.1:2283` | `svc:immich` |
| ArchiveBox | `kr-ccp-archivebox-0101` | `apps-vlan31`, fixed address | `svc:archivebox` → its VLAN 31 address, 5797 |
| ArchiveTeam Warrior | `kr-ccp-archivewarrior-0101` | `apps-vlan31`, fixed address | `svc:archivewarrior` → its VLAN 31 address, 8001 |
| Atuin | `kr-ccp-atuin-0101` | `127.0.0.1:8888` | `svc:atuin` |
| HedgeDoc | `kr-ccp-hedgedoc-0101` | `127.0.0.1:3000` | `svc:hedgedoc` |
| Filestash | `kr-ccp-filestash-0101` | `127.0.0.1:8334` | `svc:filestash` |
| RackPeek | `kr-ccp-rackpeek-0101` | `127.0.0.1:8081` | `svc:rackpeek` |

| Service | Deviation | Why |
|---|---|---|
| mediasort | prebuilt `ghcr.io/kaywoz/mediasort:latest` | built in GitHub Actions (A-Q1) |
| paperless-ngx | `read_only` via `S6_READ_ONLY_ROOT=1`; OCR languages limited to the built-ins | rootless mode can't install languages at start |
| Redis / Valkey | password in a config file | no `*_FILE` support; the healthcheck reads the file at run time |
| CannonCommander | entrypoint bypassed (`tini -- /app/cannoncommander`), `user: "${SHARE_UID}:${SHARE_GID}"`, admin password in `config.yaml` (600), port 8080 | the entrypoint needs root; a fresh install opens without a sign-in until a password is set; it writes the same files as SMB (A-Q2). No FUSE, `SYS_ADMIN` or `DAC_*` from upstream's template: rclone remotes, terminal, MCP server and WebDAV stay off |
| Immich server/ML | tag `release` | Immich publishes no `latest` |
| Immich Postgres | **E7:** a version tag | no moving tag; follows the release compose (A-Q5) |
| Immich ML | profile `immich-ml`, off (A-Q4) | the 8 GB box can't spare it; if enabled, egress via its own bridge, API unpublished |
| ArchiveBox | **E1:** uid 911, not `read_only`; admin by a one-off `createsuperuser` | `/opt/archivebox` holds the browser and plugin binaries; no `*_FILE` support |
| ArchiveTeam Warrior | **E2:** uid 1000, not `read_only`; `http_password` in a pre-made `projects/config.json` (600) | `/home/warrior/data` holds its `wget-at` binaries; the UI has no login without it |
| Atuin | `:latest`, SQLite | upstream's `latest` lags (A-Q8) |
| HedgeDoc | SQLite; session secret as the Docker secret `sessionsecret`; `latest` = 1.12.0 | HedgeDoc reads secrets by name; upstream withdrew 1.12.1/1.12.2 |
| Filestash | image's own user (1000), no `user:`; cache tmpfs owned 1000 | its binary is mode 730, and it refuses to start on a folder it doesn't own; `/admin/setup` is open until an admin password is set: set it right after the first start |
| RackPeek | uid 1654; **no authentication on its UI**; API key as `appsettings.Production.json` (600, 1654) mounted into `/app` | admins only, by grant (A-Q11); the key gates `/mcp` and the inventory API, and RackPeek has no `*_FILE` support |

**Secrets:** mediasort `token`, `tmdb`, `llm`; paperless `secret_key`, `redis_url`, `redis.conf`; CannonCommander `config.yaml`; Immich `db_password` (two copies, one per uid), `redis_password`, `valkey.conf`; HedgeDoc `session_secret`; RackPeek `appsettings.Production.json` (API key); Warrior `projects/config.json`; Filestash's admin hash in its `config.json`; ArchiveBox's superuser in its database.

**Tailscale follow-ups:** add `svc:paperless`, `svc:cannoncommander`, `svc:immich`, `svc:atuin`, `svc:hedgedoc`, `svc:filestash`, `svc:rackpeek`, auto-approved for `tag:storage`, a grant per Service (Atuin: every syncing machine). `svc:archivebox` and `svc:archivewarrior` already auto-approve `tag:storage`. Retire the mover's grant to `tag:docker:8089` (the mover is local now), the Hawser grant, the apps VM's monitoring grants and its Cockpit Service.
**UniFi follow-ups:** internet-only rules for both archiver addresses (block RFC1918 and the other VLANs); allow the homenas → them on 5797 and 8001; **device isolation on VLAN 31** (G9).

**Migration from the retired apps VM:** it is gone (2026-11-19), so nothing is copied from it. `apps-stack.sh` creates mediasort's secrets: it reuses the mover's token or generates one (both copies), and asks for the TMDB token and a new LLM key (revoke the VM's old one). Then set the mover's `CLASSIFIER_URL=http://127.0.0.1:8089` and run one dry run. Immich imports existing photos as an external library (A-Q3).

**Decisions** (kaywoz, 2026-11-17):
- **A-Q1:** mediasort built in GitHub Actions and pushed to ghcr.io; the workflow is its own PR.
- **A-Q2:** CannonCommander serves `1.data` and `tmp` only (`${SHARE_DATA}`, `${SHARE_TMP}`, under `/mnt/user`), local accounts. It runs as the **Samba-only data user** that owns both folders and that the MOS SMB shares use, so SMB and CannonCommander write as the same owner. Done on the host: both folders owned by that user and MOS's `mos` group, 755. To verify at build: it starts with the entrypoint bypassed and `read_only`; fallback is the image's root entrypoint dropping to the data user (E8).
- **A-Q3:** existing photos as a read-only external library (`${PHOTOS_LIBRARY}:/external:ro`), readable by uid 2111.
- **A-Q4:** Immich ML off. **A-Q5:** the Postgres version tag accepted. **A-Q6:** upload through paperless's UI or app. **A-Q8:** Atuin on `:latest`. **A-Q9:** HedgeDoc 1.x. **A-Q10:** both file managers; at build check Filestash's uid against the Warrior's 1000. **A-Q11:** no tinyauth; RackPeek and the Warrior limited by grant. **Updated 2026-12-03 (kaywoz, #489):** Tinyauth in the infra stack, signing in via Pocket ID, will front the Warrior and the Kopia UI by Caddy forward-auth (later PRs); RackPeek stays limited by grant.
- **A-Q12:** the archivers on VLAN 31 with internet-only UniFi rules; revisit once the lab is built.

## Stack 4 — storage

Host steps: [`config-files/mos/storage-stack.sh`](../../config-files/mos/storage-stack.sh) (`--dry-run`, then apply, `--serve`, `--verify`). The Scrutiny collector stays off (profile `cron`) while the monitoring host is down.

| App | Container | Network / port | Served as |
|---|---|---|---|
| Kopia | `kr-ccp-kopia-0101` | `127.0.0.1:51515` | `svc:kopia` (`https+insecure://`) |
| Time Machine | `kr-ccp-timemachine-0101` | `clients-vlan11`, fixed address | SMB on VLAN 11 (no Service) |
| RustFS | `kr-ccp-rustfs-0101` | `127.0.0.1:9000` (S3), `:9001` (console) | `svc:s3`, `svc:rustfs` |
| Scrutiny collector | `kr-ccp-scrutinycollector-0101` | own bridge, egress only | pushes to `svc:scrutiny` on the monitoring host |

| Service | Deviation | Why |
|---|---|---|
| Kopia | TLS with its own certificate; UI login from an htpasswd file, **user `kopia`** (the UI admits no other: kopia/kopia#880); repository password persisted by Kopia (600) | the repository server's gRPC needs TLS; no password on the command line or in env |
| Time Machine | **E4:** root, not `read_only`, six capabilities (CHOWN, DAC_OVERRIDE, FOWNER, SETUID, SETGID, NET_BIND_SERVICE) | its entrypoint writes users and the Samba config into `/etc`; each capability confirmed at build |
| Time Machine | macvlan on VLAN 11 | MOS's own Samba holds 445 on the host |
| RustFS | keys as files; console CORS limited to its Service URL | never the default `rustfsadmin`; the image defaults CORS to `*` |
| Scrutiny collector | **E5:** root, `SYS_RAWIO` + `SYS_ADMIN`, the NVMe controller devices only, `read_only`, profile `cron` | NVMe SMART needs them; collector only, runs seconds a day from MOS cron |

**Secrets:** Kopia's repository password (stored by Kopia), `htpasswd`, TLS key and certificate; Time Machine `password` (root, 600); RustFS `access_key`, `secret_key`.

**Tailscale follow-ups:** add `svc:s3` (S-Q3), auto-approved for `tag:storage`, admins first, then per client host (#28). Grants per backup client to `svc:kopia`. `svc:scrutiny` on the monitoring host plus one push grant `tag:storage` → `svc:scrutiny`: a new push flow outside §8's list, so it needs kaywoz's OK.
**UniFi follow-ups:** VLAN 13 → Time Machine's address, tcp:445 only; mDNS on for VLANs 11 and 13 if Macs on VLAN 13 should discover it.
**UniFi lesson (2026-11-22):** VLAN 11 had Device Isolation on; turning it off didn't reach the switch until the port profile was **re-applied**. Until then Macs on VLAN 11 couldn't reach the share at all (ARP unanswered, while the gateway still got through). After changing isolation on any network, re-apply the port profile (or force-provision the switch) and test client to client.

**Migration:** Kopia and RustFS are new here (a MOS-template RustFS, if any, is migrated or retired separately). Mac backups start fresh, or are copied with the share's owner changed to 2303: an older bundle on the share owned by root can't be continued until it's re-owned (`storage-stack.sh --verify` lists such bundles). The share's `VOLUME_SIZE_LIMIT` (1 TiB) is for all Macs together; Time Machine prunes its oldest backups when it's reached.

**Decisions** (kaywoz, 2026-11-17):
- **S-Q1:** containers on plain bridges reaching the host's listeners is accepted; MOS ships no firewall tooling. Condition: NFS exports, if enabled, never cover `*` or a Docker subnet. A MOS firewall plugin is parked (#339).
- **S-Q2:** Time Machine in a container on a VLAN 11 macvlan, not MOS's Samba (its `smb.conf` is in RAM `/etc`).
- **S-Q3:** the S3 API becomes `svc:s3`.
- **S-Q4:** Scrutiny as a collector-only container from MOS UI cron, pushing to the hub on the monitoring host.

## Exception register

Named exceptions to the container standard (CLAUDE.md §8). Without remap, container root is host root, so E3–E6 are the containers that matter most if one is compromised.

| # | Service | Exception | Contained by |
|---|---|---|---|
| E1 | ArchiveBox | not `read_only`; image uid 911 | non-root, `cap_drop: [ALL]`, VLAN 31 macvlan with internet-only rules |
| E2 | ArchiveTeam Warrior | not `read_only`; image uid 1000; UI login only with `http_password` | as E1; `no-new-privileges` also blocks its passwordless `sudo` |
| E3 | Homey | root, four capabilities | tested in #229; no `privileged`; VLAN 13 macvlan, no path to the host's addresses |
| E4 | Time Machine | root, not `read_only`, six capabilities | no `privileged`; VLAN 11 macvlan, no path to the host's addresses |
| E5 | Scrutiny collector | root, `SYS_RAWIO` + `SYS_ADMIN`, NVMe controller devices | collector only, controller devices only (no namespaces), runs seconds a day |
| E6 | socket proxy | root | `POST=0`, `read_only`, `127.0.0.1` + tailnet (tag:monitoring) only |
| E7 | Immich Postgres | a version tag | no moving tag exists (A-Q5) |
| E10 | Kopia backup client | root with `DAC_READ_SEARCH`, to read every app's files | `cap_drop: ALL` + that one capability, `no-new-privileges`, `read_only`; sources mounted read-only, writes only its own state folder; `proxy-kopia` only; runs minutes a day (`docker run --rm`), append-only Kopia user |
| E9 | Arcane | full Docker socket; starts as root, drops to 2202; not `read_only`, no `cap_drop` (yet) | manages only this host (no agents elsewhere); UI only via `svc:arcane`, admins only; own login with passkeys; git sync pull-only from `main`, no webhook; `127.0.0.1` port |
| E11 | Tinyauth | compose-lint CL-0020 suppressed for the service | a naming false positive (`…CLIENTSECRETFILE`, `…TOKENURL`); no secret is set as env, `--verify` checks it |
| (E8) | CannonCommander | only if the bypassed entrypoint fails at build: root entrypoint dropping to the data user | see A-Q2 |

**Further mitigations for E1 and E2**, when built: Beszel alerts on sustained CPU/network spikes, Diun (#101) and Trivy (#102) for the two images, IDS/IPS on VLAN 31 if the gateway allows it (#202). Not proposed: Falco or Tetragon (privileged eBPF agents; proportionality).

## General decisions

- **G1:** all stacks on MOS; no LXC and no VM stays.
- **G2:** one compose file per stack, one MOS stack per folder (CLAUDE.md §8's homenas exception).
- **G3:** the role is **homenas**; the Tailscale tag stays `tag:storage`.
- **G5:** container logs go to the monitoring host; driver chosen with its revival (#225).
- **G6:** VLANs 11, 13 and 31 tagged on the homenas's switch port, each with an address block outside DHCP for the macvlans.
- **G7 — 8 GB of RAM.** Sum of `mem_limit`s: media 2.8 GB, arcane 0.5 GB, infra 0.5 GB (cloudflared, Pocket ID, Tinyauth; monitoring profile off), apps 5.4 GB (Immich ML off), storage 1.3 GB, ≈ 10.5 GB of caps before MOS itself. Caps over physical RAM are fine while peaks don't line up (Jellyfin transcoding, paperless OCR, ArchiveBox's Chromium, Immich imports). Watch Beszel the first weeks; next cuts are the archivers (start on demand), then Filestash.
- **G7b — 4 CPUs** (`nproc` 4, kaywoz, 2026-11-26). Every service has a `cpus` cap, at most 3 so MOS, Samba and mergerfs keep a core: Jellyfin 3 (transcoding); Immich server, Immich ML, paperless and Kopia 2; databases, ArchiveBox, Komga, Homey, Arcane, Time Machine and RustFS 1; the rest 0.5 or less. Caps, not reservations: their sum is over 4, which is fine while peaks don't line up (as G7). A container held at its cap shows `CPU %` near `cpus` × 100 in `docker stats`; raise that cap first.
- **G8 — egress** (narrowed 2026-11-17): containers get egress through their bridge via the host; only the archivers leave through VLAN 31 (macvlan), and Jellyfin and Homey through VLAN 13 as its members. VLAN 24 isn't used by Docker.
- **G9 — device isolation on VLAN 31** (kaywoz, 2026-11-18): VLAN 31 also holds containers from other hosts, so UniFi's device isolation is on for that network: VLAN 31 clients can't reach each other through the switch, only the gateway (internet, and routed traffic such as the macvlan Services' path from the homenas). Services that need to talk across hosts do it over Tailscale with a grant. It doesn't cover macvlan containers on the same host (the kernel switches those internally); on the homenas that is only the two archivers. To verify after enabling: test (d) still answers.

## Before the build

Tests on the new box, each with throwaway containers. The remap hook was uninstalled and the remapped store removed on 2026-11-18.

- **(b) NIC watchdog bounce.** With macvlan containers running, bounce the built-in NIC as the watchdog does. Do `<nic>.<vlan>` and the containers recover, or does the watchdog need a hook that restarts them?
- **(c) NIC name.** The built-in NIC is `eth0` only while the USB adapter is unplugged; every `parent: <nic>.<vlan>` depends on it. Leave the adapter out, or pin the name.
- **(d) Host → macvlan via the router — passed** (2026-11-18): with UniFi's allow policy (the homenas → the VLAN 31 block, TCP 5797/8001) and device isolation on, the host got HTTP 200 from a test container on VLAN 31. Without the policy the zone's default block drops it. Jellyfin's policy (TCP 8096) is checked when Jellyfin runs.
- **(e) Docker stays on disk — passed** (2026-11-18): after a reboot with Docker started only by MOS, the data root is `/var/lib/docker` on the pool, unremapped, no `daemon.json`, no pre-start script.

## Go-live prerequisites

Not in these files; each closed before the stacks hold real data:

- **#322 — UniFi:** block VLANs 13, 24 and 31 → the homenas's own address; the archivers' internet-only rules; device isolation on VLAN 31 (G9); the allow rules for the macvlan Services above.
- **#255 — an offsite copy host root can't delete** (Storage Box snapshots or an append-only receiver).

## Unverified (checked at build)

- **Arcane:** whether it runs with fewer than Docker's default capabilities, and whether a pull sync removes the container of a service deleted from git (not tested, kaywoz 2026-12-12: not needed). Answered in #352: sync interval, project folders, how the MOS UI shows the stacks, reboots (see Restarts).

- **Pocket ID, Tinyauth** (#489): `read_only`, uids 2203/2204, limits and the back-channel reach verified on the host (`infra-stack.sh --verify`, 2026-12-03). First sign-in (token exchange over the back-channel) works, 2026-12-03. Open: the `groups` claim reaching Tinyauth's per-app group check; `svc:tinyauth` behind Caddy forward-auth (later PRs).
- `read_only` for cloudflared, paperless-ngx, CannonCommander, Kopia, RustFS, HedgeDoc, Filestash and the Immich containers. **Where it fails, drop it** and note it in the stack's table.
- Non-root: Immich Postgres with an arbitrary uid, Kopia.
- Image uids and ports: Filestash's uid, RackPeek's container port.
- Capability sets: Time Machine; ArchiveTeam Warrior per project.
- Homey's discovery on a macvlan address.
- Whether the containers' uids can read the host's rclone media mount (FUSE `allow_other`).
- MOS stack copies: which one MOS uses if appdata is missing, and whether a UI save overwrites a disk edit.

## Follow-ups (not built; each its own PR after the OK)

- **Tailscale:** Services, auto-approvers and grants per stack as listed; retire `tag:media`/`tag:docker` with the guests, Hawser, `svc:dockhand`.
- **UniFi** (#322): the rules listed per stack.
- **Cloudflare:** tunnel, hostnames and Access policies (I-Q3).
- **`docker-compose/CONTAINERS.md`:** move the reserved names into the main table when built.
- **mediasort image workflow** (A-Q1).
- **Scrutiny hub** on the monitoring host (#103).
