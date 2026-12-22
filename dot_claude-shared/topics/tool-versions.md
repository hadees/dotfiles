## Confirm the tool before you rely on it

- Never assume which build or version of a program a host runs. Before a
  procedure depends on a tool's options or behaviour on any host (a remote
  box, a container, a phone shell, this machine), confirm it there: `command
  -v` or `type` for which binary answers, then its version. BusyBox and full
  builds, BSD and GNU, a package manager's copy and the system's share a name
  and differ in what they accept (operator, 2026-12-21: "never assume you
  have the version of a program you think you do, always confirm it").
- Call the confirmed binary by its absolute path in the procedure, unless
  `type` says a shell function or alias answers the name. That is a wrapper
  put there on purpose (`gh`, `ssh`, `scp`, `sftp` and `curl` from
  `.functions` route the account or the tailnet), and a path around it drops
  the routing: keep calling it by name, and confirm what it runs (`type -a`
  lists it) and the version it reports. A binary
  or version that is not the one the plan assumed is a stop: re-plan for what
  is there, never improvise a retry around the error (learned 2026-12-21: a
  bare `ip` on a router was a BusyBox applet that rejects routing-table ids
  above 255; the plan assumed iproute2, and the improvised retry took the
  network down).
- Keep what you confirm. Where a repo records tool versions per host, read
  it first as the expectation, check it cheaply on the host, and update the
  record when it is wrong or missing; where the repo keeps none, start one
  with what you confirmed, never in a public repository. The record is a hint that can go stale, never a
  substitute for the check.
