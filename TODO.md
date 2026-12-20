# To do

Roughly in order of how much each would help.

- [ ] **Push the update's outcome** to the parent (updated, rejected, failing to check).
- [ ] **Try it on a real machine** with a real standard account: install, every level, sign-out,
      the control page from a phone, uninstall. So far only the tests have run, with every system
      call mocked.
- [ ] **Push notifications to the parent** (for example through a self-hosted ntfy server): the child signed out, a
      blocked program was stopped, the tick has not run for N minutes.
- [ ] **Requests from the child**: a "ask for more time" button or command that pushes to the
      parent, who answers with a button.
- [ ] **Tamper watch**: alert when the tick or control page task is missing or disabled, when the
      hosts block or a policy had to be put back, or when the clock jumps.
- [ ] **Tailscale stay-on**: verify `AlwaysOn.Enabled` (its registry type was not found in the docs)
      and add it to the baseline. Check whether a standard user can disconnect Tailscale from the tray
      while `UnattendedMode` is `always`. System policies may need a paid Tailscale plan.
- [ ] **Stronger program blocking**: AppLocker or WDAC publisher rules instead of names, if they
      are enforced on this edition of Windows.
- [ ] **Internet off as a level option**, without cutting Tailscale: a firewall outbound default
      of block with allow rules for tailscaled and the system's DNS.
- [ ] **Idle detection**, so unlocked-but-idle time does not count (query the session's last input).
- [ ] **Per-level schedules**: switch levels by time on their own (homework on weekdays 15:30-17:00).
- [ ] **Usage history**: keep each day's minutes and blocked attempts, and show a week on the page.
- [ ] **Log rotation** for `logs/` and `state/audit.jsonl`.
