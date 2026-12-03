# Avalanche pilot: Telegram alerts and external dead-man, your steps

Prepared 30 Nov 2026. Nothing below has been run: no ssh, no call to Telegram or Healthchecks. You create the bot and the checks, you type the secrets into your own shell, you run the tools. Every message from these hosts will start with `[Avalanche]`. Tools and their reasoning: `contracts/tools/grant-telegram-alerts.md`, `contracts/tools/grant-alert-rollout.md`, `contracts/tools/grant-deadman.md`.

What you end up with: one Telegram bot and one chat for all chains; each Avalanche host sends its alerts there with the `[Avalanche]` label; each of the six roles has a Healthchecks.io check that goes down, and tells you by email and Telegram, when its process stops or hangs. The Telegram alerts cannot warn you about a dead process (the monitor lives inside it); the dead-man can.

## Part 1. Create the Telegram bot (about 3 minutes)

1. In Telegram, search for `@BotFather`. Use the account with the blue verified tick.
2. Send `/newbot`.
3. It asks for a name. Type for example `Peridot Alerts`.
4. It asks for a username. It must end in `bot` and be unused, for example `peridot_alerts_bot`. If it says the name is taken, try another.
5. BotFather replies with a line `Use this token to access the HTTP API:` followed by a token that looks like `123456789:AAH...`. Keep that message open. Anyone with the token can send as the bot. Do not paste it into any chat, document or terminal command line (you will paste it into a silent prompt in Part 4).
6. Make the chat that will receive alerts. Either open your new bot and press Start (direct chat), or create a private group "Peridot alerts" and add the bot to it as a member. In a direct chat, send the bot one message such as `hello`. In a group, also send one message that mentions the bot, for example `/start@peridot_alerts_bot` with your own bot name. The bot only sees commands and mentions, which is enough here.

How you get the chat id: Part 4 runs a helper that asks Telegram which chats have written to your bot and prints their ids. A direct chat id is a positive number. A group id is a negative number starting with `-` (a supergroup looks like `-100...`). If the helper prints `none yet`, you did step 6 wrongly or too long ago; send another message and run it again.

## Part 2. Create the Healthchecks.io checks (about 10 minutes)

1. Go to healthchecks.io and sign up (or log in). Open or create a project and name it `Avalanche pilot`. The free plan allows enough checks for six (I could not check the current plan limits from here; the pricing page says).
2. Add the notification channels first, once per project: open `Integrations`.
   * Email: your address is usually there already. If not, `Add Integration`, `Email`.
   * Telegram: `Add Integration`, `Telegram`, follow the link it shows, press Start in the Telegram chat that opens, and if you want the alerts in your group, add the bot it names to the group and run the `/start` it asks for there. As far as I know (from memory, not checked: confirm on that screen) hosted Healthchecks sends from its OWN bot, not yours, so those messages come from a different bot, with the check name in them, which is why the names below carry `[Avalanche]`. There is no field for your own bot token on the hosted service as far as I know; handing the token to a third party through a webhook is possible but not recommended.
3. Create six checks with `Add Check`. For every one, set exactly:
   | Name | Schedule | Period | Grace time |
   | --- | --- | --- | --- |
   | `[Avalanche] op1` | Simple | 1 minute | 5 minutes |
   | `[Avalanche] op2` | Simple | 1 minute | 5 minutes |
   | `[Avalanche] keeper` | Simple | 1 minute | 5 minutes |
   | `[Avalanche] rebalancer` | Simple | 1 minute | 10 minutes |
   | `[Avalanche] orderkeeper` | Simple | 1 minute | 5 minutes |
   | `[Avalanche] dlmmkeeper` | Simple | 1 minute | 5 minutes |
   Optionally add the tag `avalanche` to all six. Save each.
4. For each check, open its `Integrations` tab and tick Email and Telegram.
5. Where the ping URL is: open a check. Near the top you see `Ping URL`, a link of the form `https://hc-ping.com/xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx`, with a copy button. Each check has its own. Do not click or open it in the browser (that would send a ping). Copy it only when Part 5 asks for it. Treat it like a secret: anyone who has it can make the check look healthy.
6. The dlmmkeeper check can be created now: a check that has never been pinged stays in the `new` state and does not alert (from memory of how Healthchecks behaves; the status colour in the UI tells you). The DLMM keeper unit is running on the order-keeper Droplet (checked 30 Nov 2026), so create its check too. Part 4d covers its image.

## Part 3. Review, offline (nothing is contacted)

Run from the repository root. These only print.

```
cd ~/Peridot/peridot-contracts-2-5
git -C ~/Peridot/.wt-bp-keepers log --oneline -1
git -C ~/Peridot/.wt-alert-orderkeeper log --oneline -1
contracts/tools/grant-alert-rollout.sh plan | head -40
contracts/tools/grant-deadman.sh plan | head -40
```

The two `git log` lines must show the commits `Operator: optional alerts.prefix ...` and `Order keeper: optional alerts.prefix ...`. If a worktree shows something else, stop and ask: the rollout tool refuses a wrong branch anyway.

## Part 4. Telegram: credentials, host settings, one restart per host

Paste the token and the chat id into silent prompts (nothing is echoed, nothing goes into the shell history or onto a command line):

```
read -rs "TELEGRAM_BOT_TOKEN?Bot token: "; export TELEGRAM_BOT_TOKEN; echo
contracts/tools/grant-telegram-alerts.sh chat-id
read -r "TELEGRAM_CHAT_ID?Chat id (negative for a group): "; export TELEGRAM_CHAT_ID
```

The helper prints lines like `chat id -1001234567890  type supergroup  name Peridot alerts`. Failure looks like `telegram said not ok: Unauthorized` (wrong token: paste it again) or `none yet` (send a message to the bot, see Part 1 step 6).

Step 4a. Put the variables and the channel setting on every host, WITHOUT restarting anything:

```
contracts/tools/grant-telegram-alerts.sh apply all
```

Type `APPLY` when asked. For each host it prints three lines: `cfg-ok envdir-ok unit-installed`, `env: 1 token line, 1 chat id line, mode 600, owner root`, and `config: alerts.channel: log -> telegram ; alerts.prefix: None -> [Avalanche]`, then `not restarted`. Expected for `dlmmkeeper` if it is not running: either it is switched like the others (harmless) or it prints `FAIL dlmmkeeper: no config on the host (not staged yet?): skipped` and the command ends with a non-zero exit code. Both are fine. If the DLMM keeper IS running, see Part 4d: switching its config does not take effect until its own image is rebuilt and restarted. Any other `FAIL`, or `cfg-MISSING` / `unit-NOT-INSTALLED` on one of the five running hosts, is not fine: stop and report the line.

Step 4b. Roll out the new image, ONE restart per host (it contains the fix that stops a Telegram outage from stalling a cycle, and the prefix). It goes rebalancer, orderkeeper, keeper, op2, op1, one at a time, and asks for the word `RESTART` for each host. Each host takes about 2 to 5 minutes. Be at the keyboard for the whole run.

```
contracts/tools/grant-alert-rollout.sh apply all
```

Per host you see a `preflight:` line (channel `telegram`, prefix `[Avalanche]`, `telegram-variables=2/2`), the build output, `restarted`, and then `PASS <host>: active, container on the new image, state written N s after the restart (a cycle ran)` and `OK <host> done`. Failure looks like `FAIL <host>: ...` followed by `STOPPING. <host> did not verify. Rollback: ... rollback <host>`. The later hosts are then untouched. Copy the whole output and report it before doing anything else; the rollback command it prints is `contracts/tools/grant-alert-rollout.sh rollback <host>`. Two refusals are normal safety stops: `pending/halted marker` (a restart would hide a halt: do not clear it blindly) and `the other liquidator is not active`.

Step 4c. Send one real test message per host through the host's own new image, then check the settings stuck:

```
for h in rebalancer orderkeeper keeper op2 op1; do contracts/tools/grant-telegram-alerts.sh test $h; done
for h in rebalancer orderkeeper keeper op2 op1; do contracts/tools/grant-telegram-alerts.sh check $h; done
```

`test` prints `PASS <host> (<ip>): SENT, config prefix "[Avalanche]"` and five messages arrive in your chat, each starting `[Avalanche] [INFO] action (...)` and `TEST ALERT (one message) from pilot host '<host>'`. Failures: `FAIL ... telegram delivery failed with HTTP 401` (token wrong), `HTTP 400` or `chat not found` (chat id wrong, or the bot is not in the group), `alerts.channel in the host config is 'log'` (step 4a did not apply there). `check` prints `OK <host> (<ip>): channel telegram, prefix [Avalanche], 2 of 2 variables` per host.

After ANY later `stage-host.sh` / `orderkeeper-host.sh stage` on a host, its channel goes back to `log`: run `grant-telegram-alerts.sh apply <host>`, restart the unit, and `check <host>` again.

Step 4d. The DLMM keeper (`pilot-dlmm-keeper` on 104.248.42.205) is running (checked 30 Nov 2026: unit active). The rollout tool does not cover it (its image is built by its own host script), so without this step its alerts would arrive WITHOUT the `[Avalanche]` label, and the old image has no 10 s transport limit. The prefix commit is `a856fcfc` on `feat/dlmm-vault-keeper` in `~/Peridot/.wt-dlmm-keeper` (the tree the 16 Nov ceremony page builds from; a copy of it, `44dce341`, is on `feat/dlmm-vault-int`). Rebuild its image on the host:

```
cd ~/Peridot/.wt-dlmm-keeper/dlmm-keeper
git log --oneline -1
deploy/dlmm-keeper-host.sh bootstrap 104.248.42.205
cd ~/Peridot/peridot-contracts-2-5
```

`git log` must show the `alerts.prefix` commit. `bootstrap` rebuilds the image on the host and keeps the keystore ("keystore exists, nothing generated"). Do NOT run `stage` for this: it rewrites `host.json`. That worktree also has an uncommitted edit of `deploy/dlmm-keeper-host.sh` and an untracked `dlmm-keeper-openband.sh`; the build uses the working tree, so look at `git status --short` first and tell me if you did not expect them. Then restart the unit yourself, only when you have looked at it first (a pending marker or a HALT file at start halts it by design): `ssh -i ~/.ssh/peridot-pilot_ed25519 root@104.248.42.205 systemctl restart pilot-dlmm-keeper`. Then `contracts/tools/grant-telegram-alerts.sh test dlmmkeeper` and `contracts/tools/grant-telegram-alerts.sh check dlmmkeeper`.

## Part 5. The external dead-man

Paste the ping URLs, one prompt each (silent, nothing printed). Open the check in Healthchecks, copy its Ping URL, paste at the prompt, press Enter. Skip the last line if you did not create the dlmmkeeper check (the tool then skips that role).

```
read -rs "DEADMAN_URL_OP1?op1 ping URL: "; export DEADMAN_URL_OP1; echo
read -rs "DEADMAN_URL_OP2?op2 ping URL: "; export DEADMAN_URL_OP2; echo
read -rs "DEADMAN_URL_KEEPER?keeper ping URL: "; export DEADMAN_URL_KEEPER; echo
read -rs "DEADMAN_URL_REBALANCER?rebalancer ping URL: "; export DEADMAN_URL_REBALANCER; echo
read -rs "DEADMAN_URL_ORDERKEEPER?orderkeeper ping URL: "; export DEADMAN_URL_ORDERKEEPER; echo
read -rs "DEADMAN_URL_DLMMKEEPER?dlmmkeeper ping URL (optional now): "; export DEADMAN_URL_DLMMKEEPER; echo
```

Install the timer on every Droplet:

```
contracts/tools/grant-deadman.sh apply all
```

It first reads each host (which units exist, curl present), checks the URLs without printing them, then asks for the word `DEADMAN`. Per Droplet it prints `env: 1 URL line(s), mode 600, owner root`, `checker installed`, `service installed`, and `timer: enabled / active`. On the order-keeper Droplet it prints `role dlmmkeeper has no unit on the host: skipped` (or `has a unit but DEADMAN_URL_DLMMKEEPER is not set: skipped`) until the DLMM keeper is installed and you set its URL; then re-run `apply orderkeeper`. Failures that stop the run BEFORE anything is written: `DEADMAN_URL_<ROLE> is not set in YOUR shell` (type that prompt again) and `does not look like https://hc-ping.com/<uuid>` (you pasted something else; the value is never shown). A `FAIL ... env write`, `checker install` or `timer install` line means that Droplet is incomplete: report it.

Send ONE ping per role now:

```
contracts/tools/grant-deadman.sh test all
```

Per Droplet: `PASS <name> (<ip>):` and under it `op1: unit active, state 12 s old (bound 180 s): pinged`. Within seconds the check turns green in Healthchecks. A line such as `op1: state file is 400 s old (bound 180 s): no cycle completed recently; not pinging` or `unit pilot is not active; not pinging` means the process really is not running a cycle: look at that host before blaming the tool. `ping failed` with a curl message means the Droplet cannot reach hc-ping.com, or the URL is wrong.

Then clear every secret from your shell, and check the timers once:

```
unset TELEGRAM_BOT_TOKEN TELEGRAM_CHAT_ID DEADMAN_URL_OP1 DEADMAN_URL_OP2 DEADMAN_URL_KEEPER DEADMAN_URL_REBALANCER DEADMAN_URL_ORDERKEEPER DEADMAN_URL_DLMMKEEPER
contracts/tools/grant-deadman.sh status all
```

`status` shows `timer: enabled / active`, the env file mode and URL count, and the last log lines (normally empty: only reasons for NOT pinging are logged).

## What you will see when something is wrong

* A process stops, hangs, or its cycle stops advancing: the check goes down after the bound plus the grace time (about 8 minutes for op1 and op2, 10 for keeper, 15 for the rebalancer, 7 for orderkeeper) and Healthchecks sends email and Telegram.
* A halted DLMM keeper stops writing state on purpose, so its check goes down too: it needs a person.
* A host that is down or off the network: same alert.
* Telegram itself failing no longer stalls a cycle (the new image logs the dropped alert and backs off); you would only notice that alerts stop. The external dead-man still reports dead processes by email.

## Decisions for you

1. You asked for the same bot everywhere. As far as I know (from memory, confirm in the Healthchecks UI) the hosted Healthchecks Telegram integration uses Healthchecks' own bot, not yours (see Part 2 step 2). If you want every alert from one single bot, the dead-man alert would have to be delivered another way (for example a Healthchecks webhook to your own bot, which hands your bot token to Healthchecks: not recommended). Email works either way.
2. The rebalancer grace is 10 minutes (it polls every 120 s and only acts hourly); everything else is 5 minutes. Say if you want it tighter.
3. A re-stage of a host turns Telegram off until `apply` is run again (by design, see `grant-alert-rollout.md`). `grant-host-status.sh` now flags it per role (WARN: channel, prefix and the two Telegram variables are read from each host); `grant-telegram-alerts.sh check <host>` also works.
