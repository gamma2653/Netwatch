# What Netwatch does, and what it does not

Netwatch is a set of locks on a standard user account. It is meant to make the rules easy to keep and
hard to break by accident or casually. It does not hold up against a determined, technical teenager
with physical access to the machine. Be honest with the child about what it does: the levels are
meant to loosen as they grow.

## The ground it stands on

Everything rests on these. If one fails, the rest can be undone.

1. **The child's account is a standard user.** `scripts/install.ps1` refuses an administrator.
   Nobody else's administrator password is known to the child.
2. **Netwatch runs as SYSTEM**, from scheduled tasks, and its folder can only be read and written
   by Administrators and SYSTEM. The child cannot stop the tasks, read the config or edit the
   state files.
3. **The parent controls are only reachable over the tailnet**, from named parent devices, and
   never from the child's computer itself.
4. **Physical access wins.** Booting another OS, resetting Windows or pulling the drive gets
   past all of it. Set a firmware (BIOS/UEFI) password and turn off booting from USB if that matters.

## What each part really does

| Part | Holds against | Does not hold against |
|---|---|---|
| Hours and daily time (sign-out) | using the computer outside the rules | another device; another account on the computer |
| Blocked programs (DisallowRun + stopped each minute) | starting them from Start or Explorer, and running them for longer than a minute | a renamed copy of the program (the name is what is checked); portable programs not on the list |
| Blocked sites (hosts file) | typing the site in a browser that uses Windows DNS | VPNs, proxies, other browsers with their own DNS (`browser-doh-off` covers Edge and Chrome only) |
| Family DNS (Cloudflare 1.1.1.3) | most adult and malware sites | a VPN; DNS set inside an app |
| SafeSearch, YouTube Restricted (Edge, Chrome) | explicit search results | other browsers, which is why levels block Firefox, Brave, Opera and Tor |
| Task Manager, Registry Editor, cmd, PowerShell, Control Panel, Run, USB storage | casual tampering and casual installs | a child with admin rights (see the ground rules) |
| Screen-time count | counts a minute each tick the session is active and not locked | idle time with the screen unlocked counts as use |

## Idle mode and updates

- **Idle mode lifts everything**, the baseline included. While it is on, the computer is as if
  Netwatch were not installed, except that Tailscale stays connected so a parent can end it.
  Give it an end time when you can, so it doesn't stay on by mistake.
- **Updates run code from the repository as SYSTEM** on the child's computer. Whoever can push to
  `main` controls every installed Netwatch, so `main` must be protected. If you would rather
  decide when your computer takes a change, point `update.repo` at your own fork, or turn updates
  off (`update.enabled: false`, or setup's `-NoAutoUpdate`). A token, needed only for a private
  fork, should read that one repository and nothing else. A version that doesn't
  load is rejected, but a version that loads and is wrong is not caught. The version it replaced
  is kept in `state/update/previous`.

## Rules for changes to Netwatch

- **Fail closed.** Anything that cannot be read or decided means less access, not more: a broken
  level is `lockdown`, an unknown device is refused, and if Tailscale cannot be asked, nobody gets in.
- **Remove only what Netwatch set** (`state/applied.json`). Never delete a policy value it did not write.
- **Every parent action is recorded** in `state/audit.jsonl` with who did it.
- **No test touches the real system.** Each call that changes the computer is a small function
  in `lib/Enforce.ps1` that tests mock.
- **Look up a new policy before adding it.** A registry value with a wrong name does nothing,
  silently. Link the Microsoft, Google or Tailscale documentation in the commit.
