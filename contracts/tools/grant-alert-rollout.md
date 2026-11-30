# grant-alert-rollout: put the non-fatal alert sink and the `[Avalanche]` prefix on the Avalanche pilot hosts (one restart per host)

Tool: `contracts/tools/grant-alert-rollout.sh` (`plan` default, `apply <host|all>`, `rollback <host>`). Prepared 16 Nov 2026, source and design corrected 30 Nov 2026 with no ssh and no network: nothing was rolled out. The tool never changes the alert channel and never writes a credential.

## The code being rolled out (local commits)

| Package | Worktree | Branch | What it contains | Unit tests |
| --- | --- | --- | --- | --- |
| operator (op1, op2, keeper, rebalancer) | `/Users/joshua/Peridot/.wt-bp-keepers` | `feat/bp-dlmm-keepers` (tip before this change `dc88bef3`, pushed; the prefix commit `e58b4cdf` is local) | the operator the hosts run (share-oracle wrapper, poke, margin) **plus** the non-fatal sink `2b2e7fe3` (already an ancestor of this branch: nothing had to be ported) **plus** `alerts.prefix` | 153 of 153 pass |
| order-keeper | `/Users/joshua/Peridot/.wt-alert-orderkeeper` | `fix/alert-sink-nonfatal-orderkeeper` (on top of the deployed `3aa1c56b`; fix `6845e659`; prefix commit `58e3c8d6`) | the deployed order keeper plus the non-fatal sink plus `alerts.prefix` | 65 of 65 pass |

The old branch `fix/alert-sink-nonfatal-operator` (`2b2e7fe3`, cut from `avalanche-pharaoh-tracks-abcd`) predates the share-oracle wrapper and the poke and is NOT used any more: building it would have put op1, op2 and the keeper back on code that does not know the wrapper. The script refuses any branch other than the two above, and refuses a tree without `2b2e7fe3` / `3aa1c56b` / `6845e659` as ancestors, without `prefixProblem` and a non-throwing `deliver()` in `alerts.ts`, or with uncommitted changes in `src` or the host configs.

What the sink change does: `AlertManager` delivery never throws. A failing sink logs the masked failure plus the dropped alert to the process log and backs off (30 s, 60 s ... 15 min); a finding whose delivery failed is rolled back and announced by a later cycle; Telegram and webhook posts have a 10 s limit. What `alerts.prefix` does: an optional string (at most 40 characters, one line) that the SINK puts in front of every Telegram message and in front of the `text` of every webhook message, after masking. Environment override `OPERATOR_ALERT_PREFIX` / `ORDER_KEEPER_ALERT_PREFIX` (not used on the hosts). The committed host configs now carry `"prefix": "[Avalanche]"` with `"channel": "log"` (see the decision below). Which commit each host image was built from is not recorded on the hosts; the script writes the commit it deployed to `/opt/pilot/alert-rollout-<host>.txt`. The hosts already run the share-oracle code (op1's poke ran on 25 Nov), so the rebuild brings the alert changes plus whatever else is between their build and the branch tip (`dc88bef3`: poke defaults 6 h / 400,000 gas); the host configs are not touched by this tool, and a code default that changed (the poke interval and gas limits, `config.ts` validation ranges) is only caught AFTER the restart: if the hosts were not re-staged since `dc88bef3`, run `grant-host-status.sh` and compare the deployed `host.json` of op1, op2 and keeper with the committed `operator/config/hosts/*.json` (ignoring `alerts`) before the rollout, or the new process may refuse to start (exit 78) and the rollout stops at that host with the rollback printed.

dlmm-keeper is not part of this rollout (its image is built by its own host script `dlmm-keeper/deploy/dlmm-keeper-host.sh bootstrap`). Its alert manager already caught sink errors; commit `44dce341` on `feat/dlmm-vault-int` adds the same prefix and a 10 s transport limit. That branch's `dlmm-keeper/` tree is identical to `feat/dlmm-vault-keeper` (the worktree `.wt-dlmm-keeper` that the 16 Nov ceremony page builds from, which has uncommitted host-script edits and was not touched), so `git cherry-pick 44dce341` there applies cleanly. The branch `feat/dlmm-vault-keeper-harvest` (two commits, optional periodic harvest) is NOT in either; merging it with `44dce341` conflicts in `dlmm-keeper/src/config.ts` (small, both add keys). Whether the DLMM keeper process is running on the order-keeper Droplet was not visible from here: if it is, it needs its own rebuild and restart to get the prefix (`avalanche-alerts-setup-steps.md`, Part 4d).

## The one-restart design (order of work)

1. `grant-telegram-alerts.sh apply <host>`: writes the two Telegram variables into the host's env file FIRST, then sets `alerts.channel = telegram` and `alerts.prefix = [Avalanche]` in the host's `host.json`. No `--restart`. The running process keeps its old in-memory settings and keeps sending to the log.
2. `grant-alert-rollout.sh apply <host>` (this tool): rebuilds the image on the host (bootstrap only; `host.json` and the env file are not touched) and restarts the unit ONCE. The new process starts on the new image with Telegram and the prefix.
3. `grant-telegram-alerts.sh test <host>`: one real message through the host's new image.

Reversed order is safe but costs a second restart (the host restarts on `log` first). A built-in check protects the other direction: if a host's channel is already `telegram` but its env file lacks the two variables, this tool REFUSES the host, because the restarted process would exit 78 and systemd would restart it every 10 s. Between step 1 and step 2 the old image runs with channel `telegram` in the file but `log` in memory; if systemd restarted it in that window (a crash), the old image would come up with Telegram, which it supports, only without the non-fatal sink: keep the window short (run step 2 straight after step 1, host by host if you prefer).

## Why the committed configs keep `"channel": "log"` (the safer design)

`stage-host.sh` and `orderkeeper-host.sh stage` overwrite `host.json` from the committed config. Two designs were weighed:

* Commit `telegram`: a routine re-stage keeps Telegram on, but a stage on a host whose env file lacks the variables (a new host, a rebuilt env file, a stage before the first `apply`) makes the next start of the process exit 78 and loop every 10 s. For the liquidators that is a liveness failure caused by an alerting setting.
* Commit `log` (chosen): a re-stage can only turn alerts OFF, never stop a process. Telegram is switched on by exactly one tool (`grant-telegram-alerts.sh apply`), which writes the variables before the channel; a re-stage is detected by `grant-telegram-alerts.sh check <host|all>` (read-only) and by a status check (see `grant-telegram-alerts.md`), and repaired by running `apply` again (idempotent). The dead-man does not see this case (the process is healthy), which is why the check exists.

The prefix is committed in all configs: with channel `log` it does nothing, so it is safe to ship before Telegram is on, and a re-stage keeps it.

## Allowlist (hard)

Same as `grant-telegram-alerts.sh`: op1 188.166.161.148, op2 164.92.141.163, keeper 68.183.219.154, rebalancer 139.59.209.151, orderkeeper 104.248.42.205 (cross-checked against `avalanche-pilot-hosts.md` and `avalanche-order-keeper.md` when the docs are present). Every ssh goes through a guard that refuses any other address; no address override exists. Never touched: `linkoraclemonad`, `peridot-web`, any non-Avalanche host.

## Order (least critical first) and why

1. rebalancer: no liquidation or protection role; acts at most hourly.
2. orderkeeper: TP/SL orders wait a minute (the unit stops with `docker stop -t 60`).
3. keeper (treasury): acts only on `DEFAULT_EXHAUSTED` after two evaluations 60 s apart; rare; also runs the poke loop where enabled.
4. op2: a liquidator; only if op1 is active.
5. op1: last; only after op2 has verified.

## What `apply <host>` does, per host, one at a time

1. Source check (once), then a read-only preflight over ssh: unit installed and ACTIVE (this tool never starts a stopped process), `host.json` `alerts.channel` and `alerts.prefix`, the NUMBER of Telegram variables in the env file (never the values), the current image id, the state files for any non-null `pending` or `halted` marker (a pending marker refuses the host: the executor halts by design when a restart finds a step interrupted between two transactions). For op1/op2 the other liquidator must be active.
2. You type `RESTART` for that host.
3. `docker tag <image> <image>-prev-<stamp>`: the running image is kept.
4. The existing host script, bootstrap only: `operator/deploy/bootstrap-droplet.sh <role> <ip>` or `order-keeper/deploy/orderkeeper-host.sh bootstrap <ip>`, taken from the worktree above. It ships the sources, rebuilds `pilot-operator:local` / `pilot-order-keeper:local` on the host, and with an existing keystore generates nothing. Building on a 1 GB host while the process runs uses swap (2 GiB exists); watch it. The image id must change or the run stops.
5. `systemctl restart <unit>`.
6. Verification (up to `VERIFY_WAIT`, default 180 s): unit active; container running on the NEW image id; a state file written after the restart (a cycle ran); `alerts.channel` unchanged; no pending/halted marker. FAIL stops the whole run: later hosts are not touched and the rollback command is printed.
7. Writes the commit, previous tag and image ids to `/opt/pilot/alert-rollout-<host>.txt`.

## Rollback

`grant-alert-rollout.sh rollback <host>` (typed `ROLLBACK`): finds the newest `<image>-prev-*` tag on the host, re-tags it as `<image>`, restarts the unit, and runs the same verification. The previous image is never deleted. The previous image has no prefix and, on the operator and order keeper, no non-fatal sink: with channel `telegram` it still sends, only unlabelled.

## Checked here, and not

Checked: `bash -n` (also under macOS `/bin/bash` 3.2), `plan`, the remote probe script itself run locally against temp `host.json`, state and env files (channel, prefix, `telvars` = 2, 1 and 0 for two, one and no variable, a missing env file = 0, a pending marker found), and against a stub ssh (canned probe output) and stub bootstrap scripts with the real worktrees: a full success run in the safe order for all five hosts (five restarts, one per host), the channel `log` note, an env file with one of two variables on a telegram host (refused before any change), a pending marker, an inactive partner liquidator, a restart that writes no state (stops, later hosts untouched), a foreign host name. The typed prompts were replaced in the harness only. NOT checked: any real ssh, a real build on a host (memory, time), real `docker tag` / `systemctl` behaviour (the stub does not retag images, so the rollback's image swap itself is unproven), the exact timing of "a cycle ran" on each role, the typed-RESTART / ROLLBACK paths with a real terminal, a real start of the new image with the committed configs.
