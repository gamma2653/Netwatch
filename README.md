# Netwatch

Netwatch locks down and manages a child's account on a Windows computer, at a **level** a parent
chooses, and lets the parent change it from their phone or laptop over **Tailscale**. It is in the
style of HERA: one PowerShell 7 entry script, its parts in `lib/`, state in plain JSON files, Pester
tests, and scheduled tasks that run it.

What it does and does not stop, and why, is in [POLICY.md](POLICY.md). Read that before relying on it.

## How it works

```
 parent's phone ──tailnet──▶ control page (netwatch.ps1 serve, as SYSTEM)
                              │  sets state/level.json, state/usage.json
                              ▼
 every minute ─────────────▶ tick (netwatch.ps1 tick, as SYSTEM)
                              ├─ holds the level's policies in the registry (machine + child's hive)
                              ├─ blocks sites in the hosts file, sets family DNS
                              ├─ stops blocked programs in the child's session
                              ├─ counts screen time, warns at 5 and 1 minutes
                              └─ signs the child out when time or hours run out
```

- **Levels** (`levels/*.json`): `lockdown`, `young` (about 6 to 9), `tween` (10 to 12), `teen`
  (13 to 17), `homework` and `open`. Each one sets the allowed hours per day, a daily allowance,
  a set of policies, blocked programs and sites, and DNS. Edit them or add your own;
  `./netwatch.ps1 validate` checks them.
- **Baseline**: policies every level gets, including `open`, so that the browser and Tailscale
  settings Netwatch relies on stay in place (`baseline` in the config).
- **Fails closed**: a missing or broken level means `lockdown`, never no limits. A state file
  that cannot be read means "no parent choice", so the default level applies.
- **Removes only what it set**: `state/applied.json` lists every value Netwatch wrote. Lowering
  a level or uninstalling takes away exactly those values.

## Who can use the control page

Only devices on your tailnet that you name, and never the child's own computer. It is served on
the computer's Tailscale address alone. Each connection is checked with `tailscale whois`. It must be
a device of *this* tailnet, and either named in `parents.devices` or owned by a login in
`parents.logins`. There is no password: Tailscale vouches for the device. Buttons post a form
that carries a token, which is new each time the server starts, under a CSP that allows no
scripts. Everything a parent changes is recorded in `state/audit.jsonl` and shown on the page.

Recommended tailnet setup:
- Join the child's computer with a **tagged auth key** (for example `tag:netwatch`), so it does not
  belong to anyone's login, and turn off key expiry for it.
- In the tailnet ACL, let parents reach `tag:netwatch:2590`, and let `tag:netwatch` reach nothing.

## Setting it up

On the child's computer, from an **elevated** PowerShell 7:

1. Make sure the child's account is a **standard user**. Netwatch refuses an administrator.
2. Install Tailscale, join with the tagged key, and note its address (`tailscale ip -4`).
3. Put this folder somewhere fixed (for example `C:\Netwatch`) and copy `config.example.json` to
   `config.local.json`. Fill in `child.account`, `server.address` and `parents`.
4. `./scripts/install.ps1 -DryRun`, then `./scripts/install.ps1`.

`./scripts/install.ps1 -Uninstall` takes it all away again.

## Commands

```powershell
./netwatch.ps1 status                 # the level, today's screen time, the child's session
./netwatch.ps1 levels                 # every level and what it allows today
./netwatch.ps1 plan [<level>]         # what a level sets on this computer; changes nothing
./netwatch.ps1 tick [-DryRun]         # what the scheduler runs each minute
./netwatch.ps1 level teen 2h          # until: 90m, 2h, 21:00, tomorrow; none = until changed
./netwatch.ps1 level default          # back to the default level
./netwatch.ps1 extend 30              # 30 more minutes today, outside the hours too
./netwatch.ps1 signout                # sign the child out now
./netwatch.ps1 serve                  # the control page (the scheduler runs it at startup)
./netwatch.ps1 validate               # check the config and levels
```

Commands that change the computer need an elevated shell. Once installed, the folder is readable
by Administrators and SYSTEM only.

## Layout

| Path | What |
|---|---|
| `netwatch.ps1` | the entry script: one subcommand per job |
| `lib/Levels.ps1` | levels, hours, a parent's choice and when it runs out |
| `lib/Policy.ps1` | the policy catalog, and a level as a plan |
| `lib/Enforce.ps1` | carrying a plan out: registry, hosts, DNS, sessions, programs |
| `lib/Tick.ps1` | screen time, warnings, signing out, extensions, the state lock |
| `lib/Tailnet.ps1` | who may use the control page |
| `lib/WebApp.ps1` | the control page server |
| `levels/` | the level files |
| `scripts/install.ps1` | tasks, folder permissions, firewall rule |
| `scripts/test.ps1` | the tests |
| `state/`, `logs/` | runtime, not committed |

## Tests

```powershell
./scripts/test.ps1            # every test
./scripts/test.ps1 Tick       # the files whose name contains "Tick"
```

No test changes the computer: every call that would touch the registry, the hosts file, DNS or a
session is mocked. CI runs the suite on `windows-latest`.
