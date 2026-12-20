# Netwatch

Parental controls for a Windows computer that you run yourself. Netwatch locks down a child's
account at a **level** a parent chooses: hours, a daily allowance, blocked programs and sites,
SafeSearch, family DNS, and locked system tools. The parent changes it from their phone or laptop
over **[Tailscale](https://tailscale.com)**, with no cloud service, account or password involved.

It is one PowerShell 7 script with its parts in `lib/`, state in plain JSON files, Pester tests,
and two scheduled tasks that run it as SYSTEM.

> **Status: early.** The tests pass, with every call that would change the system mocked, but it has
> not yet been tried end to end on a real child's computer. What it does and does not stop, and
> why, is in [POLICY.md](POLICY.md). Read that before relying on it.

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
- **Idle mode** lifts every restriction, the baseline included, while keeping the control page
  reachable: no policies, no blocked sites or programs, no time counted, no sign-outs. Switch it
  on and off from the control page or with `idle` / `resume`, for a while or until resumed. The
  level comes back as it was. Only the setting that keeps Tailscale connected stays, so you can
  end idle mode remotely.
- **Updates itself**: every 15 minutes the tick asks GitHub whether `main` has moved. A new
  version is downloaded, loaded once in a separate process with this computer's config, and put
  in place only if it loads. One that doesn't is never tried again. No git and no token are
  needed on the child's computer; to update from a private fork instead, give a fine-grained token
  that can only read that repository's contents (`update.repo`, `update.token`).
- **Your own levels** go in `levels.local/` in the install folder. A file there replaces the shipped
  level of the same name, and updates never touch it.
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

On the child's computer, get this repository (clone it, or download and unzip it), then
**double-click `setup.cmd`**. It works on a new computer with nothing installed:

1. asks Windows to run as administrator;
2. installs PowerShell 7 and Tailscale with winget, if they are missing;
3. joins the tailnet, unattended, with `-AuthKey` (best: a key tagged `tag:netwatch`) or a browser sign-in;
4. finds the child's account (the only standard user, or asks which one), and if it is an
   administrator, offers to make it a standard user;
5. lets you pick the parent devices from the tailnet's devices;
6. checks it can read the repository it updates from. Only for a private fork does it need a
   token: then, when no `-UpdateToken` was given, it asks for a fine-grained one (that repository
   only, Contents: Read-only);
7. copies Netwatch to `C:\Program Files\Netwatch`, writes `config.local.json` there, registers the
   tasks (`scripts/install.ps1`) and starts them.

It asks only for what it was not given and cannot work out. To have it ask nothing, give everything:

```powershell
.\setup.ps1 -ChildAccount kid -ParentDevices parent-phone,laptop -AuthKey tskey-auth-... [-DemoteChild] [-DefaultLevel tween] [-NoAutoUpdate]
.\setup.ps1 -DryRun                    # what it would do; changes nothing
```

With `-NonInteractive`, or when nobody can answer, it stops and names the parameter to pass instead
of asking. Updates come on their own after that. Run setup again only to change what it asks about.
The config, the state and `levels.local/` are kept.

To take it all away, including every policy Netwatch set:
`& "$env:ProgramFiles\PowerShell\7\pwsh.exe" -File "$env:ProgramFiles\Netwatch\scripts\install.ps1" -Uninstall`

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
./netwatch.ps1 idle 3h                # lift every restriction for 3 hours (no time: until resumed)
./netwatch.ps1 resume                 # end idle mode
./netwatch.ps1 update [-DryRun]       # update now instead of waiting for the tick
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
| `lib/Idle.ps1` | idle mode: every restriction lifted, until resumed or a time |
| `lib/Update.ps1` | self-update from GitHub, loaded once before it is used |
| `lib/Tick.ps1` | screen time, warnings, signing out, extensions, the state lock |
| `lib/Tailnet.ps1` | who may use the control page |
| `lib/WebApp.ps1` | the control page server |
| `levels/` | the level files |
| `setup.cmd`, `setup.ps1` | from nothing to running: dependencies, tailnet, config, install |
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
