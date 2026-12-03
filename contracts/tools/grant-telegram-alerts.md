# grant-telegram-alerts: Telegram alerting on the Avalanche pilot hosts (one shared bot, every message starts with `[Avalanche]`)

Tool: `contracts/tools/grant-telegram-alerts.sh` (modes `plan` (default), `apply <host|all> [--restart]`, `check <host|all>`, `test <host|all>`, `chat-id`). Prepared 16 Nov 2026, updated 30 Nov 2026 (one bot, prefix, check mode) with no ssh and no network access: nothing was applied, tested or sent. You create the bot; the token is never shown to anyone but your shell and each host's env file. The exact click-and-paste sequence is in `docs/deployment-handoffs/avalanche-alerts-setup-steps.md`.

## One bot for all chains, the prefix is the label

There is ONE bot and ONE chat for every chain. The same token and chat id go into every host's env file. Which chain an alert comes from is carried by the text: every message that leaves a process by Telegram (and the `text` of a webhook message) starts with the configured prefix, `[Avalanche]` for these hosts. The prefix is applied by the sink (`alerts.prefix` in the host's config, optional environment override `<ROLE PREFIX>_ALERT_PREFIX`), after the text has been masked, so it is never masked and never part of an alert's de-duplication key. A host of another chain uses the same bot and its own prefix. An example message: `[Avalanche] [CRIT] new (liquidators)` followed by the alert text. The prefix needs the new image (`grant-alert-rollout.sh`): an older image ignores the key and sends unlabelled messages.

## Allowlist (hard)

The script can only reach these hosts, by name AND address; any other name or address is refused before any ssh (an unknown name exits 2; `ssh_to` refuses an address that is not exactly one of these). There is no environment override for an address.

| Name | Address | Source |
| --- | --- | --- |
| op1 (`pilot-op1`) | 188.166.161.148 | `avalanche-pilot-hosts.md` |
| op2 (`pilot-op2`) | 164.92.141.163 | `avalanche-pilot-hosts.md` |
| keeper = treasury keeper (`pilot-keeper`) | 68.183.219.154 | `avalanche-pilot-hosts.md` |
| rebalancer (`pilot-rebalancer`) | 139.59.209.151 | `avalanche-pilot-hosts.md` |
| orderkeeper (`pilot-orderkeeper`) | 104.248.42.205 | `avalanche-order-keeper.md` (the hosts doc lists four Droplets only) |
| dlmmkeeper (same Droplet as orderkeeper) | 104.248.42.205 | `avalanche-dlmm-vault-ceremony-today.md` (integration worktree): "the keeper runs on the pilot-orderkeeper Droplet" |

Never touched: the Droplet `linkoraclemonad`, the firewall `peridot-web`, any non-Avalanche host. Before `apply`, `check` and `test`, if the repo docs are next to the script, every allowlisted address is also cross-checked against those docs (a mismatch refuses).

## Create the bot (you do this; about 3 minutes)

1. In Telegram open the verified `@BotFather` (blue tick), send `/newbot`, give a display name and a username ending in `bot`. BotFather answers with the token (`123456789:AA...`). Treat it like a password. Use a NEW bot made for the Peridot pilots, not one used elsewhere.
2. Create a private group "Peridot alerts" (or use your own chat), add the bot, and send one message in it (in a direct chat: open the bot and press Start).
3. In YOUR shell, without putting values on a command line or in history (zsh):
   ```
   read -rs "TELEGRAM_BOT_TOKEN?bot token: "; export TELEGRAM_BOT_TOKEN; echo
   contracts/tools/grant-telegram-alerts.sh chat-id
   read -r "TELEGRAM_CHAT_ID?chat id: "; export TELEGRAM_CHAT_ID
   ```
4. Revoke later with `/revoke` in BotFather (then re-run `apply`). Trade-offs: one token is copied to six env files (one per role; two on the order-keeper Droplet); anyone with root on a host can send as the bot. With the default privacy mode the bot sees only commands, not group chatter.

## What `apply <host>` does (needs the typed word APPLY)

Per host, over ssh (key `~/.ssh/peridot-pilot_ed25519`, root):
1. Reads, without printing, whether the config, the env directory and the unit exist; skips a host that has no config (not staged).
2. Writes the two variables into the host's env file THROUGH A PIPE: the ssh command line contains no value; the values arrive on stdin; the file is rebuilt in a temp file in the same directory (old copies of those two keys removed, other lines untouched and never printed), owner copied, mode 600, atomic rename. It prints only line counts, mode and owner.
3. Sets `alerts.channel` to `"telegram"` and `alerts.prefix` to `"[Avalanche]"` in the host's `host.json` with a python3 JSON rewrite on the host (owner and mode kept; a `host.json.bak-pre-telegram` copy is kept once). Idempotent. Exits with an error and changes nothing if the `alerts.channel` key does not exist.
4. Restart only with `--restart`, and only if the unit is already `active`; a stopped unit is NEVER started by this tool (starting lets a process sign). Without `--restart` it prints the next step. **Recommended: do not restart here.** Run `grant-alert-rollout.sh` next: its single restart brings the new image up with Telegram and the prefix (one restart per host instead of two). `--restart` is for a host that already runs the new image.

Order matters and is built in: variables first, channel second. A process started with channel `telegram` and a missing variable refuses to start (exit 78) and systemd retries every 10 s.

| Host | Env file | Variables | Config (alerts.channel, alerts.prefix) | Unit | Code that reads them |
| --- | --- | --- | --- | --- | --- |
| op1, op2, keeper, rebalancer | `/etc/pilot/<role>.env` | `OPERATOR_ALERT_TELEGRAM_TOKEN`, `OPERATOR_ALERT_TELEGRAM_CHAT_ID` | `/mnt/pilot_<role>_data/config/host.json` | `pilot` | `operator/src/alerts.ts` `createSink`, `operator/src/config.ts` |
| orderkeeper | `/etc/pilot/orderkeeper.env` | `ORDER_KEEPER_ALERT_TELEGRAM_TOKEN`, `..._CHAT_ID` | `/mnt/pilot_orderkeeper_data/config/host.json` | `pilot-order-keeper` | `order-keeper/src/alerts.ts` |
| dlmmkeeper | `/etc/pilot/dlmmkeeper.env` | `DLMM_KEEPER_ALERT_TELEGRAM_TOKEN`, `..._CHAT_ID` | `/mnt/pilot_dlmmkeeper_data/config/host.json` | `pilot-dlmm-keeper` | `dlmm-keeper/src/alerts.ts` (integration worktree) |

No config key was invented beyond `alerts.prefix`: `alerts.channel` is the committed key (`log` | `telegram` | `webhook`) in all three packages; the env names are the ones `createSink` reads.

## Why the committed configs say `log`, and how a re-stage is caught

`stage-host.sh` and `orderkeeper-host.sh stage` overwrite `host.json` from the committed config, so a routine re-stage turns the channel back to `log` (the prefix is committed, so it survives). The committed value stays `log` on purpose: with `telegram` committed, a stage on a host whose env file lacks the variables makes the next start exit 78 and loop (a liquidator stopped by an alerting setting). A re-stage that only silences alerts is the safer failure, provided it is DETECTED:
* After ANY stage run: `grant-telegram-alerts.sh apply <host>` again (idempotent), then restart through `grant-alert-rollout.sh` or `apply <host> --restart`.
* `check <host|all>` (read-only) prints per host the channel, the prefix and how many of the two variables the env file holds; exit 1 and a `FAIL` line unless it is `telegram`, `[Avalanche]` and 2 of 2. The status script should call the same facts (the lead adds it to `grant-host-status.sh`, see the report).
* The external dead-man (`grant-deadman.sh`) does NOT see this case: the process is healthy. That is why `check` exists.

## Which hosts lack a Telegram sink

None. All three code bases contain a `TelegramSink` (HTTP POST to `api.telegram.org/bot<token>/sendMessage`). Caveats found by reading the code:
* The sinks were only unit-tested with a fake transport until your first real `test`.
* A process that dies sends nothing: the monitor lives inside the process. That gap is what `grant-deadman.sh` (external dead-man) closes.
* **Delivery failures were not non-fatal in two packages.** `operator/src/alerts.ts` and `order-keeper/src/alerts.ts` called `sink.send` without a try/catch (only `dlmm-keeper` catches and logs), and the Telegram `fetch` had no timeout, so a Telegram outage or HTTP 429 could throw out of the cycle. The fix (non-throwing `deliver()` with back-off, retry of un-announced findings, 10 s transport limit) is in the images that `grant-alert-rollout.sh` builds (operator: already part of `feat/bp-dlmm-keepers`; order keeper: branch `fix/alert-sink-nonfatal-orderkeeper`). Until a host has been rolled out it runs the old image: do the rollout right after `apply`. Do NOT use `stage-host.sh` / `orderkeeper-host.sh stage` to roll the image out: they overwrite `host.json` (see above); use the rollout tool, which uses bootstrap only. dlmm-keeper got the same 10 s limit in commit `44dce341`.

## `test <host>`: ONE alert per host through the host's own code

No `test-alert` command exists, so none is added. The existing compiled code is used directly: a throwaway container of the host's own image (`--env-file` the host's env file, the host's `host.json` read-only) runs a small script from stdin that reads `alerts.channel` (fails with a clear message unless it is `telegram`) and calls the image's `createSink(...).send(...)` (the same `TelegramSink` the process uses, with the prefix from the host's config when the image knows it). The exact remote command is printed by `plan`:
```
docker run --rm -i --user 1000:1000 --read-only --tmpfs /tmp --cap-drop ALL --security-opt no-new-privileges --env-file /etc/pilot/<role>.env -e CFG_PATH=/data/config/host.json -v /mnt/pilot_<role>_data:/data:ro --entrypoint node <image> -
```
It sends one message (severity `info`, kind `action`, text "TEST ALERT ... from pilot host '<name>'"), nothing to a chain, no retry. `PASS` means the sink returned HTTP ok and prints the prefix found in the config; confirm by seeing the message in your chat (with the new image it starts with `[Avalanche]`). The dlmmkeeper image may not exist yet (it is built by its own host script, not by the rollout tool): the test then reports FAIL. A running DLMM keeper needs its image rebuilt from a tree that contains commit `44dce341` (`feat/dlmm-vault-int`) and a restart to send the prefix; `apply dlmmkeeper` alone only edits its config and env file.

## Checked here, and not

Checked offline: `bash -n` (also under macOS `/bin/bash` 3.2); allowlist refusals; with a stub `ssh`, a sentinel token appeared only on the stub's stdin (never in argv, never in output) for all six hosts, and the prefix argument reached the host python quoted; the host python (`alerts.channel` and `alerts.prefix` rewrite, backup, idempotent second run) and the `check` python on temp files; `check` with the stub (OK and FAIL cases); the unit tests of the sink and the prefix in the three packages (153, 65 and 145 tests). NOT checked: any real ssh, the remote env-merge command on a real host (GNU `chown --reference`, `shred`), a real Telegram delivery, the typed-APPLY path end to end (only the logic after it, with the confirmation replaced in a test), the dlmm-keeper image.
