# MISTAKES.md

A running log of mistakes made while planning/building/PR'ing changes to this
repo — wrong assumptions, misread requirements, failed CI, broken applies,
anything kaywoz had to correct. Read this file in full before starting new
work. Add a new entry any time something turns out to have been based on a
misunderstanding.

The full entries up to 2026-11-19 are in
[`archive/MISTAKES-2026.md`](archive/MISTAKES-2026.md). Their rules are either
already in `CLAUDE.md` (listed at the end) or condensed into the checklist
below, one line each, tagged with the entry's date and slug so the full entry
can be found. Open the archive only when a rule needs its context.

## Entry format

New entries go under "New entries" at the end of this file, in full:

```markdown
### YYYY-MM-DD — <area/slug>

- **Trigger:** wrong assumption / CI failed / apply broke something / misunderstood request / PR rejected
- **What happened:** one or two sentences, factual, no editorializing
- **Root cause:** why it happened — bad assumption, didn't read the source, wrong field, etc.
- **Fix applied:** what was changed to correct it
- **Rule going forward:** one concrete, checkable rule to add to CLAUDE.md
  (or a pointer to the CLAUDE.md section it was added to)
```

Keep entries short and specific. The goal is a checklist that prevents repeat
mistakes, not a diary. When the new entries grow long, move them to the
archive and condense their rules into the checklist.

---

## Checklist (from archived entries)

### Asking and scoping

- Ambiguous placement, ownership or pronoun ("X is planned there", "replace it with it"): ask in one line before writing it into a plan or issue. Hardware moving between roles: restate box → role for every box and get it confirmed. *(2026-10-25 Xen Orchestra placement; 2026-11-12 hardware role swap)*
- A device name that doesn't map to a known role: ask. In issues name the role precisely, never a bare "storage host". *(2026-10-30 host guessed)*
- "Build from the earlier list" means every item is in scope; anything I'd drop or move goes to kaywoz as a question first. *(2026-11-16 stack scope)*
- "Risky workloads go to the lab" (§8) means security work that runs untrusted code or handles malware. Ordinary apps stay; flag their gaps. Log/telemetry analysis without code execution or malware stays home (§8). *(2026-11-16 risky workload; 2026-11-22 log analysis)*
- Summarising a CLAUDE.md rule: quote its wording, not its heading; if two bullets overlap, state the broader one. *(2026-11-13 management portal rule)*
- Credit the people behind a project, never a company, foundation or closed-source vendor; ask if unsure. *(2026-11-19 acknowledgements)*
- Don't infer a naming scheme from one example; ask what each part means. *(2026-11-08 container instance numbers)*

### Plans and designs

- Before offering an option, check it against decisions already made for the same component. *(2026-11-03 sshd on the tailnet address)*
- "VM" or "LXC" only where decided, "guest" otherwise; after changing a decision, grep the whole issue for the old term. *(2026-10-30 VM vs LXC)*
- Secret placement: per component, write "if this is compromised, the attacker gets …"; credentials go with the least exposed component, exposed apps get the narrowest artefact. *(2026-10-24 media credentials)*
- A control that needs platform workarounds: state the threat, what defaults already cover and what comparable appliances do; ask kaywoz first. *(2026-11-17 homenas proportionality)*
- Next-steps or status lists: check the current state of every issue/PR named; never list a closed item as open. *(2026-11-02 stale next-steps)*
- A link speed is the slower of its two ends; check both ports before calling it a hardware limit. *(2026-10-31 uplink limit)*

### Verify before asserting

- Proxy/serve targets: probe the backend's protocol (`http://` vs `https://`) or say it's unverified. *(2026-10-18 Kopia serve target)*
- A GitHub/repo setting: check it applies to the actor (user, PAT, `GITHUB_TOKEN`, app) or make the behaviour explicit in code. *(2026-10-19 weekly README auto-merge)*
- A package exists only after checking the specific release (`apt-cache policy` or the release's package page); multi-release install scripts tolerate a missing package. *(2026-10-19 package availability)*
- Before naming a cause, check it on the affected host with one command. *(2026-10-19 `grep -q` after a pipe)*
- Before planning services, timers or logging on a host, confirm base OS and init (`/etc/os-release`, `cat /proc/1/comm`). *(2026-10-25 systemd on the MOS host)*
- Before adding an agent or service, check what already runs on the host (`systemctl list-units`, `docker ps -a`, listening ports). *(2026-11-08 infra Beszel agent)*
- Checks of an app's behaviour follow its source/docs, including states where it legitimately does nothing. *(2026-11-08 beszel-agent.sh verify)*
- `cpus`/`mem_limit` sized from the host's real `nproc` and `free -g`, not a figure from chat. *(2026-11-10 Ollama CPU limit)*
- `cap_add`/`cap_drop`/uid variables: read the image's entrypoint first; prefer its own non-root `user:` mode. *(2026-11-09 Dockhand user setup)*
- Users, groups, uids or paths for a third-party installer: grep its install scripts for what it creates. *(2026-11-11 T-Pot reserved username)*
- A CLI not used before in this repo: check its usage line before handing it over. *(2026-11-16 `btrfs device stats`)*
- What a CLI does to the session it runs in (network, SSH, firewall): check docs/source; steps that can drop the operator's connection are a final manual step, never mid-script. *(2026-11-03 Tailscale SSH switch)*
- Test a setting through the path the platform uses (boot script or UI), and read that code before saying a setting has no effect. *(2026-11-17 `docker_options`)*
- After starting a daemon, poll for readiness before checking its state; a first failed probe is not a result. *(2026-11-17 remap checked before Docker was up)*
- Key fingerprints across tools: state the format (MD5 vs SHA256) and give the command; check in `ssh -v` that the intended key was offered. *(2026-11-11 SSH key fingerprint formats)*
- A secret handed to an app: enforce the app's own validation (policy, length, format) in the script. *(2026-11-19 Arcane admin password)*

### Commands handed to kaywoz

- Values that rewrite a host's config come from that host (`grep` the current value, `tailscale ip -4 HOST`), never from another host or typed by hand. *(2026-11-02 guest NIC name; 2026-11-08 Dozzle host list)*
- Edits to a list in a config file are a full, idempotent rebuild, not an append. *(2026-11-08 Dozzle host list)*
- Downloads and command output go to `T=$(mktemp)`, checked non-empty (`[ -s "$T" ]`), then moved into place; live files are written only after `&&` on success (`diff … || true`, never `;`). *(2026-11-09 compose download; 2026-11-11 empty key file)*
- Files a non-root process reads get an explicit mode (`install -m 644`); Dockerfiles use `COPY --chmod` for non-root images. *(2026-11-10 mktemp file modes)*
- Placeholders never use `<>` or other shell metacharacters; use plain words like `OLD_HOST_IP`. *(2026-11-16 placeholder read as a redirect)*
- Display names in host-local config (`.env`, UIs) are the host's MagicDNS name; the role-name rule applies to git only. *(2026-11-07 Dozzle host label)*

### Scripts

- `pipefail` scripts never pipe into `grep -q`; use `grep … >/dev/null`. *(2026-10-19 `grep -q` after a pipe)*
- `set -e` scripts: tolerate the non-fatal exit codes of monitoring tools (`smartctl`, `nvme`, …) explicitly, and add an `ERR` trap naming the line. *(2026-11-16 soak script and `smartctl`)*
- Load or background scripts: check prerequisites before load, `trap` that kills the process group, stop instructions as `kill -- -PGID`. *(2026-10-23 disk load test)*
- Third-party release assets are selected by exact name for the target, never by index; fail closed when missing. *(2026-11-03 dysk release asset)*
- Scripts holding an `flock` fd close it for every child that may outlive them (`9>&-`); read-only modes take no lock. *(2026-11-07 lock fd inherited; 2026-11-17 watchdog lock)*
- Idempotency checks in config patches match active lines only (anchor `^\s*` without `#`); read the target's current lines, commented ones included. *(2026-11-11 T-Pot idempotency check)*
- A documented placement rule for host-local paths is enforced in the script (`stat -c %d` vs `/`). *(2026-11-10 media mount cache in RAM)*
- Hooks that recreate RAM `/etc` state check every piece (user, group, subuid, subgid, config) on its own; reboot-test after MOS UI changes that touch users. *(2026-11-17 remap user without its group)*
- On MOS, files go on the boot stick only when they must work without the pool; Docker-related files live in appdata. *(2026-11-19 stack script files on the boot stick)*

### Git, PRs and the board

- **Every push and every `gh pr edit` to an existing PR is gated in the same command:** `[ "$(gh pr view N --json state --jq .state)" = OPEN ] && …`. Not `OPEN` → new branch from `main`, new PR. Repeated three times. *(2026-11-03, 2026-11-11, 2026-11-17 pushed to a merged PR)*
- Board items are `owner/repo#N` (from `content.repository`); every `gh issue` write takes `-R owner/repo`; check the title before closing. *(2026-11-19 issue closed in the wrong repo)*

### Rules already in CLAUDE.md

These archived entries are fully covered by the section named; no extra rule:
§1/§2 read the live file or workflow list (2026-10-03 migration plan, workflow names) ·
§2 re-read before editing (2026-10-04 overwrite) ·
§2 app docs, name the page (2026-10-18 Dozzle agent, 2026-10-26 port flag) ·
§2 merged is not deployed (2026-10-18 live compose) ·
§3 exact provider pins + lock file (2026-10-03 provider version drift) ·
§4 state keys, read unredacted (2026-10-03 backend key) ·
§4 PII, unix accounts, device names, DNS scope, `-y` names (2026-10-03 local account name, resource name in PR; 2026-10-04 device names in DNS data; 2026-10-10 generic alias) ·
§5 `git show --stat` (2026-10-03 rename incomplete) ·
§5 probe tokens, smallest scope set (2026-10-04 gh token permissions, board token scopes) ·
§8 container register (2026-11-08 container instance numbers) ·
§8 Hawser hosts (2026-11-09 Hawser scope) ·
§8 host steps as scripts (2026-11-19 doc instead of a script) ·
§8 acknowledgements (2026-11-19).

---

## New entries

### 2026-11-20 — docs (CLAUDE.md split over-estimated)

- **Trigger:** wrong assumption
- **What happened:** the approved split plan moved rclone `-P`, "host steps ship as a script" and the `:latest` rule into path-scoped rule files and promised about 35% less root CLAUDE.md. Those rules also govern commands and proposals given in chat, before any file is opened, so moving them would have dropped them there. Kept in root, the saving is about 13%.
- **Root cause:** sorted rules by the folder they mention, not by when they are needed (planning and chat vs. editing a file in that area).
- **Fix applied:** those rules stay in root CLAUDE.md; only file-editing rules moved; the PR states the smaller saving.
- **Rule going forward:** before moving a rule into a path-scoped file, check whether it also applies to chat output (commands handed over, proposals); if so, it stays in root CLAUDE.md.

### 2026-11-20 — docs (`/memory` check for rule files)

- **Trigger:** wrong assumption — the check didn't show what it was meant to
- **What happened:** the verification step for the path-scoped rules told kaywoz to run `/memory` and look for `.claude/rules/*.md`. `/memory` only lists CLAUDE.md files and the auto-memory folder, not rule files, so the check showed nothing either way.
- **Root cause:** described the menu from the memory docs page (part of which came back only as a summary) instead of confirming what `/memory` displays.
- **Fix applied:** verified instead in a cloud session on the PR branch, where reading `docker-compose/CONTAINERS.md` loaded `compose.md` and `readme.md` only; kaywoz got a check that asks the session itself.
- **Rule going forward:** before giving kaywoz a UI or slash-command check, confirm what that screen actually shows; if unconfirmed, say so and give a check whose output is certain.

### 2026-11-20 — chat (steps without a way to do them)

- **Trigger:** misunderstanding corrected by kaywoz
- **What happened:** to verify PR 377 I gave kaywoz steps like "pick the branch when you start the session" for claude.ai/code. The UI showed no branch picker, and I hadn't checked that one exists.
- **Root cause:** described a UI from assumption and wrote tasks as prose instead of commands or exact click paths.
- **Fix applied:** offered a route with no UI step (merge, then test on `main`, revert if it fails).
- **Rule going forward:** every step for kaywoz is a copy-paste command or an exact, checked click path. If I can't confirm a UI path, say so and give a route that needs no UI step.

### 2026-11-20 — docs (NAMING rule scoped to compose)

- **Trigger:** misunderstanding corrected by kaywoz
- **What happened:** the CLAUDE.md split (PR 377) moved the "Names" bullet into `.claude/rules/compose.md`, which loads only for `docker-compose/` files. NAMING.md covers everything logical (devices, LXCs, tools, containers), so the rule was missing for any other naming work.
- **Root cause:** sorted the bullet by its example (container register) instead of by its scope (every logical name).
- **Fix applied:** "Names" moved back into CLAUDE.md §8, unchanged.
- **Rule going forward:** before moving a rule into a path-scoped file, check that every case it covers lies under those paths; repo-wide standards (naming, PII, security summaries) stay in root CLAUDE.md.

### 2026-11-22 — homenas (Kopia UI user)

- **Trigger:** misunderstanding found on the host
- **What happened:** the storage setup and `storage-stack.sh` asked for any "Kopia UI user" for the htpasswd file. Kopia's web UI only admits the account named `kopia`; any other htpasswd user gets "UI Access denied".
- **Root cause:** relied on the `--htpasswd-file` flag description without checking how the UI authenticates; the rule is only in the maintainer's comment on kopia/kopia#880, not on kopia.io.
- **Fix applied:** htpasswd rewritten on the host with the user `kopia`; the script writes `kopia` and `--verify` checks it (PR 387).
- **Rule going forward:** before letting a script or step choose a login name for an app, check the app's issue tracker as well as its docs for constraints on that name; prefer a fixed, verified value over a prompt.

### 2026-11-22 — plans (log analysis placed in the lab)

- **Trigger:** misunderstanding corrected by kaywoz
- **What happened:** the plan for a local redaction tool with cloud LLM analysis put it in the XCP-ng lab as a "risky workload", because the checklist listed "forensics". kaywoz: the data (exported logs) isn't inherently risky; there's no code execution and no malware, so it can run at home.
- **Root cause:** matched the keyword "forensics" in the checklist instead of the reason for the rule (untrusted code, malware).
- **Fix applied:** §8 now defines "risky" (untrusted code or malware) and says log/telemetry analysis may run at home; the checklist line was updated.
- **Rule going forward:** CLAUDE.md §8, "Risky means …". Place a workload by what it executes or handles, not by its topic.

### 2026-11-23 — chat (guessed checkout path)

- **Trigger:** command failed on the host
- **What happened:** a board command for the admin Mac started with `cd ~/github/home0ps`. The checkout isn't under the home folder's `github`, so `cd` failed; the earlier, working command had used `cd home0ps` from kaywoz's `github` folder.
- **Root cause:** wrote an absolute path from assumption instead of reusing the path form that had already worked.
- **Fix applied:** re-issued the command with `cd home0ps`, run from the `github` folder.
- **Rule going forward:** paths in commands for kaywoz's machines come from a path that already worked in the session, or from a lookup on that machine; never an assumed absolute path.

### 2026-11-26 — compose (container groups chosen for kaywoz)

- **Trigger:** misunderstanding corrected by kaywoz ("no stop")
- **What happened:** asked how to resolve a container-name clash, Claude offered `kr-ccp-socketproxy-0201` and `kr-ccp-beszelagent-0201` as free, though the register still listed them for retired hosts. On finding that, Claude picked `0601`/`0301` itself and started rewriting the register. kaywoz stopped it: groups follow hosts and stacks (homenas `01`; on the monitoring host, services also on the homenas `02`, the rest `01`), and the retired hosts' rows no longer count.
- **Root cause:** read only part of the register before writing the option, then treated a naming decision as Claude's to make once the offered option failed.
- **Fix applied:** names and register follow kaywoz's scheme; retired rows moved to `archive/docker-compose/CONTAINERS-retired.md`.
- **Rule going forward:** container group numbers are kaywoz's decision (see the CONTAINERS.md rule). Read the whole register before proposing one; if a proposed option turns out wrong, stop and ask again instead of choosing.

### 2026-11-26 — chat (`newgrp` not on the host)

- **Trigger:** command failed on the host
- **What happened:** to pick up a new `docker` group in an open shell, Claude handed kaywoz `newgrp docker`. The monitoring host (Ubuntu 26.04) has no `newgrp`: `command not found`.
- **Root cause:** gave a command not used before in this repo without checking it exists on that host (repeat of the checklist rule "A CLI not used before in this repo: check its usage line").
- **Fix applied:** a fresh login shell instead (`exec sudo -iu "$USER"`, or reconnect), which reads the group list again.
- **Rule going forward:** a command not used before in this repo is checked for that host's OS and release (package contents or a `command -v` step in the handed-over block) before it is given to kaywoz.

### 2026-11-26 — chat (host label as a `#` line in zsh)

- **Trigger:** command failed on the host
- **What happened:** command blocks for the monitoring host started with a `# host, account` comment line. kaywoz's shell there is zsh without `INTERACTIVE_COMMENTS`, so pasting the block printed `zsh: command not found: #`.
- **Root cause:** assumed a pasted `#` line is a no-op in every shell; interactive zsh only treats it as a comment with that option set (`gadz.zsh` doesn't set it).
- **Fix applied:** proposed `setopt INTERACTIVE_COMMENTS` in `config-files/shell/gadz.zsh`; until then, host labels go on the line above the block.
- **Rule going forward:** in commands for kaywoz's shells, put the host label outside the code block unless the target shell is known to accept `#` lines interactively.

### 2026-11-26 — docs (`rpi` left in the README layout row)

- **Trigger:** wrong assumption
- **What happened:** the PR moving the monitoring host to the N305 archived `config-files/rpi/`, but `README.md` still lists `rpi` (with `HARDENING.md`) under `config-files/`.
- **Root cause:** searched for `config-files/rpi` and `Raspberry Pi 5`, not for the bare folder name.
- **Fix applied:** removed in the follow-up PR.
- **Rule going forward:** after moving a folder, grep for its bare name as well as its path (`git grep -nw NAME`).

### 2026-11-26 — monitoring (empty HC_SECRET_KEY after the deploy walkthrough)

- **Trigger:** apply broke something
- **What happened:** the monitoring deploy walkthrough copied `.env.example` to `.env` and said `hc-setup.sh` would generate `HC_SECRET_KEY`. The example holds an empty `HC_SECRET_KEY=` line; the script only checked that the key name exists, so it generated nothing. Healthchecks ran with an empty secret key and answered every request with 500.
- **Root cause:** described what the script does from its comment, not from its check; the walkthrough and the script's presence-only `grep` combined into the failure.
- **Fix applied:** `hc-setup.sh` treats an empty value as missing, replaces the line and fails if it is still empty; kaywoz got commands to set the key on the host.
- **Rule going forward:** when a walkthrough copies an example file, read every script check that later reads it; "key present" checks test for a value (`^KEY=..*`), not the key name.

### 2026-11-26 — tailscale (`tofu fmt` not run before push)

- **Trigger:** CI failed
- **What happened:** removing the longest key (`"cockpit-janky"`) from `iac/tailscale-services/services.tf` left the other keys in its group padded for it; the PR `plan` job failed at `tofu fmt -check`.
- **Root cause:** edited HCL in a session without `tofu` and pushed without formatting or checking the `=` alignment.
- **Fix applied:** realigned the group (`=` one space after the longest key in each group of consecutive lines).
- **Rule going forward:** after editing a `.tf` file, run `tofu fmt -check -diff` on it; without `tofu`, check `=` alignment per group of consecutive lines by script before pushing.

### 2026-11-26 — shell (gadz "reinstall" step)

- **Trigger:** command failed on the host
- **What happened:** after the gadz PR merged, Claude told kaywoz to reinstall gadz with `install.sh`. The installer only adds `source <checkout>/config-files/shell/gadz.zsh` to `~/.zshrc`, so the Mac kept loading the old file from the checkout's current branch; `gadz --reset` passed `--reset` to ssh (`illegal option`).
- **Root cause:** described what the installer does without reading it.
- **Fix applied:** steps to switch the checkout to `main` (or source the `main` version) and reload the shell.
- **Rule going forward:** before telling kaywoz how to pick up a change, read how it is installed (copied, linked or sourced from the checkout) and give the step that matches.

### 2026-11-26 — ubuntu (new host folders without checking precedent)

- **Trigger:** misunderstanding corrected by kaywoz
- **What happened:** the Kopia backup draft put its settings in `/etc/h0ps/kopia-backup.conf` and its state in `/var/lib/h0ps/kopia-backup/`. No script used these before: the homenas scripts keep `<script>.conf` and `<script>/` in `<appdata>/home0ps/` (CLAUDE.md §8 file names), and the only name on Ubuntu hosts is `home0ps` (`beszel-agent.service.d/home0ps.conf`). `h0ps-` is the prefix for tool names, not folders.
- **Root cause:** chose where a script reads and writes host files without grepping the repo for the existing convention (repeat of masque-ir's "where the tool reads data is kaywoz's decision").
- **Fix applied:** kaywoz chose `/etc/home0ps/<script>.conf` and `/var/lib/home0ps/<script>/` (CLAUDE.md §8 file names).
- **Rule going forward:** before a script gets a new host path, `git grep` the existing scripts for where theirs live and reuse that; if nothing fits, propose the path to kaywoz instead of choosing it.

### 2026-11-26 — ubuntu (Kopia account named backup@<role>)

- **Trigger:** misunderstanding corrected by kaywoz
- **What happened:** `kopia-backup.sh` connected as `backup@<role>`. kaywoz: an account that moves data is always `mover@<hostname>`.
- **Root cause:** named a new account myself instead of asking for the convention (none was written down).
- **Fix applied:** the script connects as `mover@<hostname>`, the hostname read on the host at run time; the convention is in CLAUDE.md §8 (Names).
- **Rule going forward:** new accounts follow CLAUDE.md §8 Names; if no rule covers the kind of account, ask before naming it.

### 2026-11-26 — compose (pinning offered against §8)

- **Trigger:** wrong assumption
- **What happened:** proposing compose-lint for home0ps from a masque-ir session, Claude asked kaywoz to decide between digest pinning and turning the `:latest` rule off. CLAUDE.md §8 already says images stay on `:latest` and not to propose pinning.
- **Root cause:** planned home0ps work without reading home0ps's CLAUDE.md, because the session started in another repo.
- **Fix applied:** CL-0004 and CL-0019 are off in every stack's `.compose-lint.yml`, with §8 as the reason.
- **Rule going forward:** before proposing anything for home0ps from another repo's session, read home0ps's CLAUDE.md and the matching `.claude/rules/` file (CLAUDE.md header).

### 2026-11-26 — planning (§8 "no extra boxes" read as "no extra VMs")

- **Trigger:** misunderstanding corrected by kaywoz
- **What happened:** comparing secret stores, Claude ruled out a self-hosted vault (OpenBao, Infisical) as "a new box, against §8". kaywoz: §8's "no extra boxes" is about physical hardware; VMs are allowed.
- **Root cause:** read "boxes" as any new host, physical or virtual, without asking.
- **Fix applied:** CLAUDE.md §8 says "boxes" means physical hardware and that VMs are allowed.
- **Rule going forward:** §8 proportionality limits new physical hardware, not VMs; weigh a VM by its own cost (tier, backups, upkeep), not by §8.

### 2026-11-26 — chat (`sudo install … /dev/stdin` failed on Ubuntu 26.04)

- **Trigger:** command failed on the host
- **What happened:** the step that writes `/etc/home0ps/kopia-backup.conf` piped `printf` into `sudo install -m 600 /dev/stdin FILE`. On the monitoring host (Ubuntu 26.04, root shell) it failed with `install: No such file or directory`.
- **Root cause:** handed over a pipe-through-sudo form not used before in this repo and not checked on that release; Ubuntu 26.04 ships sudo-rs and uutils, and the exact cause is unverified (`baseline.sh`'s own `install … /dev/stdin` without sudo works there).
- **Fix applied:** `(umask 077; printf … > FILE)` in the root shell.
- **Rule going forward:** files written from a command handed to kaywoz use a shell redirect under `umask 077` (in a root shell, or `sudo sh -c '…'`), never `sudo install … /dev/stdin` from a pipe.

### 2026-11-26 — git (pushed to a merged PR, fourth time)

- **Trigger:** wrong assumption
- **What happened:** a `MISTAKES.md` commit was pushed to `claude/monitoring-kopia-backup` after its PR had merged; the open-state check ran after the push, not in the same step.
- **Root cause:** pushed first and checked after, in a cloud session where the gate is an MCP call that can't sit in the push command.
- **Fix applied:** the commit moved to a new branch from `main` with its own PR.
- **Rule going forward:** in cloud sessions, the `pull_request_read` state check is the call immediately before every push to an existing PR branch; no other work between them (home0ps-pr skill §1).

### 2026-11-26 — ubuntu (Kopia URL without a port)

- **Trigger:** command failed on the host
- **What happened:** `kopia-backup.sh --setup` on the monitoring host failed: `invalid target address "kopia.<tailnet>.ts.net:": missing port after port-separator colon`. The documented example `KOPIA_URL=https://kopia.<tailnet>.ts.net` had no port; Kopia's gRPC client needs one.
- **Root cause:** wrote the example from the URL form browsers accept, without checking how Kopia's repository-server client parses it (the docs' examples all carry a port).
- **Fix applied:** the script adds `:443` when the URL has no port; the example shows it.
- **Rule going forward:** URLs handed to a client other than a browser are written with an explicit port, as in that client's docs.

### 2026-11-26 — homenas (Kopia `acl remove` without `--delete`)

- **Trigger:** command failed on the host
- **What happened:** the server-side Kopia step `kopia server acl remove RULE_ID` only printed `would delete entry …, pass --delete to actually delete` on Kopia 0.23, so the default `FULL` snapshot rule stayed and the append-only test showed a delete was allowed.
- **Root cause:** took the command from Kopia's docs page, which omits `--delete`, without checking the installed version's usage line (repeat of the checklist rule "A CLI not used before in this repo: check its usage line").
- **Fix applied:** `kopia server acl remove ID --delete`; `acl list` checked afterwards.
- **Rule going forward:** for a destructive subcommand of a tool not used before, check its `--help` on the installed version (or its source at that tag) for a confirm or dry-run flag before handing the command over.

### 2026-11-27 — backup (Kopia retention for append-only clients)

- **Trigger:** wrong assumption
- **What happened:** Claude told kaywoz that append-only Kopia clients can't apply retention, so pruning would need its own schedule on the homenas, and that snapshot runs might fail once old snapshots existed. Kopia's source shows the opposite: for repository-server clients the server applies the retention on the client's behalf, needing only APPEND (`snapshot/policy/expire.go`, `internal/server/grpc_session.go`). The real gap was elsewhere: the default ACL gives each user FULL on its own policy, so a compromised client could shorten its retention and have the server delete its history.
- **Root cause:** reasoned from the ACL levels alone without reading how the server handles retention.
- **Fix applied:** `--server` sets retention per client (`mover@<host>`) and makes policies read-only for `mover@*`; `--test-append-only` also checks a policy change is refused.
- **Rule going forward:** before describing how a tool enforces something (deletes, retention, ACLs), read the code path that does it, not just the permission names.

### 2026-11-27 — mos (bytecode committed)

- **Trigger:** wrong assumption
- **What happened:** Claude syntax-checked `media-sort.py` with `python3 -m py_compile`, which wrote `config-files/mos/__pycache__/*.pyc`, then committed with `git add -A config-files/mos` and pushed the bytecode file to a PR branch.
- **Root cause:** assumed the repo ignored `__pycache__/` and staged a whole folder without reading `git status` first.
- **Fix applied:** removed the file in a follow-up commit; `.gitignore` now ignores `__pycache__/`.
- **Rule going forward:** check Python syntax with `python3 -c 'import ast,sys; ast.parse(open(sys.argv[1]).read())' FILE` (writes nothing), and read `git status -s` before every commit; stage files by name.

### 2026-11-27 — chat (steps as instructions, not commands)

- **Trigger:** misunderstood request
- **What happened:** the sample rewrite for the new writing rules gave kaywoz steps as "put `HC_PING_KEY` in these files (600, root)" and "set each period in the UI", not commands to run.
- **Root cause:** the rule draft covered order and length only; it said nothing about the form of a step, so file-and-instruction steps passed.
- **Fix applied:** both steps rewritten as one-liners (key read with `read -s`, periods set through the Healthchecks API).
- **Rule going forward:** CLAUDE.md §9 chat: every **Do** step that changes a host or service is a copy-paste one-liner; a click path only where no CLI or API exists.

### 2026-11-28 — workflows (unprobed gh command)

- **Trigger:** wrong assumption
- **What happened:** Claude handed kaywoz `gh workflow run retired-sweep.yml` for the Mac; it failed with HTTP 403, because the Mac's fine-grained token has no Actions write permission.
- **Root cause:** didn't probe the command with the token it would run under (CLAUDE.md §5) before handing it over.
- **Fix applied:** the run was started from the session's GitHub connection instead.
- **Rule going forward:** a `gh` command for kaywoz's Mac that writes (workflow runs, issues, projects) states the permission it needs; if it can't be probed, run it from the session or give the web click path.

### 2026-11-28 — mos (SnapRAID first sync blocked)

- **Trigger:** wrong assumption, found by `--dry-run` on the host
- **What happened:** `snapraid-run.sh` (PR 440) failed every run when a parity or content file was missing. The homenas array had never been synced (no parity or content files, 618,036 files added), so the script could never run its first sync.
- **Root cause:** assumed the array was already synced from the #310 test-box note ("first sync finished"), without checking for the content files on the live host.
- **Fix applied:** `--init` runs the first sync only while no content file exists; normal runs still refuse missing files (PR 442).
- **Rule going forward:** a guard that refuses to run on missing state needs a documented first-run path; check the live host's state (files present, last run) before writing it, not a test box's notes.

### 2026-11-28 — mos (SnapRAID scrub options not checked)

- **Trigger:** command failed on the host
- **What happened:** the weekly full scrub in `snapraid-run.sh` ran `snapraid scrub -p full -o 0`. SnapRAID 14.9 refuses that: "You can specify -o, --older-than only with a numeric percentage", so the scrub exited after 2 s.
- **Root cause:** combined two flags from the manual without checking the installed version's rules for using them together (repeat of "A CLI not used before in this repo: check its usage line"); `--verify` only checked that each flag exists.
- **Fix applied:** `scrub -p full` alone (PR 445).
- **Rule going forward:** for a combination of flags not used before, run it once on the host in a mode that fails fast (or read the tool's source for the check) before it goes into a scheduled script; a flag existing doesn't mean it combines.

### 2026-11-29 — mos (nic-watchdog env file assumed)

- **Trigger:** command failed on the host
- **What happened:** the reinstall one-liner for `nic-watchdog.sh` (kaywoz/home0ps#451) removed `HC_URL` from `/boot/config/home0ps/nic-watchdog.env`. The homenas has no such file (the watchdog runs on defaults and has never pinged), so `grep`/`sed` failed and the `--check` chained after them never ran. The install itself succeeded.
- **Root cause:** wrote a step that edits a host file from the repo's `.env.example` without checking the file exists on the host; the open #225 line for the watchdog check was the hint (repeat of 2026-11-28 "check the live host's state").
- **Fix applied:** separate `--check` step; pings enabled only by writing the env file with the ping key copied from the host's own `snapraid-run.conf`.
- **Rule going forward:** a step that edits an existing host file tests for it first (`[ -f F ] && … || echo "F missing: …"`) and never chains the verify step behind that edit.

### 2026-11-29 — chat (cron lines and periods left implicit)

- **Trigger:** misunderstanding corrected by kaywoz
- **What happened:** host steps for the MOS scripts said checks appear "after the next cron run" and "set their periods as listed in #225", with no cron lines, no intervals and no MOS UI path. kaywoz: "how and where do i set the cron jobs in mos and with which interval? that needs to be explicit".
- **Root cause:** pointed at script headers and an issue instead of putting the schedule in the reply; the MOS UI path for cron jobs was never written down in the repo.
- **Fix applied:** the reply lists every cron line with its interval, a read-only check of the active lines, and the Healthchecks period per check.
- **Rule going forward:** a step that depends on a schedule or setting gives the exact line or value in chat (cron line, interval, period), never "as in the script" or "as in #N"; an unconfirmed UI path is marked unconfirmed.

### 2026-11-30 — plans (off-site script placed in appdata)

- **Trigger:** misunderstanding corrected by kaywoz ("why not store the script in boot where the other scripts lie?")
- **What happened:** the off-site copy plan put `offsite-copy.sh` in `<appdata>/home0ps/` because it needs the pool, following the 2026-11-19 checklist line. `snapraid-run.sh`, which also needs the pool, lives on the boot stick by kaywoz's choice (2026-11-28) so a missing pool still ends in a `/fail` ping; that reason applies to every scheduled job with a Healthchecks check.
- **Root cause:** applied the general checklist rule without checking the newer, more specific precedent for scheduled pool jobs.
- **Fix applied:** the plan puts the script and its conf in `/boot/config/home0ps/`.
- **Rule going forward:** scheduled MOS jobs with a Healthchecks check live on the boot stick (`/boot/config/home0ps/`), so a missing pool still pings `/fail`; appdata holds Docker-related files and data only.

### 2026-11-30 — monitoring (verify probed a container that had just restarted)

- **Trigger:** wrong result on the host
- **What happened:** applying kaywoz/home0ps#462, `monitoring-stack.sh` recreated Healthchecks in its `up` step and then `verify` probed `127.0.0.1:8085` once, 12 s after the start, and reported `FAIL healthchecks not answering`. Polling showed it answered within 5 s, healthy, no restarts.
- **Root cause:** the script's port check was a single probe, against the existing checklist rule "after starting a daemon, poll for readiness before checking its state".
- **Fix applied:** `answers()` polls each UI port for up to 60 s before failing.
- **Rule going forward:** checklist rule already covers it (2026-11-17 remap checked before Docker was up); every verify step that can follow a (re)start polls.

### 2026-11-30 — chat (secret generator gave no visible result)

- **Trigger:** command failed on the host ("i did not get secrets back")
- **What happened:** the step for the Storage Box passwords piped a `python3 -c` generator into `pbcopy` on the admin Mac. It printed nothing by design, so kaywoz saw no result; whether the clipboard was empty or `python3` was missing on the Mac is unconfirmed.
- **Root cause:** handed over a step whose only output was invisible (clipboard), with no confirmation line, and relied on `python3` on the Mac without checking it is there (repeat of 2026-11-26 "a command not used before … is checked for that host").
- **Fix applied:** replaced with a `tr`/`grep` loop (no python) that copies the value and prints `copied: 32 chars`.
- **Rule going forward:** a step that creates a secret on kaywoz's machine prints a confirmation without the value (length, item name), and uses only tools already used on that host.

### 2026-11-30 — hetzner (Storage Box username in a public apply log)

- **Trigger:** misunderstanding corrected by kaywoz
- **What happened:** the apply of the new Storage Box printed the subaccount username (`Creation complete … [name=uNNNNNN-subN]`) in the public Actions log. Claude noticed it only after the apply and offered to mask it later.
- **Root cause:** didn't check what the provider prints for a new resource (its identifier in `[name=…]`, `server`, `username`) before the first apply in a public repo; CLAUDE.md §4 keeps account names out of PRs and commits, but the plan and apply logs are public too.
- **Fix applied:** `deploy-hetzner.yml` redacts `uNNNNNN[-subN]` in plan and apply output (kaywoz/home0ps#469); the logs of the run that printed it were deleted.
- **Rule going forward:** before the first apply of a new resource type, check which attributes the provider prints in plan and apply (identifier, computed fields); account names or usernames among them are redacted in the workflow before the PR merges.

### 2026-11-30 — mos (Storage Box host key mismatch in offsite-copy.sh --setup)

- **Trigger:** command failed on the host
- **What happened:** `offsite-copy.sh --target storagebox --setup` failed its reachability test with `knownhosts: key mismatch`. `--setup` pinned only the server's ed25519 key (`ssh-keyscan -t ed25519`); rclone's SFTP backend doesn't narrow the negotiated host-key algorithms to what `known_hosts_file` holds, so the server presented another key type.
- **Root cause:** tested the script against local folders only; the SFTP host-key path was never exercised, and rclone's host-key handling (`backend/sftp/sftp.go`) wasn't read before pinning one key type.
- **Fix applied:** the connection string sets `host_key_algorithms=ssh-ed25519`; `--verify` checks it; the host got a one-liner adding it to the existing section.
- **Rule going forward:** before pinning a host key for a client, read how that client negotiates host-key algorithms and pin with a matching restriction; a remote path not exercised in tests is named as untested in the PR (it was, but not as the SSH handshake).

### 2026-11-30 — workflows (tailnet hostname in a public Actions log)

- **Trigger:** wrong result in CI, found on the first manual run of `storadera-cleanup.yml`
- **What happened:** `HCIO_STORADERA_CLEANUP_URL` held the self-hosted Healthchecks URL instead of a Healthchecks.io one. The runner couldn't resolve it, and curl's error (`Could not resolve host: healthchecks.<tailnet>.ts.net`) printed the tailnet name in the public log; GitHub masks only the full secret, not parts of it. The run's logs were deleted.
- **Root cause:** `cleanup.sh` let curl's stderr through to a public log, and the secret's form wasn't checked; the PR said "public log: counts only" but only rclone's output was kept out.
- **Fix applied:** every curl in the job sends stderr to /dev/null and logs a fixed message; `--verify` requires an `https://hc-ping.com/` URL.
- **Rule going forward:** in a public workflow, every command that gets a secret (URL, token, host) runs with its output and errors kept out of the log; check a secret's form in `--verify` before first use.

### 2026-12-02 — mos (Storadera rejects object lock GOVERNANCE)

- **Trigger:** command failed on the host
- **What happened:** the copy 4 seed (`offsite-copy.sh --target s3`) failed every upload with `InvalidArgument: GOVERNANCE mode not implemented` (HTTP 501). The approved plan and the script set object lock GOVERNANCE 7 days on every upload.
- **Root cause:** the plan relied on Storadera's permission table listing PutObjectRetention, which says an operation exists, not which lock modes it accepts; the mode was never tried on one object before seeding, and the mock S3 used in tests accepts both modes.
- **Fix applied:** seed stopped; lock mode to be decided by kaywoz after a one-object test of COMPLIANCE on the bucket.
- **Rule going forward:** before a job relies on a provider feature with variants (lock modes, storage classes, checksum types), write one test object with the exact variant on the real service and read it back; a mock passing is not evidence.

### 2026-12-02 — chat (recovery drill ended without a message)

- **Trigger:** command failed on the host ("i did not get: restored: …")
- **What happened:** the copy 3 recovery drill for the admin Mac ran under `set -euo pipefail` and picked a file with `rclone lsf -R … | head -n 1`. It ended without the `restored:` line or any error; most likely `head` closed the pipe, rclone exited non-zero and `pipefail` + `set -e` stopped the script silently (not confirmed from the host's output).
- **Root cause:** a `pipefail` block piped into a command that stops reading early (same class as the checklist's `grep -q` rule), and no `ERR` trap naming the line; the recursive listing also covered all of `2.backup`.
- **Fix applied:** the drill lists into a file first, picks from that file, lists only `2.backup/kopia`, and has an `ERR` trap that prints the failing step.
- **Rule going forward:** in `pipefail` commands, never pipe a producer into `head`, `grep -q` or anything that stops reading early; write to a file or variable first. Every multi-step block handed to kaywoz has an `ERR` trap that names the step.

### 2026-12-02 — mos (kopia-backup.sh waited on a lock without saying so)

- **Trigger:** wrong result on the host ("it just waits here")
- **What happened:** the first `kopia-backup.sh` run on the homenas printed nothing and sat still. It was most likely waiting up to 120 min per lock for an off-site or SnapRAID run (holder not yet confirmed); the script logs only when the wait times out.
- **Root cause:** copied `offsite-copy.sh`'s silent `flock -w` without asking what an operator sees while a hand-started run waits; the sandbox tests only covered a lock that was already held with `LOCK_WAIT_MIN=0`.
- **Fix applied:** each lock is tried at once; when held, the script logs that it waits, for how long and which processes hold it, and logs again when it gets the lock.
- **Rule going forward:** a script that can wait (locks, readiness polls, retries) prints what it waits for and the deadline before waiting; tests cover a wait that ends in success, not only an immediate timeout.

### 2026-12-02 — mos (verify run straight after a redeploy)

- **Trigger:** check reported false failures on the host
- **What happened:** after the RackPeek MCP change, kaywoz ran `apps-stack.sh --verify` right after the Arcane redeploy, as told. Two containers were still `starting` and were reported as FAIL.
- **Root cause:** the handed-over step followed a restart, but `--verify` read container health once (repeat of the 2026-11-30 checklist rule: every verify step that can follow a (re)start polls).
- **Fix applied:** `--verify` waits up to 3 minutes while a container is `running starting`.
- **Rule going forward:** checklist rule already covers it; when a step runs a verify after a restart, check that verify's code polls before handing the step over.

### 2026-12-03 — mos (verify passed env checks on missing containers)

- **Trigger:** wrong result on the host
- **What happened:** `infra-stack.sh --verify` ran before the Arcane project "infra" existed. Its "secret not set as env" and "no local users" checks read an empty env and reported `ok`; missing containers also printed their status on a broken second line (`docker inspect … || echo missing` appends after inspect's empty output).
- **Root cause:** negative checks ("X is not set") were written without first checking that the thing they inspect exists; the sandbox tests covered rendering only, not verify against absent containers.
- **Fix applied:** env checks run only when the container exists, else one FAIL; `st=$(…) || st=missing` in every stack script (kaywoz/home0ps#496).
- **Rule going forward:** every negative check in a verify step first asserts its subject exists (container, file, unit); test verify once against a host where the subject is missing.

### 2026-12-03 — tailscale (Services served before they existed)

- **Trigger:** wrong result on the host
- **What happened:** `infra-stack.sh --serve` ran before the PR defining `svc:pocket-id` and `svc:tinyauth` merged. After the merge, a second `--serve` printed "approval from an admin is required", the console showed both Services as not served, and `--verify` still printed `ok … served` (it reads the local serve config only). Turning each serve off and on again made the host advertise them, and auto-approval then worked.
- **Root cause:** the step order allowed `--serve` before deploy; re-running `tailscale serve` with an unchanged config didn't re-advertise (observed, not checked in Tailscale's source), and verify had no check of the control-plane state.
- **Fix applied:** host re-advertised with `serve … off` then `serve …` per Service; script fix tracked in kaywoz/home0ps#499.
- **Rule going forward:** a host step that serves a new Tailscale Service runs only after its Services deploy has succeeded on `main` (check the run first); a Service served earlier is turned off and on again.

### 2026-12-03 — mos (Tinyauth admitted nobody)

- **Trigger:** wrong result on the host
- **What happened:** the first Tinyauth sign-in via Pocket ID ended on "not authorized to login". The infra stack sets `TINYAUTH_AUTH_ACLS_POLICY: deny` and no OAuth whitelist; in Tinyauth v5.2.0 an empty whitelist is "abstain", which the deny policy turns into deny for every user.
- **Root cause:** the deny policy was chosen for per-app rules without reading every check it applies to (`auth_service.go` `IsEmailWhitelisted`); `--verify` checked env and the back-channel but not that anyone could sign in.
- **Fix applied:** a whitelist file (host only, PII) mounted as `…WHITELISTFILE`, written by `infra-stack.sh --whitelist`, checked by `--verify`.
- **Rule going forward:** before setting a default-deny policy, grep the app's source for every check routed through it and list what each needs to allow the first user; verify covers it.

### 2026-12-03 — git (branched from a stale `origin/main`)

- **Trigger:** wrong assumption
- **What happened:** the first Homelable Services branch was created from `origin/main` without fetching it. The local ref was several merges behind the checkout, so the pushed branch would have reverted the infra-stack split and the Pocket ID / Tinyauth Services. Caught before any PR; the commit was rebased and pushed under a new name, and the stale branch was deleted.
- **Root cause:** the cloud checkout was a detached HEAD newer than its `origin/main` ref; I trusted the ref without `git fetch`.
- **Fix applied:** rebased onto a fetched `origin/main`; every later branch was created after `git fetch origin main`.
- **Rule going forward:** create a PR branch only right after `git fetch origin main` in the same command, and check `git diff origin/main --stat` lists only the intended files before the first push.

### 2026-12-03 — chat (host step without the checkout path)

- **Trigger:** command failed on the host
- **What happened:** the `gatus-sync.sh --setup` step was labelled "home0ps checkout" but started with `git switch main` and no `cd`; run from the home folder it failed with `not a git repository`.
- **Root cause:** labelled the step with a location instead of finding the checkout in the command (repeat of 2026-11-23 "guessed checkout path": the path never came from the host).
- **Fix applied:** a one-liner that finds the checkout on the host first, then runs the step inside it.
- **Rule going forward:** a step that runs from a checkout finds it in the same command (`find … -name home0ps` with a `.git` test) or reuses a path that already worked in the session; a location label alone is not a path.

### 2026-12-03 — monitoring (gatus-sync --verify failed right after --setup)

- **Trigger:** wrong result on the host
- **What happened:** `gatus-sync.sh --setup` ran its first sync as a plain function call; `--verify` checks the systemd service's last run, so it reported `the timer hasn't run yet` although the sync had worked.
- **Root cause:** the local test faked `tailscale` but not systemd, so `--setup` → `--verify` was never run as a pair.
- **Fix applied:** `--setup` starts the service for the first run (PR 513).
- **Rule going forward:** a script whose `--verify` reads state written by another path (a systemd run, a timer) has its setup produce that state through the same path; test setup followed by verify in one run.

### 2026-12-03 — monitoring (monitoring host missing from its own ICMP checks)

- **Trigger:** wrong result on the host
- **What happened:** the hardware checks read only `Peer` from `tailscale status --json`; the monitoring host itself is under `Self`, so it got no ping check.
- **Root cause:** built the test fixture from memory of the JSON (a `Peer` map only) instead of from a real status output.
- **Fix applied:** `Self` joins the ICMP targets (PR 515).
- **Rule going forward:** fixtures for a tool's JSON are taken from that tool's real output or its source struct (`ipnstate.Status`), not written from memory.

### 2026-12-03 — monitoring (Gatus ICMP blocked in the hardened container)

- **Trigger:** wrong result on the host
- **What happened:** ICMP checks shipped (PR 513) after a local test that pinged from a non-root, no-capability Gatus container; on the monitoring host every ping failed at socket open (`duration=0s`).
- **Root cause:** the local Docker had no `userns-remap` and its own sysctl defaults; the difference was named as untested but the checks still shipped without a setting that makes them work either way.
- **Fix applied:** `net.ipv4.ping_group_range` set on the Gatus service (PR 516).
- **Rule going forward:** a container feature that depends on a kernel default (sysctls, ping sockets, ports below 1024) is set explicitly in compose when the host differs from the test setup (`userns-remap`, rootless), not left to the default.

### 2026-12-03 — workflows (badge heartbeat failed silently)

- **Trigger:** wrong result, found on the first run of `publish-badges.yml` with its Healthchecks.io secret
- **What happened:** both pings failed after curl's retries and the run stayed green; the log said only "no answer", so neither the cause nor a wrong secret form showed.
- **Root cause:** the secret held the tailnet Healthchecks URL: the chat said "healthchecks.io" without saying it meant the hosted service, not the tailnet instance. The 2026-11-30 rule (check a secret's form before first use) wasn't applied, and stderr was hidden with nothing safe logged in its place.
- **Fix applied:** the workflow requires an `https://hc-ping.com/` URL and logs curl's exit code and HTTP status as a warning, never the URL.
- **Rule going forward:** say "hosted healthchecks.io" or "tailnet Healthchecks", never just "Healthchecks"; a hidden error is replaced by a safe one (exit code, HTTP status, form check) as a `::warning::`.

### 2026-12-04 — chat (cron lines handed over as a UI step)

- **Trigger:** misunderstanding corrected by kaywoz ("always provide me with direct cli edits for cron, regardless of if it's managed by something else like MOS")
- **What happened:** the Kopia host steps gave the two cron lines as "add these in the MOS UI cron jobs section", a UI step, while every other step was a one-liner. Where MOS stores those jobs was never looked up, so no CLI edit could be written.
- **Root cause:** treated "MOS manages cron" as a reason for a click path, against §9 (a click path only where no CLI or API exists), without checking whether a CLI path exists.
- **Fix applied:** CLAUDE.md §9 rule below; for the homenas, the file MOS keeps its cron jobs in is found on the host first, then edited by a one-liner.
- **Rule going forward:** CLAUDE.md §9 chat: cron changes are a CLI one-liner that edits the persistent store (and the live crontab), on every host, whatever manages cron there.


### 2026-12-04 — chat (MOS cron store handed back as a discovery step)

- **Trigger:** second correction by kaywoz on the same point ("you know that we can edit the cron files correctly and directly in mos").
- **What happened:** after the first correction, the reply still gave a "find the file first" step instead of an edit. Repo history (`git log -S`), the MOS docs and the session memory were then searched: the only path on record is the live crontab `/var/spool/cron/crontabs/root` (`archive/config-files/mos/bootstrap-docker-userns.sh`); the MOS persistent store is not recorded anywhere in git.
- **Root cause:** the store's path was verified on the host once but never written into the repo, so each session has to rediscover it.
- **Fix applied:** the store is `/boot/config/system/cron.json` (read from `mos-nas/mos-rootfs` `mos-cron_update` and `mos-api` `cron.service.js`); its path is now in the MOS script headers and CLAUDE.md §9.
- **Rule going forward:** when a host path is verified, record it in the script header or the host's `security/` doc in the same change, so the next session reads it instead of asking.

### 2026-12-04 — chat (one block per step)

- **Trigger:** misunderstanding corrected by kaywoz ("stop with the incessant use of prose block -> code block -> prose again")
- **What happened:** multi-step host work was handed over as prose, a block, prose, another block, so a 3- or 8-step job meant as many pastes and as many chances to skip a check between them.
- **Root cause:** §9 said "each step: label, block, Expect", which made every step its own block; the earlier one-liner rule covered a step's form, not how steps are grouped.
- **Fix applied:** "One block per host, one line per block", with a self-checking skeleton tested in bash and zsh, in `kaywoz/.github` `claude/writing-style.md` (synced into CLAUDE.md §9; kaywoz/.github#3).
- **Rule going forward:** CLAUDE.md §9 (synced): all steps for one host in one single-line block (preflight, steps, verify, `ERR` trap, `DONE`); steps numbered in prose above it.

### 2026-12-05 — workflows (badge heartbeat assumed hourly runs)

- **Trigger:** something broke after merge — the hosted healthchecks.io check for `publish-badges.yml` kept reporting missed pings
- **What happened:** the workflow and its heartbeat were designed for an hourly `schedule`; GitHub started 4 scheduled runs in about 25 hours, with gaps up to 9.5 h, so the 1 h check alerted although every run succeeded.
- **Root cause:** treated a GitHub Actions `schedule` as a reliable clock; GitHub's docs say scheduled runs can be delayed or dropped under load.
- **Fix applied:** the check runs on cron `37 * * * *` with 12 h grace; README and `security/monitoring.md` no longer promise hourly runs.
- **Rule going forward:** a heartbeat on a GitHub Actions `schedule` gets a grace of hours, not one interval; anything that needs a firm cadence is started from outside GitHub.
