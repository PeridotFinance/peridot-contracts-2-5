# grant-deadman: external dead-man for the Avalanche pilot hosts (Healthchecks.io)

Tool: `contracts/tools/grant-deadman.sh` (modes `plan` (default), `apply <host|all>`, `test <host|all>`, `status <host|all>`, `remove <host|all>`). Prepared 30 Nov 2026 with no ssh and no network access: nothing was installed, tested or sent. The click-and-paste sequence is in `docs/deployment-handoffs/avalanche-alerts-setup-steps.md`.

## Why this exists, and why a bare cron ping is not enough

The alert monitors live inside the processes: a process that dies, hangs or loops sends nothing, and a Droplet that is down sends nothing. An external check must notice SILENCE. A cron job that pings every minute only proves the Droplet is up. So each Droplet runs a checker that pings a role's Healthchecks check ONLY IF both hold:

1. the role's systemd unit is `active`, and
2. the role's STATE FILE was written within a role-specific bound, i.e. a cycle completed recently. A hung or looping process stops writing it.

If either fails, nothing is sent and Healthchecks alerts you once the grace time has passed.

## Roles, state files and bounds (from the code and the committed configs)

| Check (role) | Droplet | Unit | State file that must be fresh | Written | Bound | Healthchecks grace | Detection time |
| --- | --- | --- | --- | --- | --- | --- | --- |
| op1 | 188.166.161.148 | `pilot` | `/mnt/pilot_op1_data/state/state.json` | every cycle (poll 30 s) | 180 s | 5 min | about 8 min |
| op2 | 164.92.141.163 | `pilot` | `/mnt/pilot_op2_data/state/state.json` | every cycle (poll 30 s) | 180 s | 5 min | about 8 min |
| keeper | 68.183.219.154 | `pilot` | `/mnt/pilot_keeper_data/state/state.json` | every cycle (poll 60 s) | 300 s | 5 min | about 10 min |
| rebalancer | 139.59.209.151 | `pilot` | `/mnt/pilot_rebalancer_data/state/state-rebalancer.json` | every poll (120 s), although it ACTS at most hourly | 600 s | 10 min | about 15 min |
| orderkeeper | 104.248.42.205 | `pilot-order-keeper` | `/mnt/pilot_orderkeeper_data/state/order-keeper.json` | every cycle (poll 15 s), also while halted | 120 s | 5 min | about 7 min |
| dlmmkeeper | 104.248.42.205 | `pilot-dlmm-keeper` | `/mnt/pilot_dlmmkeeper_data/state/dlmm-keeper.json` | every cycle (poll 3 s) EXCEPT while halted | 300 s | 5 min | about 10 min |

The dlmm-keeper status on the host (running or only installed) was not visible from here; the 16 Nov ceremony page says its wallet was generated on the Droplet and the unit was installed but not enabled. Facts behind the table (read in `operator/src/main.ts`, `order-keeper/src/main.ts`, `dlmm-keeper/src/main.ts`): the operator `run` loop saves `state.json` after every step of every cycle; the `rebalance` loop saves `state-rebalancer.json` after every poll (the hourly limit is about transactions, not about the file), so 600 s is five polls; the order keeper saves every cycle even when halted; the DLMM keeper writes nothing while a HALT file exists ("while the HALT file exists nothing is written"), so a HALTED DLMM keeper makes its check go down on purpose: it needs a person, and the dead-man says so in addition to its own `keeper:halted` alert. A cycle that throws before the save (an RPC outage) also stops the file from advancing, so a long RPC outage is reported too; a short one is absorbed by bound plus grace. Detection time = bound + grace (+ up to 1 minute for the timer). The bounds are proposals: if a role false-alarms in practice, raise the bound in `rf()` and re-run `apply`.

The two roles on the order-keeper Droplet share one timer and one env file but are separate checks and separate units. A role whose unit is not installed on the Droplet is skipped by `apply` and needs no URL. The dlmmkeeper role is also skipped when its unit exists but `DEADMAN_URL_DLMMKEEPER` is not set in your shell (every other role with a unit and no URL stops the run); re-run `apply orderkeeper` after you create its check and set the variable. A check that was never pinged stays in the `new` state (no alert) in Healthchecks, as far as I remember.

## Healthchecks.io settings to use

Six checks, one per role, in one project, named `[Avalanche] op1`, `[Avalanche] op2`, `[Avalanche] keeper`, `[Avalanche] rebalancer`, `[Avalanche] orderkeeper`, `[Avalanche] dlmmkeeper`. Schedule type "Simple": Period 1 minute, Grace time 5 minutes (rebalancer: 10 minutes). Notifications: email, plus the Telegram integration of Healthchecks. That integration uses Healthchecks' own Telegram bot (as far as I remember hosted Healthchecks does not take your bot's token, and giving a third party your token is not recommended; confirm on the integration screen), so those alerts come from that bot, in the same group if you add it there; the check name carries the `[Avalanche]` label. A freshly created check stays in the "new" state and does not alert until its first ping arrives, so creating the dlmmkeeper check early is harmless (from memory of Healthchecks behaviour; confirm in the UI). Pause a check in the UI before maintenance that stops its unit for longer than the grace time.

## What `apply <host|all>` does (typed word DEADMAN)

First, per Droplet, a read-only preflight (which role units exist, curl and systemd present, state directory present), then the URL variables for the roles found are validated (`https://hc-ping.com/<uuid>` or `https://hc-ping.com/<ping-key>/<slug>`; a bad or missing one stops the run before ANYTHING is written on any host). After you type `DEADMAN`, per Droplet:
1. `/etc/pilot/deadman.env` (root, mode 600): the `DEADMAN_URL_<ROLE>=...` lines, written THROUGH A PIPE from your shell variables. The ssh command line contains no URL, nothing is printed except the number of lines, mode and owner; other lines in the file are kept.
2. `/usr/local/sbin/pilot-deadman` (root, 755): the checker, generated with that Droplet's role table. It contains no secret and is syntax-checked on the host before it replaces the old one.
3. `pilot-deadman.service` (oneshot, `NoNewPrivileges`, `PrivateTmp`, `ProtectHome`, `ProtectSystem=full`) and `pilot-deadman.timer` (`OnCalendar=minutely`), then `systemctl enable --now pilot-deadman.timer`. It never starts, stops or restarts a pilot unit; the timer only reads.

The checker calls only `curl -fsS -m 10 --retry 2 -o /dev/null -K -` with the URL on curl's STDIN (so it is not in the process list), and only for a URL that matches `^https://hc-ping\.com/...`. No body, no query string, no host data. Healthchecks necessarily sees the Droplet's source IP and a user agent. Its log lines (journal, unit `pilot-deadman`) never contain a URL: in normal runs only the reasons for NOT pinging are logged.

`test <host|all>` runs `pilot-deadman --once` on the Droplet (verbose): ONE ping per role whose conditions hold, and for a role whose conditions fail the reason and no ping. `status` shows timer state, the env file's mode and URL count, and the last log lines. `remove` (typed `REMOVE`) disables the timer, deletes the four files and shreds the env file; pause the checks first.

## Allowlist (hard)

Same as the other tools: op1 188.166.161.148, op2 164.92.141.163, keeper 68.183.219.154, rebalancer 139.59.209.151, orderkeeper and dlmmkeeper 104.248.42.205 (cross-checked against `avalanche-pilot-hosts.md` and `avalanche-order-keeper.md`). Every ssh goes through a guard that refuses any other address; no override exists. Never touched: `linkoraclemonad`, `peridot-web`, any non-Avalanche host.

## Residual risks, stated plainly

* A compromised Droplet can still ping while its process is dead (it can fake the state file). This catches failure, not an attacker on the host.
* If Healthchecks.io itself is down, no alert is sent; the in-process Telegram alerts are independent of it.
* The ping URL is a capability: anyone who knows it can make the check look healthy. It lives only in the root-only env file and your shell; treat it like the bot token (rotate by regenerating the check's URL in the UI and re-running `apply`).
* The timer fires from systemd on the Droplet; if systemd or the network on the Droplet is broken, the silence is reported, which is the point.

## Checked here, and not

Checked offline: `bash -n` (also under macOS `/bin/bash` 3.2); `plan`; the generated checker, run with stub `systemctl`, `stat` and `curl`: unit inactive, state file missing, healthy (verbose and quiet), state older than the bound, curl failing, a non-`hc-ping.com` URL and a URL with a query string (each refused), the curl argument list is exactly `-fsS -m 10 --retry 2 -o /dev/null -K -` and the URL arrives on stdin only; the `env_merge_cmd` on temp paths (other lines kept, the old URL line replaced, mode 600; only the GNU `stat` echo and `chown` were not exercised on macOS); `apply` against a stub ssh: sentinel URLs appear only on stdin of the ssh calls (never in argv), a missing variable and a malformed URL stop before any write, a missing dlmm unit and a dlmm unit without a URL are skipped, only allowlisted addresses are contacted, an unknown host name is refused. NOT checked: any real ssh, real systemd behaviour of the unit and timer (the hardening options were not tried on a real Ubuntu 24.04 host), `curl -K -` against the real Healthchecks, GNU `stat -c` and `shred` on the host, the typed prompts in a real terminal, Healthchecks' own UI wording and plan limits (not reachable from here).
