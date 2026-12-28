#!/usr/bin/env bats

# bin/tailnet runs one userspace tailscaled per Tailscale network and decides,
# for a target host, which daemon (if any) should proxy it; the ssh/scp/sftp/
# curl wrappers in dot_functions pick the cwd's preferred tailnet from git
# config and act on that decision. These tests drive the real script and the
# real functions under a sandboxed HOME with stub tailscale/tailscaled/
# launchctl/systemctl/ssh/scp/sftp/curl binaries that record their argv and
# answer `status --json` from fixture files. All names here are fixtures — no
# real account, tailnet, or host names may appear (see CLAUDE.md).

setup() {
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig"
  export GIT_CONFIG_SYSTEM=/dev/null
  export GIT_CONFIG_NOSYSTEM=1
  unset TAILNET TAILNET_STATE XDG_STATE_HOME XDG_CONFIG_HOME
  # bats inherits CLAUDECODE when run from a Claude Code session; the
  # doctor's shell: line reports it, so the default case must not see it.
  unset CLAUDECODE
  # ...and a pinned Claude session exports BROWSER/OPEN_AS_ALIAS, which
  # would turn open-as's one-argument usage error into a valid open.
  unset BROWSER OPEN_AS_ALIAS
  unset ALL_PROXY all_proxy HTTPS_PROXY https_proxy HTTP_PROXY http_proxy NO_PROXY no_proxy
  DOTFUNCTIONS="$BATS_TEST_DIRNAME/../dot_functions"
  # The state dir holds unix sockets, and a socket path is limited to ~104
  # bytes on macOS — bats' tmpdir is far deeper than that — so it lives in a
  # short scratch dir (TAILNET_STATE is the script's and the functions'
  # override), removed in teardown.
  export TAILNET_STATE="$(mktemp -d /tmp/tailnet-test.XXXXXX)"
  STATE="$TAILNET_STATE"
  # The wrappers and `tailnet up` mktemp their output copy in TMPDIR, and
  # teardown globs those copies away; a per-test TMPDIR keeps a concurrent
  # run's teardown from deleting this run's live copy under its watcher.
  export TMPDIR="$BATS_TEST_TMPDIR"

  # Fixture pins: personal repos map to tailnet "personal", work repos to
  # "work", one personal side project is pinned to the work tailnet.
  git config --file "$GIT_CONFIG_GLOBAL" credential.https://github.com/octo-work-org.username work-account
  git config --file "$GIT_CONFIG_GLOBAL" credential.https://github.com/octo-personal.username personal-account
  git config --file "$GIT_CONFIG_GLOBAL" credential.https://github.com/octo-newbie.username newbie-account
  git config --file "$GIT_CONFIG_GLOBAL" tailnet.profile.work-account work
  git config --file "$GIT_CONFIG_GLOBAL" tailnet.profile.personal-account personal
  git config --file "$GIT_CONFIG_GLOBAL" tailnet.profile.newbie-account never-installed
  git config --file "$GIT_CONFIG_GLOBAL" tailnet.octo-personal/side-project.profile work
  git config --file "$GIT_CONFIG_GLOBAL" init.defaultBranch main
  # Alias -> opaque-token pins for open-as (overlay-supplied in real life);
  # "personal" deliberately has none, to cover the untagged fallback.
  git config --file "$GIT_CONFIG_GLOBAL" browser.tag.work wk94fjq2x
  # Mount specs (overlay-supplied in real life): one full, one minimal —
  # no user and no mountpoint — to cover the defaults.
  git config --file "$GIT_CONFIG_GLOBAL" tailnet-mount.workdata.tailnet work
  git config --file "$GIT_CONFIG_GLOBAL" tailnet-mount.workdata.host workbox
  git config --file "$GIT_CONFIG_GLOBAL" tailnet-mount.workdata.path /srv/data
  git config --file "$GIT_CONFIG_GLOBAL" tailnet-mount.workdata.user tester
  git config --file "$GIT_CONFIG_GLOBAL" tailnet-mount.baredata.tailnet work
  git config --file "$GIT_CONFIG_GLOBAL" tailnet-mount.baredata.host workbox
  git config --file "$GIT_CONFIG_GLOBAL" tailnet-mount.baredata.path /srv/bare

  # Two installed tailnets with live sockets: the system daemon (the app) is
  # on the personal one, so personal hosts go direct and work hosts via the
  # work daemon. `shared` is a node name that exists in both.
  export TS_FIXTURES="$BATS_TEST_TMPDIR/fixtures"
  mkdir -p "$TS_FIXTURES" "$STATE/personal" "$STATE/work"
  echo 1055 > "$STATE/personal/port"
  echo 1056 > "$STATE/work/port"
  fixture personal personal-net.ts.net homebox 100.101.1.2 shared 100.101.1.3
  fixture work work-net.ts.net workbox 100.102.3.4 shared 100.102.3.5
  cp "$TS_FIXTURES/personal.json" "$TS_FIXTURES/system.json"
  make_socket personal
  make_socket work

  # Stubs. Every invocation's argv is appended to its log.
  BIN="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$BIN"
  export TS_LOG="$BATS_TEST_TMPDIR/tailscale.log"
  export LAUNCHCTL_LOG="$BATS_TEST_TMPDIR/launchctl.log"
  export SYSTEMCTL_LOG="$BATS_TEST_TMPDIR/systemctl.log"
  export SSH_LOG="$BATS_TEST_TMPDIR/ssh.log"
  export CURL_LOG="$BATS_TEST_TMPDIR/curl.log"
  export OPEN_LOG="$BATS_TEST_TMPDIR/open.log"
  export RCLONE_LOG="$BATS_TEST_TMPDIR/rclone.log"
  export UMOUNT_LOG="$BATS_TEST_TMPDIR/umount.log"
  export MOUNT_TABLE="$BATS_TEST_TMPDIR/mount-table"
  : > "$TS_LOG"; : > "$LAUNCHCTL_LOG"; : > "$SYSTEMCTL_LOG"; : > "$SSH_LOG"; : > "$CURL_LOG"; : > "$OPEN_LOG"
  : > "$RCLONE_LOG"; : > "$UMOUNT_LOG"; : > "$MOUNT_TABLE"
  export FAKE_OS=Darwin

  cat > "$BIN/tailscaled" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$TS_LOG"
STUB
  cat > "$BIN/tailscale" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$TS_LOG"
sock=
for a in "$@"; do case $a in --socket=*) sock=${a#--socket=};; esac; done
case " $* " in
  *" status --json"*)
    if [ -n "$sock" ]; then
      d=${sock%/tailscaled.sock}; name=${d##*/}
      cat "$TS_FIXTURES/$name.json"
    else
      cat "$TS_FIXTURES/system.json"
    fi;;
  *" debug prefs "*)
    d=${sock%/tailscaled.sock}; name=${d##*/}
    [ -f "$TS_FIXTURES/$name.hang" ] && exec sleep 10
    [ -f "$TS_FIXTURES/$name.prefs" ] || { echo "failed to connect to local tailscaled" >&2; exit 1; }
    cat "$TS_FIXTURES/$name.prefs";;
  *" switch --list "*) printf 'ID    Tailnet          Account\n0001  personal-net     someone@example.com*\n0002  work-net         someone@example.org\n';;
  *" nc "*) echo "NC: $*";;
  *" up "*)
    echo "UP: $*"
    if [ -n "${FAKE_UP_URL:-}" ]; then
      printf 'To authenticate, visit:\n\n\t%s\n' "$FAKE_UP_URL"
      sleep 3
    fi;;
esac
STUB
  cat > "$BIN/launchctl" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$LAUNCHCTL_LOG"
# After a bootout the job reads as loaded for as many prints as
# $BATS_TEST_TMPDIR/still-loaded holds (none by default), as launchd does.
gone="$BATS_TEST_TMPDIR/booted-out"
case "$1 $2" in
  "bootout "*) : > "$gone";;
  "bootstrap "*) rm -f "$gone";;
  "print gui/"*/homebrew.mxcl.tailscale) [ -n "$FAKE_BREW_SERVICE" ] || exit 1;;
  "print gui/"*/local.tailnet.*)
    if [ -f "$gone" ]; then
      n=$(cat "$BATS_TEST_TMPDIR/still-loaded" 2>/dev/null || echo 0)
      [ "$n" -gt 0 ] || exit 1
      echo $((n - 1)) > "$BATS_TEST_TMPDIR/still-loaded"
    fi
    echo "	pid = 4242"; echo "	state = running";;
esac
exit 0
STUB
  cat > "$BIN/systemctl" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$SYSTEMCTL_LOG"
case "$*" in
  "--user show-environment") [ "$FAKE_OS" = Linux ] || exit 1;;
  "--user is-active "*) echo active;;
  "--user show -p MainPID --value "*) echo 4343;;
esac
exit 0
STUB
  cat > "$BIN/uname" <<'STUB'
#!/bin/sh
echo "${FAKE_OS:-Darwin}"
STUB
  cat > "$BIN/hostname" <<'STUB'
#!/bin/sh
echo Testbox.local
STUB
  # lsof and netstat log their argv; each reports a listener only for the
  # ports a test lists, so a test can tell which of the two was asked.
  cat > "$BIN/lsof" <<'STUB'
#!/bin/sh
echo "$*" >> "$BATS_TEST_TMPDIR/lsof.log"
for a in "$@"; do
  case $a in -iTCP:*) grep -qx "${a#-iTCP:}" "$BATS_TEST_TMPDIR/lsof-listen" 2>/dev/null && exit 0;; esac
done
exit 1
STUB
  cat > "$BIN/netstat" <<'STUB'
#!/bin/sh
echo "$*" >> "$BATS_TEST_TMPDIR/netstat.log"
for a in "$@"; do
  [ "$a" = -rn ] && { cat "$BATS_TEST_TMPDIR/netstat-routes.out" 2>/dev/null; exit 0; }
done
cat "$BATS_TEST_TMPDIR/netstat.out" 2>/dev/null
exit 0
STUB
  # arp and ip read this machine's neighbours and default route; the files a
  # test fills (see fake_gateway) stand in for them, so the host's own network
  # decides nothing. ifconfig defaults to an address outside every fixture route.
  cat > "$BIN/arp" <<'STUB'
#!/bin/sh
cat "$BATS_TEST_TMPDIR/arp.out" 2>/dev/null
exit 0
STUB
  cat > "$BIN/ip" <<'STUB'
#!/bin/sh
case "$*" in
  "-4 route show default") cat "$BATS_TEST_TMPDIR/ip-route.out" 2>/dev/null; exit 0;;
  "neigh show") cat "$BATS_TEST_TMPDIR/ip-neigh.out" 2>/dev/null; exit 0;;
esac
exit 1
STUB
  fake_ifconfig 192.0.2.5
  # ssh -G: resolve `hostname` from the first operand the way ssh would
  # (skipping option values), echo proxyjump/proxycommand when -J/-o set them;
  # anything else records the run.
  cat > "$BIN/ssh" <<'STUB'
#!/bin/sh
if [ "$1" = -G ]; then
  shift; host=; skip=0; pj=; pc=
  for a in "$@"; do
    if [ $skip = 1 ]; then
      case $last in -J) pj=$a;; -o) case $a in ProxyCommand=*) pc=${a#ProxyCommand=};; esac;; esac
      skip=0; continue
    fi
    case $a in
      -p|-o|-i|-l|-J|-F|-c|-L|-R|-D|-W|-E|-e|-I|-m|-O|-Q|-S|-w) skip=1; last=$a;;
      -*) ;;
      *) [ -z "$host" ] && host=$a;;
    esac
  done
  [ -n "$host" ] || { echo "usage: ssh ..." >&2; exit 255; }
  case $host in *@*) host=${host#*@};; esac
  case $host in nohost.invalid) exit 255;; esac
  echo "user tester"
  echo "hostname $host"
  echo "port 22"
  [ -n "$pj" ] && echo "proxyjump $pj"
  [ -n "$pc" ] && echo "proxycommand $pc"
  exit 0
fi
printf '%s\n' "$*" >> "$SSH_LOG"
if [ -n "${FAKE_SSH_CHECK_URL:-}" ]; then
  # Tailscale SSH check mode: the server banner with the auth URL arrives on
  # stderr mid-session and the connection waits; the sleep gives the
  # wrapper's watcher (1s poll) time to see it before ssh "exits".
  printf '# Tailscale SSH requires an additional check.\n# To authenticate, visit: %s\n' "$FAKE_SSH_CHECK_URL" >&2
  sleep 3
fi
echo "RAN ssh: $*"
STUB
  cat > "$BIN/scp" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$SSH_LOG"
echo "RAN scp: $*"
STUB
  cat > "$BIN/sftp" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$SSH_LOG"
echo "RAN sftp: $*"
STUB
  cat > "$BIN/curl" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$CURL_LOG"
echo "RAN curl: $*"
STUB
  # `open` records instead of opening (shadows the real /usr/bin/open on
  # macOS — the tests must never reach a browser).
  cat > "$BIN/open" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$OPEN_LOG"
STUB
  # `mount` prints a fixture mount table (shadows the real one): whatever
  # FAKE_MOUNTED names, plus every mountpoint the rclone stub "mounted".
  cat > "$BIN/mount" <<'STUB'
#!/bin/sh
[ -n "${FAKE_MOUNTED:-}" ] && printf 'localhost:/ on %s (nfs, nodev, nosuid)\n' "$FAKE_MOUNTED"
[ -n "${MOUNT_TABLE:-}" ] && [ -f "$MOUNT_TABLE" ] && cat "$MOUNT_TABLE"
exit 0
STUB
  cat > "$BIN/umount" <<'STUB'
#!/bin/sh
printf 'umount %s\n' "$*" >> "$UMOUNT_LOG"
STUB
  cat > "$BIN/fusermount3" <<'STUB'
#!/bin/sh
printf 'fusermount3 %s\n' "$*" >> "$UMOUNT_LOG"
STUB
  chmod +x "$BIN"/*
  cp "$BATS_TEST_DIRNAME/../bin/executable_tailnet" "$BIN/tailnet"
  cp "$BATS_TEST_DIRNAME/../bin/executable_open-as" "$BIN/open-as"
  chmod +x "$BIN/tailnet" "$BIN/open-as"
  TAILNET_BIN="$BIN/tailnet"
  export PATH="$BIN:$PATH"
}

# fixture <name> <suffix> <host1> <ip1> <host2> <ip2> — a status --json in the
# real layout: Self first, MagicDNSSuffix, then peers.
fixture() {
  cat > "$TS_FIXTURES/$1.json" <<EOF
{
  "Version": "1.0.0-fixture",
  "BackendState": "Running",
  "TailscaleIPs": [
    "100.100.0.1"
  ],
  "Self": {
    "ID": "selfid",
    "HostName": "Testbox-$1",
    "DNSName": "testbox-$1.$2.",
    "TailscaleIPs": [
      "100.100.0.1"
    ],
    "KeyExpiry": "2030-01-01T00:00:00Z"
  },
  "MagicDNSSuffix": "$2",
  "CurrentTailnet": {
    "Name": "$1-net",
    "MagicDNSSuffix": "$2"
  },
  "Peer": {
    "nodekey:aaaa": {
      "ID": "peer1",
      "HostName": "$3",
      "DNSName": "$3.$2.",
      "TailscaleIPs": [
        "$4",
        "fd7a:115c:a1e0::1"
      ],
      "Addrs": [
        "$4:41641"
      ]
    },
    "nodekey:bbbb": {
      "ID": "peer2",
      "HostName": "$5",
      "DNSName": "$5.$2.",
      "TailscaleIPs": [
        "$6"
      ]
    }
  }
}
EOF
}

# A unix socket file for tailnet <name>: `route` and `status` skip a daemon
# whose socket is missing without asking tailscale (a missing socket makes the
# real CLI stall for two seconds).
make_socket() {
  # zsh's socket module: present wherever the tests run, unlike a perl or
  # python that version-manager shims may hide once HOME is sandboxed.
  zsh -fc 'zmodload zsh/net/socket && zsocket -l "$1"' zsh "$STATE/$1/tailscaled.sock"
}

# An rclone stub, created per-test (its absence is the "not installed" case):
# logs its argv one per line — so an argument that must arrive as ONE word
# (the --sftp-ssh command) can be asserted exactly — and, on success, adds
# the mountpoint ($3) to the fake mount table so the script's post-mount
# check sees it. FAKE_RCLONE_RC exits early without "mounting".
make_rclone_stub() {
  cat > "$BIN/rclone" <<'STUB'
#!/bin/sh
printf '%s\n' "$@" >> "$RCLONE_LOG"
[ -n "${FAKE_RCLONE_RC:-}" ] && exit "$FAKE_RCLONE_RC"
printf 'localhost:/ on %s (nfs, nodev, nosuid)\n' "$3" >> "$MOUNT_TABLE"
exit 0
STUB
  chmod +x "$BIN/rclone"
}

teardown() {
  [ -n "$TAILNET_STATE" ] && [ -d "$TAILNET_STATE" ] && rm -rf "$TAILNET_STATE"
  # The auth-URL watchers poll while their copy file exists; removing any
  # leftovers here guarantees no watcher survives a test (a survivor holds
  # bats' fd 3 and blocks the whole run until its loop bound hits).
  rm -f "${TMPDIR:-/tmp}"/tailnet-auth.?????? "${TMPDIR:-/tmp}"/tailnet-up.??????
  return 0
}

make_repo() {
  local dir="$BATS_TEST_TMPDIR/repo-$RANDOM"
  git init -q "$dir"
  git -C "$dir" remote add origin "$1"
  cd "$dir" && pwd -P
}

in_repo() { # <repo> <zsh code…>
  local repo=$1; shift
  # $ZOPTS, when set, is applied before the functions are sourced — to run
  # them under another program's zsh options (see CLAUDE_CODE_OPTS).
  run zsh -c "${ZOPTS:+setopt $ZOPTS;} source '$DOTFUNCTIONS'; cd '$repo'; $*"
}

# The option set Claude Code's Bash tool runs zsh with (read off `setopt` in
# such a session): bare glob qualifiers off, so a `(N)` is literal text and
# NOMATCH aborts the function that globbed. Every wrapper must behave the
# same there as in an interactive shell.
CLAUDE_CODE_OPTS="no_bare_glob_qual no_case_glob glob_star_short no_extended_glob nomatch"

# --- script: registry ------------------------------------------------------

@test "tailnet: names/port/sock/dir/proxy-url read the state dir" {
  run tailnet names
  [ "$status" -eq 0 ]
  [ "$output" = $'personal\nwork' ]
  run tailnet port work
  [ "$output" = 1056 ]
  run tailnet sock work
  [ "$output" = "$STATE/work/tailscaled.sock" ]
  run tailnet dir personal
  [ "$output" = "$STATE/personal" ]
  run tailnet proxy-url work
  [ "$output" = "socks5h://localhost:1056" ]
  run tailnet port never-installed
  [ "$status" -eq 1 ]
  [[ "$output" == *"not installed (run: tailnet install never-installed)"* ]]
  run tailnet port ../evil
  [ "$status" -eq 1 ]
  [[ "$output" == *"invalid tailnet name"* ]]
}

@test "tailnet: daemon-bin is tailscaled on PATH and cli its sibling, never the app's shim" {
  run tailnet daemon-bin
  [ "$output" = "$BIN/tailscaled" ]
  run tailnet cli
  [ "$output" = "$BIN/tailscale" ]
  # Without a tailscaled, a PATH tailscale that execs the app bundle is refused.
  # (PATH is cut down to the stubs + base system: the machine running the
  # tests may well have the real tailscaled and brew installed.)
  rm "$BIN/tailscaled" "$BIN/tailscale"
  printf '#!/bin/sh\nexec /Applications/Tailscale.app/Contents/MacOS/Tailscale "$@"\n' > "$BIN/tailscale"
  chmod +x "$BIN/tailscale"
  export PATH="$BIN:/usr/bin:/bin"
  run tailnet cli
  [ "$status" -eq 1 ]
  [[ "$output" == *"no usable tailscale CLI"* ]]
  run tailnet daemon-bin
  [ "$status" -eq 1 ]
}

# --- script: install / uninstall ------------------------------------------

@test "tailnet install (macOS): writes the launchd agent with the userspace flags and starts it" {
  run tailnet install extra 1060
  [ "$status" -eq 0 ]
  [[ "$output" == *"extra installed — proxy on 127.0.0.1:1060, agent local.tailnet.extra"* ]]
  [[ "$output" == *"next: tailnet up extra"* ]]
  [ "$(cat "$STATE/extra/port")" = 1060 ]
  [ -d "$STATE/extra/logs" ]
  plist="$HOME/Library/LaunchAgents/local.tailnet.extra.plist"
  [ -f "$plist" ]
  grep -q "<string>$BIN/tailscaled</string>" "$plist"
  grep -q "<string>--tun=userspace-networking</string>" "$plist"
  grep -q "<string>--statedir=$STATE/extra</string>" "$plist"
  grep -q "<string>--socket=$STATE/extra/tailscaled.sock</string>" "$plist"
  grep -q "<string>--socks5-server=localhost:1060</string>" "$plist"
  grep -q "<string>--outbound-http-proxy-listen=localhost:1060</string>" "$plist"
  grep -q "<key>TS_LOGS_DIR</key>" "$plist"
  grep -q "<string>$STATE/extra/logs</string>" "$plist"
  grep -q "<key>KeepAlive</key>" "$plist"
  grep -q "<key>RunAtLoad</key>" "$plist"
  uid=$(id -u)
  grep -q "^bootstrap gui/$uid $plist\$" "$LAUNCHCTL_LOG"
  grep -q "^kickstart -k gui/$uid/local.tailnet.extra\$" "$LAUNCHCTL_LOG"
  # No brew-services warning when it isn't loaded.
  [[ "$output" != *"brew services"* ]]
  # Re-install keeps the recorded port and re-bootstraps cleanly.
  run tailnet install extra
  [ "$status" -eq 0 ]
  [ "$(cat "$STATE/extra/port")" = 1060 ]
  grep -q "^bootout gui/$uid/local.tailnet.extra\$" "$LAUNCHCTL_LOG"
}

@test "tailnet install (macOS): waits for bootout to finish before bootstrapping again" {
  # launchd keeps the old job for a moment after bootout returns; a
  # bootstrap in that window fails with error 5 and leaves nothing loaded.
  tailnet install waity 1060
  : > "$LAUNCHCTL_LOG"
  echo 3 > "$BATS_TEST_TMPDIR/still-loaded"
  tailnet install waity
  # The script also prints a Homebrew label; count only the tailnet's own calls:
  # bootout, three prints that still see the job, the one that does not, then bootstrap.
  calls=$(grep -F local.tailnet.waity "$LAUNCHCTL_LOG" | awk '{print $1}' | tr '\n' ' ')
  [ "$calls" = "bootout print print print print bootstrap kickstart " ] || { echo "$calls"; false; }
}

@test "tailnet install: picks the first free port from 1055 and warns about the crash-looping brew service" {
  FAKE_BREW_SERVICE=1 run tailnet install third
  [ "$status" -eq 0 ]
  [ "$(cat "$STATE/third/port")" = 1057 ]
  [[ "$output" == *"WARNING: brew services has tailscale loaded"* ]]
  [[ "$output" == *"brew services stop tailscale"* ]]
}

@test "tailnet install (macOS): a port something listens on is skipped, read from netstat, never lsof" {
  cat > "$BATS_TEST_TMPDIR/netstat.out" <<'OUT'
Active Internet connections (including servers)
Proto Recv-Q Send-Q  Local Address          Foreign Address        (state)
tcp4       0      0  127.0.0.1.1057         *.*                    LISTEN
tcp46      0      0  *.1058                 *.*                    LISTEN
tcp4       0      0  127.0.0.1.1059         127.0.0.1.50000        ESTABLISHED
OUT
  run tailnet install third
  [ "$status" -eq 0 ]
  [ "$(cat "$STATE/third/port")" = 1059 ]
  [ ! -e "$BATS_TEST_TMPDIR/lsof.log" ]
}

@test "tailnet install (Linux): the listener check is still lsof" {
  echo 1057 > "$BATS_TEST_TMPDIR/lsof-listen"
  FAKE_OS=Linux run tailnet install third
  [ "$status" -eq 0 ]
  [ "$(cat "$STATE/third/port")" = 1058 ]
  [ ! -e "$BATS_TEST_TMPDIR/netstat.log" ]
}

@test "tailnet install (Linux, systemd --user): writes and enables a user unit" {
  FAKE_OS=Linux run tailnet install extra 1060
  [ "$status" -eq 0 ]
  [[ "$output" == *"unit tailnet-extra"* ]]
  unit="$HOME/.config/systemd/user/tailnet-extra.service"
  [ -f "$unit" ]
  grep -q "^ExecStart=$BIN/tailscaled \"--tun=userspace-networking\" \"--statedir=$STATE/extra\" \"--socket=$STATE/extra/tailscaled.sock\" \"--socks5-server=localhost:1060\" \"--outbound-http-proxy-listen=localhost:1060\"\$" "$unit"
  grep -q "^Environment=TS_LOGS_DIR=$STATE/extra/logs\$" "$unit"
  grep -q "^Restart=always\$" "$unit"
  grep -q "^WantedBy=default.target\$" "$unit"
  grep -q "^--user daemon-reload\$" "$SYSTEMCTL_LOG"
  grep -q "^--user enable --now tailnet-extra\$" "$SYSTEMCTL_LOG"
  [ ! -s "$LAUNCHCTL_LOG" ]
}

@test "tailnet install: refuses without a tailscaled" {
  rm "$BIN/tailscaled"
  export PATH="$BIN:/usr/bin:/bin"
  run tailnet install extra
  [ "$status" -eq 1 ]
  [[ "$output" == *"tailscaled not found"* ]]
  [ ! -e "$STATE/extra" ]
}

@test "tailnet uninstall: unloads the agent, forgets the port, --purge removes the state" {
  run tailnet uninstall work
  [ "$status" -eq 0 ]
  uid=$(id -u)
  grep -q "^bootout gui/$uid/local.tailnet.work\$" "$LAUNCHCTL_LOG"
  [ ! -e "$STATE/work/port" ]
  [ -d "$STATE/work" ]
  run tailnet names
  [ "$output" = personal ]
  run tailnet uninstall personal --purge
  [ "$status" -eq 0 ]
  [ ! -e "$STATE/personal" ]
}

@test "tailnet up: always the same fixed flag set on that daemon's socket" {
  run tailnet up work --ssh
  [ "$status" -eq 0 ]
  [ "$output" = "UP: --socket=$STATE/work/tailscaled.sock up --hostname=testbox-work --accept-routes --ssh" ]
  rm "$STATE/work/tailscaled.sock"
  run tailnet up work
  [ "$status" -eq 1 ]
  [[ "$output" == *"not running"* ]]
}

@test "tailnet run: execs tailscaled in the foreground with the unit's argv" {
  run tailnet run work
  [ "$status" -eq 0 ]
  [ "$(cat "$TS_LOG")" = "--tun=userspace-networking --statedir=$STATE/work --socket=$STATE/work/tailscaled.sock --socks5-server=localhost:1056 --outbound-http-proxy-listen=localhost:1056" ]
}

# --- script: peer / route / status ----------------------------------------

@test "tailnet peer: matches short name, FQDN, IPv4, case-folded; not a stranger" {
  run tailnet peer work workbox
  [ "$status" -eq 0 ]
  run tailnet peer work WorkBox
  [ "$status" -eq 0 ]
  run tailnet peer work workbox.work-net.ts.net
  [ "$status" -eq 0 ]
  run tailnet peer work workbox.work-net.ts.net.
  [ "$status" -eq 0 ]
  run tailnet peer work 100.102.3.4
  [ "$status" -eq 0 ]
  run tailnet peer work fd7a:115c:a1e0::1
  [ "$status" -eq 0 ]
  run tailnet peer work homebox
  [ "$status" -eq 1 ]
  run tailnet peer work box
  [ "$status" -eq 1 ]
  run tailnet peer work workbox.personal-net.ts.net
  [ "$status" -eq 1 ]
  # Never a DNS lookup or `tailscale ip`: only status --json was asked.
  ! grep -qv 'status --json' "$TS_LOG" || { echo "tailscale was asked for something besides status --json"; false; }
}

@test "tailnet route: work host via work, personal host direct (the system daemon is on it), stranger exit 1" {
  run tailnet route workbox
  [ "$status" -eq 0 ]
  [ "$output" = work ]
  run tailnet route homebox
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  run tailnet route nobody
  [ "$status" -eq 1 ]
  [ "$output" = "" ]
}

@test "tailnet route: --prefer decides a name that exists in both tailnets" {
  run tailnet route --prefer work shared
  [ "$output" = work ]
  run tailnet route --prefer personal shared
  [ "$output" = "" ]           # personal, and the system daemon is on personal -> direct
  run tailnet route shared     # no preference: installed order, personal first
  [ "$output" = "" ]
}

@test "tailnet route: --force routes a non-node through the preferred tailnet unless the system daemon is on it" {
  run tailnet route --force --prefer work 10.9.8.7
  [ "$status" -eq 0 ]
  [ "$output" = work ]
  run tailnet route --force --prefer personal 10.9.8.7
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
}

@test "tailnet route: a daemon whose socket is missing is skipped without asking tailscale" {
  rm "$STATE/personal/tailscaled.sock"
  run tailnet route shared
  [ "$output" = work ]
  ! grep -q "$STATE/personal/tailscaled.sock" "$TS_LOG" || { echo "the personal tailscaled socket was used"; false; }
}

# add_route <tailnet> <cidr> [peer-id] — that tailnet's peer (default peer2)
# advertises a subnet route, in the layout status --json prints it.
add_route() {
  awk -v c="$2" -v id="\"ID\": \"${3:-peer2}\"," '{ print } index($0, id) { print "      \"PrimaryRoutes\": [\n        \"" c "\"\n      ]," }' \
    "$TS_FIXTURES/$1.json" > "$TS_FIXTURES/$1.tmp" && mv "$TS_FIXTURES/$1.tmp" "$TS_FIXTURES/$1.json"
}

# fake_ifconfig <addr> — this machine's interfaces are loopback plus <addr>.
fake_ifconfig() {
  printf '#!/bin/sh\nprintf "lo0:\\n\\tinet 127.0.0.1 netmask 0xff000000\\nen0:\\n\\tinet %s netmask 0xffffff00\\n"\n' "$1" > "$BIN/ifconfig"
  chmod +x "$BIN/ifconfig"
}

# fake_gateway <ip> <mac> — this machine's default route runs through <ip>,
# whose neighbour entry is <mac> exactly as written (so a test picks the
# spelling), in the layout of macOS (netstat, arp) and Linux (ip route, ip neigh).
fake_gateway() {
  printf 'default            %s       UGScg          en0\n' "$1" >> "$BATS_TEST_TMPDIR/netstat-routes.out"
  printf '? (%s) at %s on en0 ifscope [ethernet]\n' "$1" "$2" >> "$BATS_TEST_TMPDIR/arp.out"
  printf 'default via %s dev eth0 proto dhcp metric 100\n' "$1" >> "$BATS_TEST_TMPDIR/ip-route.out"
  printf '%s dev eth0 lladdr %s REACHABLE\n' "$1" "$2" >> "$BATS_TEST_TMPDIR/ip-neigh.out"
}

# known_lan <label> <mac> — the machine-local gitconfig lists <mac> as that LAN's gateway.
known_lan() {
  git config --file "$GIT_CONFIG_GLOBAL" --add "tailnet-lan.$1.gateway" "$2"
}

@test "tests: ifconfig, arp, ip and netstat are stubs, so the host's network decides nothing" {
  for t in ifconfig arp ip netstat; do
    [ "$(command -v $t)" = "$BIN/$t" ]
  done
}

@test "tailnet lan: names the gateway and whether its MAC is a known LAN" {
  fake_gateway 10.20.30.1 0:0:5e:0:53:1
  known_lan homelan 00:00:5E:00:53:01
  run tailnet lan
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "gateway: 10.20.30.1 at 00:00:5e:00:53:01 — known LAN homelan" ]
  [ "${lines[1]}" = "known:   homelan = 00:00:5e:00:53:01" ]
  [ "${lines[2]}" = "tally:   0" ]
  [ "${#lines[@]}" -eq 3 ]
}

@test "tailnet lan: MAC spellings compare equal" {
  fake_gateway 10.20.30.1 0:0:5e:0:53:1
  known_lan homelan 00-00-5E-00-53-01
  run tailnet lan
  [ "${lines[0]}" = "gateway: 10.20.30.1 at 00:00:5e:00:53:01 — known LAN homelan" ]
  [ "${lines[1]}" = "known:   homelan = 00:00:5e:00:53:01" ]
}

@test "tailnet lan: Linux reads ip route and ip neigh" {
  export FAKE_OS=Linux
  fake_gateway 10.20.30.1 00:00:5E:00:53:01
  known_lan homelan 00:00:5e:00:53:01
  run tailnet lan
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "gateway: 10.20.30.1 at 00:00:5e:00:53:01 — known LAN homelan" ]
  [ ! -e "$BATS_TEST_TMPDIR/netstat.log" ]
  # A FAILED neighbour entry has no address; with arp empty there is none.
  rm "$BATS_TEST_TMPDIR/arp.out"
  printf '10.20.30.1 dev eth0 FAILED\n' > "$BATS_TEST_TMPDIR/ip-neigh.out"
  run tailnet lan
  [ "${lines[0]}" = "gateway: 10.20.30.1 — no neighbour entry" ]
  # No ip neigh entry at all: net-tools' arp answers.
  : > "$BATS_TEST_TMPDIR/ip-neigh.out"
  printf '? (10.20.30.1) at 0:0:5e:0:53:1 on eth0 [ether]\n' > "$BATS_TEST_TMPDIR/arp.out"
  run tailnet lan
  [ "${lines[0]}" = "gateway: 10.20.30.1 at 00:00:5e:00:53:01 — known LAN homelan" ]
}

@test "tailnet lan: no gateway, an unlisted gateway with its remediation line, nothing configured, an invalid value" {
  run tailnet lan
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "gateway: <none — no default route through an IPv4 gateway>" ]
  [[ "${lines[1]}" == "known:   <none — tailnet-lan.<label>.gateway in a machine-local gitconfig"* ]]
  # link#N is a scope, not a gateway
  printf 'default            link#20            UCSIg           en0       !\n' >> "$BATS_TEST_TMPDIR/netstat-routes.out"
  run tailnet lan
  [ "${lines[0]}" = "gateway: <none — no default route through an IPv4 gateway>" ]
  fake_gateway 10.20.30.1 0:0:5e:0:53:9
  known_lan homelan 00:00:5e:00:53:01
  known_lan junk not-a-mac
  run tailnet lan
  [ "${lines[0]}" = "gateway: 10.20.30.1 at 00:00:5e:00:53:09 — not a known LAN" ]
  [ "${lines[1]}" = '  to mark this network as known, in a machine-local gitconfig (overlay): [tailnet-lan "<label>"] gateway = 00:00:5e:00:53:09' ]
  [ "${lines[2]}" = "known:   homelan = 00:00:5e:00:53:01" ]
  [ "${lines[3]}" = "known:   junk = not-a-mac — INVALID (six hex octets expected)" ]
}

@test "tailnet route: an IPv4 in a peer's subnet route goes through that tailnet when this machine is elsewhere" {
  add_route work 10.20.30.0/24
  run tailnet peer work 10.20.30.40
  [ "$status" -eq 0 ]
  run tailnet route 10.20.30.40
  [ "$status" -eq 0 ]
  [ "$output" = work ]
  run tailnet route 10.20.31.1
  [ "$status" -eq 1 ]
  [ "$output" = "" ]
}

@test "tailnet route: an overlapping network with no known gateway still goes through the tailnet" {
  add_route work 10.20.30.0/24
  fake_ifconfig 10.20.30.7
  run tailnet route 10.20.30.40
  [ "$status" -eq 0 ]
  [ "$output" = work ]
  fake_gateway 10.20.30.1 0:0:5e:0:53:9
  run tailnet route 10.20.30.40
  [ "$status" -eq 0 ]
  [ "$output" = work ]
  known_lan otherlan 00:00:5e:00:53:02
  run tailnet route 10.20.30.40
  [ "$status" -eq 0 ]
  [ "$output" = work ]
  run tailnet peer work 10.20.30.40
  [ "$status" -eq 0 ]
}

@test "tailnet route: on a known LAN the subnet's addresses run direct" {
  add_route work 10.20.30.0/24
  fake_ifconfig 10.20.30.7
  fake_gateway 10.20.30.1 0:0:5e:0:53:1
  known_lan homelan 00:00:5E:00:53:01
  run tailnet route 10.20.30.40
  [ "$status" -eq 3 ]
  [ "$output" = "" ]
  run tailnet peer work 10.20.30.40
  [ "$status" -eq 3 ]
  run tailnet route 10.20.31.1
  [ "$status" -eq 1 ]
}

@test "tailnet route: a known gateway outside the subnet route does not make this the LAN" {
  add_route work 10.20.30.0/24
  fake_ifconfig 10.20.30.7
  fake_gateway 192.0.2.1 0:0:5e:0:53:1
  known_lan homelan 00:00:5e:00:53:01
  run tailnet route 10.20.30.40
  [ "$status" -eq 0 ]
  [ "$output" = work ]
}

@test "tailnet route: a known LAN elsewhere changes nothing for a subnet this machine is not on" {
  add_route work 10.20.30.0/24
  fake_ifconfig 192.0.2.5
  fake_gateway 192.0.2.1 0:0:5e:0:53:1
  known_lan homelan 00:00:5e:00:53:01
  run tailnet route 10.20.30.40
  [ "$status" -eq 0 ]
  [ "$output" = work ]
}

@test "tailnet route: an unrecognised overlapping network is proxied even when the app is on that tailnet" {
  add_route personal 10.20.30.0/24
  run tailnet route 10.20.30.40
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  fake_ifconfig 10.20.30.7
  run tailnet route 10.20.30.40
  [ "$status" -eq 0 ]
  [ "$output" = personal ]
}

@test "tailnet route --force: an overlapping network is proxied even when the app is on that tailnet" {
  add_route personal 10.20.30.0/24
  fake_ifconfig 10.20.30.7
  run tailnet route --force --prefer personal 10.20.30.40
  [ "$output" = personal ]
  fake_gateway 10.20.30.1 0:0:5e:0:53:1
  known_lan homelan 00:00:5e:00:53:01
  run tailnet route --force --prefer personal 10.20.30.40
  [ "$output" = personal ]
  fake_ifconfig 192.0.2.5
  run tailnet route --force --prefer personal 10.20.30.40
  [ "$output" = "" ]
}

@test "tailnet route: the most specific subnet route decides, and an exit node's /0 never counts" {
  add_route work 10.20.0.0/16 peer1
  add_route work 10.20.30.0/24 peer2
  fake_ifconfig 10.20.99.7
  fake_gateway 10.20.99.1 0:0:5e:0:53:1
  known_lan homelan 00:00:5e:00:53:01
  run tailnet route 10.20.30.40
  [ "$status" -eq 0 ]
  [ "$output" = work ]
  # a second fixture: only an exit node's default route
  rm "$BATS_TEST_TMPDIR/netstat-routes.out" "$BATS_TEST_TMPDIR/arp.out"
  fixture work work-net.ts.net workbox 100.102.3.4 shared 100.102.3.5
  add_route work 0.0.0.0/0
  run tailnet route 10.99.0.1
  [ "$status" -eq 1 ]
}

@test "tailnet route (Linux): the gateway comes from ip route and ip neigh" {
  export FAKE_OS=Linux
  add_route work 10.20.30.0/24
  fake_ifconfig 10.20.30.7
  fake_gateway 10.20.30.1 00:00:5E:00:53:01
  known_lan homelan 00:00:5e:00:53:01
  run tailnet route 10.20.30.40
  [ "$status" -eq 3 ]
  rm "$BATS_TEST_TMPDIR/arp.out"
  printf '10.20.30.1 dev eth0 FAILED\n' > "$BATS_TEST_TMPDIR/ip-neigh.out"
  run tailnet route 10.20.30.40
  [ "$status" -eq 0 ]
  [ "$output" = work ]
}

@test "tailnet route: a broken arp or netstat means not known, never a failure" {
  add_route work 10.20.30.0/24
  fake_ifconfig 10.20.30.7
  fake_gateway 10.20.30.1 0:0:5e:0:53:1
  known_lan homelan 00:00:5e:00:53:01
  printf '#!/bin/sh\necho garbage\nexit 1\n' > "$BIN/arp"
  run tailnet route 10.20.30.40
  [ "$status" -eq 0 ]
  [ "$output" = work ]
}

@test "tailnet route --explain: one reason line, never the name, same status" {
  add_route work 10.20.30.0/24
  # this machine is elsewhere
  run tailnet route --explain 10.20.30.40
  [ "$status" -eq 0 ]
  [ "$output" = "10.20.30.0/24 on work: this machine is not on that subnet" ]
  # an overlapping network that is not known
  fake_ifconfig 10.20.30.7
  run tailnet route --explain 10.20.30.40
  [ "$status" -eq 0 ]
  [ "$output" = "10.20.30.0/24 on work: this network overlaps it and is not a known LAN, so work carries it (tailnet lan shows how to mark a known LAN)" ]
  # a known LAN keeps the exit status 3
  fake_gateway 10.20.30.1 0:0:5e:0:53:1
  known_lan homelan 00:00:5e:00:53:01
  run tailnet route --explain 10.20.30.40
  [ "$status" -eq 3 ]
  [ "$output" = "10.20.30.0/24 on work: this machine is on it (known LAN homelan)" ]
  # forced
  run tailnet route --explain --force --prefer work 10.20.30.40
  [ "$status" -eq 0 ]
  [ "$output" = "10.20.30.0/24 on work: forced through work although this network overlaps it" ]
  # no subnet route involved: a node and a stranger give no line
  run tailnet route --explain workbox
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  run tailnet route --explain 10.99.0.1
  [ "$status" -eq 1 ]
  [ "$output" = "" ]
}

@test "tailnet route: an unrecognised overlap is counted, an explained or forced one is not" {
  add_route work 10.20.30.0/24
  fake_ifconfig 10.20.30.7
  count="$STATE/lan-unrecognised.count"
  run tailnet route 10.20.30.40
  run tailnet route 10.20.30.40
  [ "$output" = work ]
  [ "$(wc -c < "$count" | tr -d ' ')" -eq 2 ]
  run tailnet route --explain 10.20.30.40
  run tailnet route --force --prefer work 10.20.30.40
  [ "$(wc -c < "$count" | tr -d ' ')" -eq 2 ]
  run tailnet lan
  [[ "${lines[-1]}" =~ ^"tally:   2 through a tailnet on an unrecognised overlapping network, last "[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z" work 10.20.30.0/24"$ ]]
  # a write that fails changes nothing
  rm "$count"
  mkdir "$count"
  run tailnet route 10.20.30.40
  [ "$status" -eq 0 ]
  [ "$output" = work ]
}

@test "tailnet names: the tally files are not tailnets" {
  add_route work 10.20.30.0/24
  fake_ifconfig 10.20.30.7
  run tailnet route 10.20.30.40
  [ -s "$STATE/lan-unrecognised.count" ]
  [ -s "$STATE/lan-unrecognised.last" ]
  run tailnet names
  [ "$output" = $'personal\nwork' ]
}

@test "ssh: a LAN IP behind a subnet router is proxied without TAILNET" {
  add_route work 10.20.30.0/24
  fake_ifconfig 192.0.2.5
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  in_repo "$repo" ssh 10.20.30.40
  [ "$output" = "RAN ssh: -o ProxyCommand=$TAILNET_BIN nc work %h %p 10.20.30.40" ]
  in_repo "$repo" ssh 10.99.0.1
  [ "$output" = "RAN ssh: 10.99.0.1" ]
}

@test "ssh/curl: on a known LAN the address runs direct" {
  add_route work 10.20.30.0/24
  fake_ifconfig 10.20.30.7
  fake_gateway 10.20.30.1 0:0:5e:0:53:1
  known_lan homelan 00:00:5E:00:53:01
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  in_repo "$repo" ssh 10.20.30.40
  [ "$output" = "RAN ssh: 10.20.30.40" ]
  in_repo "$repo" curl http://10.20.30.40/
  [ "$output" = "RAN curl: http://10.20.30.40/" ]
}

@test "ssh/curl: an unrecognised overlapping network goes through the tailnet, the app's own included" {
  add_route work 10.20.30.0/24
  fake_ifconfig 10.20.30.7
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  in_repo "$repo" ssh 10.20.30.40
  [ "$output" = "RAN ssh: -o ProxyCommand=$TAILNET_BIN nc work %h %p 10.20.30.40" ]
  add_route personal 10.20.30.0/24
  # work comes after personal in installed order, so personal answers first
  in_repo "$repo" curl http://10.20.30.40/
  [ "$output" = "RAN curl: --proxy socks5h://localhost:1055 http://10.20.30.40/" ]
}

@test "tailnet route: when the system daemon is off, every node is routed through its daemon" {
  : > "$TS_FIXTURES/system.json"
  run tailnet route homebox
  [ "$output" = personal ]
}

@test "tailnet status/system: report each daemon and the system tailnet" {
  run tailnet status
  [ "$status" -eq 0 ]
  [[ "$output" == *"personal:"* ]]
  [[ "$output" == *"port:       1055 (socks5h://localhost:1055, also http)"* ]]
  [[ "$output" == *"service:    running (pid 4242)"* ]]
  [[ "$output" == *"backend:    Running"* ]]
  [[ "$output" == *"tailnet:    work-net.ts.net"* ]]
  [[ "$output" == *"hostname:   testbox-work.work-net.ts.net."* ]]
  [[ "$output" == *"key expiry: 2030-01-01T00:00:00Z"* ]]
  rm "$STATE/work/tailscaled.sock"
  run tailnet status work
  [[ "$output" == *"socket:     MISSING"* ]]
  run tailnet system
  [ "$status" -eq 0 ]
  [[ "$output" == *"system: Running, tailnet personal-net.ts.net"* ]]
  [[ "$output" == *"personal-net     someone@example.com*"* ]]
}

# --- script: exposure ------------------------------------------------------

prefs() { # name ShieldsUp-value
  printf '{\n\t"RouteAll": true,\n\t"ShieldsUp": %s,\n\t"WantRunning": true\n}\n' "$2" > "$TS_FIXTURES/$1.prefs"
}
assert_incoming() { # name value
  mkdir -p "$HOME/.config/git"
  git config --file "$HOME/.config/git/config" "tailnet-daemon.$1.incoming" "$2"
}

@test "tailnet exposure --tsv: shields-up, open, and policy only with shields down" {
  prefs personal true
  prefs work false
  assert_incoming personal policy:22   # shields-up outranks the assertion
  run "$TAILNET_BIN" exposure --tsv
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'personal\tshields-up\t-\nwork\topen\t*')" ]
  assert_incoming work policy
  run "$TAILNET_BIN" exposure --tsv
  [ "$output" = "$(printf 'personal\tshields-up\t-\nwork\tpolicy\t-')" ]
  assert_incoming work policy:22,47602
  run "$TAILNET_BIN" exposure --tsv
  [ "$output" = "$(printf 'personal\tshields-up\t-\nwork\tpolicy\t22,47602')" ]
}

# tsv_is <rows> [<stderr>]: the two streams of `exposure --tsv`, each exactly.
tsv_is() {
  "$TAILNET_BIN" exposure --tsv > "$BATS_TEST_TMPDIR/out" 2> "$BATS_TEST_TMPDIR/err" || return 1
  [ "$(cat "$BATS_TEST_TMPDIR/out")" = "$1" ] && [ "$(cat "$BATS_TEST_TMPDIR/err")" = "${2-}" ] && return 0
  cat "$BATS_TEST_TMPDIR/out" "$BATS_TEST_TMPDIR/err"
  return 1
}

@test "tailnet exposure: a daemon that hangs or has no socket is down, which is closed" {
  : > "$TS_FIXTURES/work.hang"
  rm "$STATE/personal/tailscaled.sock"
  : > "$TS_LOG"
  SECONDS=0
  tsv_is "$(printf 'personal\tdown\t-\nwork\tdown\t-')"
  [ "$SECONDS" -lt 8 ]
  ! grep -q "personal/tailscaled.sock" "$TS_LOG" || false
  run "$TAILNET_BIN" exposure --port 8765
  [ "$status" -eq 0 ]
  [ "$output" = "closed (0 shields-up, 0 by asserted policy, 2 down)" ]
}

@test "tailnet exposure: a failing or unreadable debug prefs is open, even with policy asserted" {
  # personal: no prefs fixture, so the stub CLI fails. work: no ShieldsUp line.
  echo '{}' > "$TS_FIXTURES/work.prefs"
  assert_incoming personal policy
  assert_incoming work policy
  tsv_is "$(printf 'personal\topen\t*\nwork\topen\t*')" \
    "$(printf 'tailnet: personal: debug prefs failed, read as open\ntailnet: work: no ShieldsUp in debug prefs, read as open')"
  run "$TAILNET_BIN" exposure --port 8765
  [ "$status" -eq 1 ]
  [[ "$output" == *"open (2 tailnet daemon(s) admit port 8765)"* ]]
  [[ "$output" != *personal* && "$output" != *work* ]]
}

@test "tailnet exposure: a socket with no usable CLI is open" {
  # A tailscaled with no sibling, and the only tailscale a shim for the app:
  # cli refuses both, so no real CLI is reachable from here.
  mkdir "$BATS_TEST_TMPDIR/lonely"
  mv "$BIN/tailscaled" "$BATS_TEST_TMPDIR/lonely/"
  printf '#!/bin/sh\n# exec /Applications/Tailscale.app/Contents/MacOS/Tailscale\nexit 1\n' > "$BIN/tailscale"
  PATH="$BATS_TEST_TMPDIR/lonely:$PATH"
  tsv_is "$(printf 'personal\topen\t*\nwork\topen\t*')" \
    "$(printf 'tailnet: personal: no usable tailscale CLI, read as open\ntailnet: work: no usable tailscale CLI, read as open')"
}

@test "tailnet exposure: the assertion comes from ~/.config/git/config only, not ~/.gitconfig or a repo's" {
  prefs personal true
  prefs work false
  local repo
  repo=$(make_repo https://github.com/octo-work-org/repo.git)
  cd "$repo"
  git config tailnet-daemon.work.incoming policy
  unset GIT_CONFIG_GLOBAL   # so ~/.gitconfig is git's global file, as on a real machine
  git config --file "$HOME/.gitconfig" tailnet-daemon.work.incoming policy
  [ "$(git config --global --get tailnet-daemon.work.incoming)" = policy ]
  tsv_is "$(printf 'personal\tshields-up\t-\nwork\topen\t*')"
  assert_incoming work policy
  tsv_is "$(printf 'personal\tshields-up\t-\nwork\tpolicy\t-')"
  # XDG_CONFIG_HOME moves the file.
  export XDG_CONFIG_HOME="$BATS_TEST_TMPDIR/xdg"
  tsv_is "$(printf 'personal\tshields-up\t-\nwork\topen\t*')"
  mkdir -p "$XDG_CONFIG_HOME/git"
  git config --file "$XDG_CONFIG_HOME/git/config" tailnet-daemon.work.incoming policy
  tsv_is "$(printf 'personal\tshields-up\t-\nwork\tpolicy\t-')"
}

@test "tailnet exposure --port: shields down and nothing asserted admits it, and names no tailnet" {
  prefs personal true
  prefs work false
  run "$TAILNET_BIN" exposure --port 8765
  [ "$status" -eq 1 ]
  [ "$output" = "open (1 tailnet daemon(s) admit port 8765)" ]
}

@test "tailnet exposure --port: policy:<ports> closes the others and admits the listed ones" {
  prefs personal true
  prefs work false
  assert_incoming work policy:47602
  run "$TAILNET_BIN" exposure --port 8765
  [ "$status" -eq 0 ]
  [ "$output" = "closed (1 shields-up, 1 by asserted policy, 0 down)" ]
  run "$TAILNET_BIN" exposure --port 47602
  [ "$status" -eq 1 ]
  [ "$output" = "open (1 tailnet daemon(s) admit port 47602)" ]
}

@test "tailnet exposure: an assertion in any other form reads open, with one stderr line" {
  prefs personal true
  prefs work false
  local v
  for v in '' yes Policy policy: policy:ssh policy:22, policy:,22 policy:22,,23 policy:047602 'policy:22 23'; do
    assert_incoming work "$v"
    "$TAILNET_BIN" exposure --tsv > "$BATS_TEST_TMPDIR/out" 2> "$BATS_TEST_TMPDIR/err"
    [ "$(cat "$BATS_TEST_TMPDIR/out")" = "$(printf 'personal\tshields-up\t-\nwork\topen\t*')" ] || { echo "value: $v"; false; }
    [ "$(cat "$BATS_TEST_TMPDIR/err")" = "tailnet: work: its incoming assertion is not policy or policy:<port>[,<port>...], read as open" ] || { echo "value: $v"; false; }
  done
  run "$TAILNET_BIN" exposure --port 8765
  [ "$status" -eq 1 ]
  [[ "$output" != *work* ]]
}

@test "tailnet exposure: the table, no daemons, and bad usage" {
  prefs personal true
  prefs work false
  run "$TAILNET_BIN" exposure
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "personal  shields-up  -" ]
  [ "${lines[1]}" = "work      open        *" ]
  local args
  for args in --port '--port x' '--port 08765' '--tsv extra' --nope; do
    run "$TAILNET_BIN" exposure $args
    [ "$status" -eq 2 ] || { echo "args: $args"; false; }
  done
  rm -r "$STATE/personal" "$STATE/work"
  run "$TAILNET_BIN" exposure --port 8765
  [ "$status" -eq 0 ]
  [ "$output" = "closed (no daemons installed by tailnet)" ]
  run "$TAILNET_BIN" exposure --tsv
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run "$TAILNET_BIN" exposure
  [ "$output" = "tailnet: nothing installed (tailnet install <name>)" ]
}

@test "tailnet nc: execs the daemon CLI's nc on that socket" {
  run tailnet nc work workbox 22
  [ "$status" -eq 0 ]
  [ "$output" = "NC: --socket=$STATE/work/tailscaled.sock nc workbox 22" ]
}

# --- script: mounts --------------------------------------------------------

@test "tailnet mount: rclone nfsmount over the tailnet's ssh transit (macOS)" {
  make_rclone_stub
  run tailnet mount workdata
  [ "$status" -eq 0 ]
  [[ "$output" == "tailnet: workdata mounted — sftp://tester@workbox/srv/data via work on $STATE/mnt/workdata (log: $STATE/mnt/workdata.log)" ]]
  # argv, one per line: subcommand, remote, mountpoint, and the ssh transit
  # command as a single word with the ProxyCommand quoted inside it.
  grep -qxF "nfsmount" "$RCLONE_LOG"
  grep -qxF ":sftp:/srv/data" "$RCLONE_LOG"
  grep -qxF "$STATE/mnt/workdata" "$RCLONE_LOG"
  grep -qxF -- "--daemon" "$RCLONE_LOG"
  grep -qxF -- "--log-file" "$RCLONE_LOG"
  grep -qxF "$STATE/mnt/workdata.log" "$RCLONE_LOG"
  grep -qxF -- "--sftp-ssh" "$RCLONE_LOG"
  grep -qxF "ssh -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new -o \"ProxyCommand=$TAILNET_BIN nc work %h %p\" tester@workbox" "$RCLONE_LOG"
  grep -qxF -- "--vfs-cache-mode" "$RCLONE_LOG"
  grep -qxF "writes" "$RCLONE_LOG"
  # The mountpoint exists and the mnt tree is private to the user.
  [ -d "$STATE/mnt/workdata" ]
  [[ $(ls -ld "$STATE/mnt") == drwx------* ]]
}

@test "tailnet mount: no user key -> no user@ prefix; mountpoint key honoured" {
  make_rclone_stub
  run tailnet mount baredata
  [ "$status" -eq 0 ]
  grep -qxF "ssh -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new -o \"ProxyCommand=$TAILNET_BIN nc work %h %p\" workbox" "$RCLONE_LOG"
  git config --file "$GIT_CONFIG_GLOBAL" tailnet-mount.baredata.mountpoint "$BATS_TEST_TMPDIR/elsewhere"
  run tailnet mount baredata
  [ "$status" -eq 0 ]
  grep -qxF "$BATS_TEST_TMPDIR/elsewhere" "$RCLONE_LOG"
  [ -d "$BATS_TEST_TMPDIR/elsewhere" ]
  # The log still lands in the state tree, not next to a foreign mountpoint.
  grep -qxF "$STATE/mnt/baredata.log" "$RCLONE_LOG"
}

@test "tailnet mount: Linux uses rclone mount (FUSE), same transit" {
  make_rclone_stub
  FAKE_OS=Linux run tailnet mount workdata
  [ "$status" -eq 0 ]
  grep -qxF "mount" "$RCLONE_LOG"
  ! grep -qxF "nfsmount" "$RCLONE_LOG" || { echo "rclone nfsmount was used"; false; }
  grep -qxF ":sftp:/srv/data" "$RCLONE_LOG"
}

@test "tailnet mount: rclone-args config and extra argv are appended" {
  make_rclone_stub
  git config --file "$GIT_CONFIG_GLOBAL" tailnet-mount.workdata.rclone-args "--vfs-cache-max-size 5G"
  run tailnet mount workdata --read-only
  [ "$status" -eq 0 ]
  grep -qxF -- "--vfs-cache-max-size" "$RCLONE_LOG"
  grep -qxF "5G" "$RCLONE_LOG"
  grep -qxF -- "--read-only" "$RCLONE_LOG"
}

@test "tailnet mount: already mounted is a cheap no-op" {
  make_rclone_stub
  FAKE_MOUNTED="$STATE/mnt/workdata" run tailnet mount workdata
  [ "$status" -eq 0 ]
  [ "$output" = "tailnet: workdata already mounted on $STATE/mnt/workdata" ]
  [ ! -s "$RCLONE_LOG" ]
}

@test "tailnet mount: fails loud with remediation at every missing piece" {
  # No such mount configured.
  run tailnet mount nosuch
  [ "$status" -eq 1 ]
  [[ "$output" == *"no mount 'nosuch' configured — add [tailnet-mount \"nosuch\"]"* ]]
  # Spec missing a required key.
  git config --file "$GIT_CONFIG_GLOBAL" tailnet-mount.broken.tailnet work
  run tailnet mount broken
  [ "$status" -eq 1 ]
  [[ "$output" == *"tailnet-mount.broken.host is not set"* ]]
  # rclone not installed (no stub was made; the host machine may have a real
  # rclone, so this runs on a PATH of just the stub dir and the system dirs).
  PATH="$BIN:/usr/bin:/bin" run tailnet mount workdata
  [ "$status" -eq 1 ]
  [[ "$output" == *"rclone not found — brew install rclone"* ]]
  make_rclone_stub
  # The spec names a tailnet that was never installed.
  git config --file "$GIT_CONFIG_GLOBAL" tailnet-mount.workdata.tailnet never-installed
  run tailnet mount workdata
  [ "$status" -eq 1 ]
  [[ "$output" == *"not installed (run: tailnet install never-installed)"* ]]
  git config --file "$GIT_CONFIG_GLOBAL" tailnet-mount.workdata.tailnet work
  # Daemon down: socket missing.
  rm "$STATE/work/tailscaled.sock"
  run tailnet mount workdata
  [ "$status" -eq 1 ]
  [[ "$output" == *"daemon for 'work' is not running"* ]]
  make_socket work
  # rclone itself failing, and "succeeding" without the mount appearing.
  FAKE_RCLONE_RC=1 run tailnet mount workdata
  [ "$status" -eq 1 ]
  [[ "$output" == *"rclone nfsmount failed — see $STATE/mnt/workdata.log"* ]]
  FAKE_RCLONE_RC=0 run tailnet mount workdata
  [ "$status" -eq 1 ]
  [[ "$output" == *"mount 'workdata' did not come up — see $STATE/mnt/workdata.log"* ]]
}

@test "tailnet umount: detaches per-OS and is a no-op when not mounted" {
  run tailnet umount workdata
  [ "$status" -eq 0 ]
  [ "$output" = "tailnet: workdata is not mounted" ]
  [ ! -s "$UMOUNT_LOG" ]
  FAKE_MOUNTED="$STATE/mnt/workdata" run tailnet umount workdata
  [ "$status" -eq 0 ]
  [ "$output" = "tailnet: workdata unmounted from $STATE/mnt/workdata" ]
  grep -qxF "umount $STATE/mnt/workdata" "$UMOUNT_LOG"
  : > "$UMOUNT_LOG"
  FAKE_OS=Linux FAKE_MOUNTED="$STATE/mnt/workdata" run tailnet umount workdata
  [ "$status" -eq 0 ]
  grep -qxF "fusermount3 -u $STATE/mnt/workdata" "$UMOUNT_LOG"
}

@test "tailnet mounts: lists every spec and its state" {
  run tailnet mounts
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "baredata: sftp://workbox/srv/bare via work on $STATE/mnt/baredata — not mounted" ]
  [ "${lines[1]}" = "workdata: sftp://tester@workbox/srv/data via work on $STATE/mnt/workdata — not mounted" ]
  FAKE_MOUNTED="$STATE/mnt/workdata" run tailnet mounts
  [ "${lines[1]}" = "workdata: sftp://tester@workbox/srv/data via work on $STATE/mnt/workdata — mounted" ]
  git config --file "$GIT_CONFIG_GLOBAL" --remove-section tailnet-mount.workdata
  git config --file "$GIT_CONFIG_GLOBAL" --remove-section tailnet-mount.baredata
  run tailnet mounts
  [ "$status" -eq 0 ]
  [[ "$output" == "tailnet: no mounts configured (tailnet-mount.<name>.* in machine-local git config"* ]]
}

# --- functions: cwd preference ---------------------------------------------

@test "dot_functions defines the tailnet helpers and wrappers" {
  run zsh -c "source '$DOTFUNCTIONS'; whence -w tailnet_for_cwd tailnet_route tailnet_hostish tailnet_ssh_host tailnet_scp_host tailnet_curl_host tailnet_for_cmd tailnet_exec ssh scp sftp curl tailnet-as tailnet-doctor defined_trace shell_trace"
  [ "$status" -eq 0 ]
  for f in tailnet_for_cwd tailnet_route tailnet_hostish tailnet_ssh_host tailnet_scp_host tailnet_curl_host tailnet_for_cmd tailnet_exec ssh scp sftp curl tailnet-as tailnet-doctor defined_trace shell_trace; do
    [[ "$output" == *"$f: function"* ]]
  done
}

@test "tailnet_for_cwd: work repo -> work, personal -> personal, repo pin outranks, unmapped -> nothing" {
  repo=$(make_repo 'git@github.com:octo-work-org/some-repo.git')
  in_repo "$repo" tailnet_for_cwd
  [ "$output" = work ]
  repo=$(make_repo 'https://github.com/octo-personal/some-repo.git')
  in_repo "$repo" tailnet_for_cwd
  [ "$output" = personal ]
  repo=$(make_repo 'git@github.com:octo-personal/side-project.git')
  in_repo "$repo" tailnet_for_cwd
  [ "$output" = work ]
  repo=$(make_repo 'git@github.com:someone-else/repo.git')
  in_repo "$repo" tailnet_for_cwd
  [ "$status" -eq 1 ]
  [ "$output" = "" ]
}

@test "tailnet_for_cwd: TAILNET takes an installed name or a mapped account, rejects the rest" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  in_repo "$repo" "TAILNET=work tailnet_for_cwd"
  [ "$output" = work ]
  in_repo "$repo" "TAILNET=work-account tailnet_for_cwd"
  [ "$output" = work ]
  in_repo "$repo" "TAILNET=newbie-account tailnet_for_cwd"
  [ "$status" -eq 1 ]
  [[ "$output" == *"TAILNET='newbie-account' is neither an installed tailnet nor a mapped account"* ]]
}

@test "tailnet_hostish: only shapes that can be a tailnet node" {
  run zsh -c "source '$DOTFUNCTIONS'; for h in workbox WorkBox box.work-net.ts.net 100.102.3.4 100.64.0.1 100.127.255.255 fd7a:115c:a1e0::1 10.0.0.1 172.16.0.1 192.168.1.1; do tailnet_hostish \$h && echo \"yes \$h\"; done; for h in github.com localhost 100.128.0.1 172.32.0.1 11.0.0.1 printer.local 2001:db8::1 ''; do tailnet_hostish \"\$h\" || echo \"no \$h\"; done"
  [ "$status" -eq 0 ]
  [ "$output" = $'yes workbox\nyes WorkBox\nyes box.work-net.ts.net\nyes 100.102.3.4\nyes 100.64.0.1\nyes 100.127.255.255\nyes fd7a:115c:a1e0::1\nyes 10.0.0.1\nyes 172.16.0.1\nyes 192.168.1.1\nno github.com\nno localhost\nno 100.128.0.1\nno 172.32.0.1\nno 11.0.0.1\nno printer.local\nno 2001:db8::1\nno ' ]
}

# --- functions: ssh / scp / sftp -------------------------------------------

@test "ssh: from a personal repo, a work host gets a ProxyCommand through the work daemon, args untouched" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  in_repo "$repo" ssh -p 2222 admin@workbox uptime --now
  [ "$status" -eq 0 ]
  [ "$output" = "RAN ssh: -o ProxyCommand=$TAILNET_BIN nc work %h %p -p 2222 admin@workbox uptime --now" ]
}

@test "ssh: a host on the tailnet the app is on runs direct" {
  repo=$(make_repo 'git@github.com:octo-work-org/some-repo.git')
  in_repo "$repo" ssh homebox
  [ "$output" = "RAN ssh: homebox" ]
}

@test "ssh: a name in both tailnets follows the cwd's preference" {
  repo=$(make_repo 'git@github.com:octo-work-org/some-repo.git')
  in_repo "$repo" ssh shared
  [ "$output" = "RAN ssh: -o ProxyCommand=$TAILNET_BIN nc work %h %p shared" ]
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  in_repo "$repo" ssh shared
  [ "$output" = "RAN ssh: shared" ]
  # Unmapped cwd: still reachable, installed order decides (personal first -> direct).
  in_repo "$BATS_TEST_TMPDIR" ssh shared
  [ "$output" = "RAN ssh: shared" ]
  in_repo "$BATS_TEST_TMPDIR" ssh workbox
  [ "$output" = "RAN ssh: -o ProxyCommand=$TAILNET_BIN nc work %h %p workbox" ]
}

@test "ssh: an existing ProxyJump/ProxyCommand, or arguments ssh cannot parse, are left alone" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  in_repo "$repo" ssh -J jumphost workbox
  [ "$output" = "RAN ssh: -J jumphost workbox" ]
  in_repo "$repo" ssh -o ProxyCommand=mything workbox
  [ "$output" = "RAN ssh: -o ProxyCommand=mything workbox" ]
  in_repo "$repo" ssh nohost.invalid
  [ "$output" = "RAN ssh: nohost.invalid" ]
  in_repo "$repo" ssh
  [ "$output" = "RAN ssh: " ]
}

@test "ssh: a public host costs no tailscale call at all" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  in_repo "$repo" ssh git@github.com
  [ "$output" = "RAN ssh: git@github.com" ]
  [ ! -s "$TS_LOG" ]
  in_repo "$repo" ssh localhost
  [ "$output" = "RAN ssh: localhost" ]
  [ ! -s "$TS_LOG" ]
}

@test "ssh: TAILNET forces a tailnet, node check skipped (subnet-router destinations)" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  in_repo "$repo" "TAILNET=work ssh 10.9.8.7"
  [ "$output" = "RAN ssh: -o ProxyCommand=$TAILNET_BIN nc work %h %p 10.9.8.7" ]
  in_repo "$repo" "TAILNET=personal ssh 10.9.8.7"
  [ "$output" = "RAN ssh: 10.9.8.7" ]
}

# --- open-as: auth URLs to the right browser profile ------------------------
# Some URLs are identical no matter which account they authenticate
# (Tailscale auth/check links), so the tool that knows whose they are tags
# them with an opaque #token (browser.tag.<alias> in git config) for the
# link router. The `open` stub records instead of opening.

@test "open-as: appends the pinned opaque token as a fragment and opens" {
  run open-as work https://device.oauth.example/activate
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  [ "$(cat "$OPEN_LOG")" = "https://device.oauth.example/activate#wk94fjq2x" ]
}

@test "open-as: an alias with no pin opens untagged and says so; bad usage errors out" {
  run open-as personal https://device.oauth.example/activate
  [ "$status" -eq 0 ]
  [[ "$output" == *"no browser.tag.personal pin"* ]]
  [ "$(cat "$OPEN_LOG")" = "https://device.oauth.example/activate" ]
  run open-as 'bad alias' https://x.example/
  [ "$status" -eq 2 ]
  run open-as lonely-alias
  [ "$status" -eq 2 ]
  # Neither error opened anything beyond the first (untagged) open.
  [ "$(wc -l < "$OPEN_LOG")" -eq 1 ]
}

@test "open-as: OPEN_AS_ALIAS supplies the alias so it can serve as \$BROWSER" {
  # The BROWSER convention runs `$BROWSER <url>` — one argument, no alias —
  # so a launcher that knows whose session it is sets the alias once.
  OPEN_AS_ALIAS=work run open-as https://claude.example/oauth/authorize?state=1
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  [ "$(cat "$OPEN_LOG")" = "https://claude.example/oauth/authorize?state=1#wk94fjq2x" ]
  # An explicit alias argument outranks the variable.
  : > "$OPEN_LOG"
  OPEN_AS_ALIAS=work run open-as personal https://x.example/
  [ "$(cat "$OPEN_LOG")" = "https://x.example/" ]
  # One argument and no variable is a usage error, not an untagged open.
  : > "$OPEN_LOG"
  OPEN_AS_ALIAS= run open-as https://x.example/
  [ "$status" -eq 2 ]
  [[ "$output" == *"OPEN_AS_ALIAS=<alias> open-as <url>"* ]]
  [ ! -s "$OPEN_LOG" ]
}

@test "open-as: a URL that already has a #fragment keeps it and goes untagged" {
  # `gh browse file:10` and docs #section links arrive through \$BROWSER with
  # their own anchor; a second '#' would break both the anchor and the
  # router's exact match, so the anchor wins.
  OPEN_AS_ALIAS=work run open-as 'https://github.example/o/r/blob/main/README.md?plain=1#L10'
  [ "$status" -eq 0 ]
  [[ "$output" == *"already has a #fragment; opening untagged"* ]]
  [ "$(cat "$OPEN_LOG")" = "https://github.example/o/r/blob/main/README.md?plain=1#L10" ]
}

@test "ssh: a Tailscale SSH check-mode URL on stderr is auto-opened, tagged for the tailnet's profile" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  FAKE_SSH_CHECK_URL=https://login.tailscale.com/a/def456 in_repo "$repo" ssh workbox hostname
  [ "$status" -eq 0 ]
  [[ "$output" == *"RAN ssh: -o ProxyCommand=$TAILNET_BIN nc work %h %p workbox hostname"* ]]
  [[ "$output" == *"additional check"* ]]
  # The watcher is disowned and polls once a second: wait for it.
  for _ in $(seq 50); do [ -s "$OPEN_LOG" ] && break; sleep 0.2; done
  [ "$(cat "$OPEN_LOG")" = "https://login.tailscale.com/a/def456#wk94fjq2x" ]
}

@test "ssh: the check watcher failing to set up never blocks the command" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  TMPDIR=/nonexistent-tailnet-test in_repo "$repo" ssh workbox hostname
  [ "$status" -eq 0 ]
  [ "$output" = "RAN ssh: -o ProxyCommand=$TAILNET_BIN nc work %h %p workbox hostname" ]
  [ ! -s "$OPEN_LOG" ]
}

@test "tailnet up: an auth URL in the output is auto-opened, tagged; output and status untouched" {
  FAKE_UP_URL=https://login.tailscale.com/a/ghi789 run tailnet up work
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "UP: --socket=$STATE/work/tailscaled.sock up --hostname=testbox-work --accept-routes" ]
  [[ "$output" == *"To authenticate, visit:"* ]]
  # The watcher is disowned and polls once a second: wait for it.
  for _ in $(seq 50); do [ -s "$OPEN_LOG" ] && break; sleep 0.2; done
  [ "$(cat "$OPEN_LOG")" = "https://login.tailscale.com/a/ghi789#wk94fjq2x" ]
}

@test "scp/sftp: the remote operand is found (user@host:path, -P, URLs); local colons are not remote" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  in_repo "$repo" scp -P 2222 ./file.txt admin@workbox:/tmp/
  [ "$output" = "RAN scp: -o ProxyCommand=$TAILNET_BIN nc work %h %p -P 2222 ./file.txt admin@workbox:/tmp/" ]
  in_repo "$repo" scp -r workbox:src ./dst
  [ "$output" = "RAN scp: -o ProxyCommand=$TAILNET_BIN nc work %h %p -r workbox:src ./dst" ]
  in_repo "$repo" scp scp://workbox:2222/etc/hosts .
  [ "$output" = "RAN scp: -o ProxyCommand=$TAILNET_BIN nc work %h %p scp://workbox:2222/etc/hosts ." ]
  in_repo "$repo" scp ./a:b ./c
  [ "$output" = "RAN scp: ./a:b ./c" ]
  in_repo "$repo" scp -o User=x homebox:f .
  [ "$output" = "RAN scp: -o User=x homebox:f ." ]
  in_repo "$repo" sftp -P 2222 workbox
  [ "$output" = "RAN sftp: -o ProxyCommand=$TAILNET_BIN nc work %h %p -P 2222 workbox" ]
  in_repo "$repo" sftp admin@workbox:/srv
  [ "$output" = "RAN sftp: -o ProxyCommand=$TAILNET_BIN nc work %h %p admin@workbox:/srv" ]
}

# --- functions: curl -------------------------------------------------------

@test "curl: a work URL gets --proxy socks5h on the work port; personal and public URLs run direct" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  in_repo "$repo" curl -sS -H "'Accept: application/json'" http://workbox:8080/api/x
  [ "$output" = "RAN curl: --proxy socks5h://localhost:1056 -sS -H Accept: application/json http://workbox:8080/api/x" ]
  in_repo "$repo" curl https://WorkBox.work-net.ts.net/
  [ "$output" = "RAN curl: --proxy socks5h://localhost:1056 https://WorkBox.work-net.ts.net/" ]
  in_repo "$repo" curl http://admin@workbox/
  [ "$output" = "RAN curl: --proxy socks5h://localhost:1056 http://admin@workbox/" ]
  in_repo "$repo" curl workbox:9000/health
  [ "$output" = "RAN curl: --proxy socks5h://localhost:1056 workbox:9000/health" ]
  in_repo "$repo" curl http://homebox/
  [ "$output" = "RAN curl: http://homebox/" ]
  : > "$TS_LOG"
  in_repo "$repo" curl -sSL https://api.github.com/user
  [ "$output" = "RAN curl: -sSL https://api.github.com/user" ]
  [ ! -s "$TS_LOG" ]
  in_repo "$repo" curl localhost:3000
  [ "$output" = "RAN curl: localhost:3000" ]
  [ ! -s "$TS_LOG" ]
}

@test "curl: the user's own proxy (flag or environment) wins" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  in_repo "$repo" curl -x http://other:3128 http://workbox/
  [ "$output" = "RAN curl: -x http://other:3128 http://workbox/" ]
  in_repo "$repo" curl --noproxy "'*'" http://workbox/
  [ "$output" = "RAN curl: --noproxy * http://workbox/" ]
  in_repo "$repo" "ALL_PROXY=socks5h://localhost:9 curl http://workbox/"
  [ "$output" = "RAN curl: http://workbox/" ]
  [ ! -s "$TS_LOG" ]
}

@test "tailnet_curl_host: skips the value of an option that takes one, and reads --url's" {
  run zsh -c "source '$DOTFUNCTIONS'; tailnet_curl_host -H 'Referer: http://nas.example/' https://public.example/x"
  [ "$output" = "public.example" ]
  run zsh -c "source '$DOTFUNCTIONS'; tailnet_curl_host -d 'next=https://public.example/' http://node.example/"
  [ "$output" = "node.example" ]
  run zsh -c "source '$DOTFUNCTIONS'; tailnet_curl_host --url http://node.example/x"
  [ "$output" = "node.example" ]
  run zsh -c "source '$DOTFUNCTIONS'; tailnet_curl_host -X POST -o out.txt -u user:pw --json '{\"u\":\"http://nas.example/\"}' http://node.example/"
  [ "$output" = "node.example" ]
}

@test "tailnet_curl_host: an address given to --interface or --resolve is not the destination" {
  run zsh -c "source '$DOTFUNCTIONS'; tailnet_curl_host --interface 10.20.30.7 --resolve nas:80:10.20.30.8 --connect-to ::10.20.30.9: --dns-servers 10.20.30.10 --dns-interface 10.20.30.11 --dns-ipv4-addr 10.20.30.12 --haproxy-clientip 10.20.30.13 workbox"
  [ "$output" = "workbox" ]
}

# --- functions: tailnet-as / passthrough ------------------------------------

@test "tailnet-as: runs one command with TAILNET and the proxy environment set; unknown names error out" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  in_repo "$repo" "tailnet-as work sh -c 'echo T=\$TAILNET A=\$ALL_PROXY H=\$HTTPS_PROXY h=\$http_proxy N=\$NO_PROXY'"
  [ "$status" -eq 0 ]
  [ "$output" = "T=work A=socks5h://localhost:1056 H=socks5h://localhost:1056 h=socks5h://localhost:1056 N=localhost,127.0.0.1,::1" ]
  # The wrappers still apply inside, forced to that tailnet; the environment
  # does not leak out afterwards.
  in_repo "$repo" "tailnet-as work ssh 10.9.8.7; echo after=\${TAILNET-unset}"
  [ "$output" = $'RAN ssh: -o ProxyCommand='"$TAILNET_BIN"$' nc work %h %p 10.9.8.7\nafter=unset' ]
  # A mapped account name works too.
  in_repo "$repo" "tailnet-as work-account sh -c 'echo \$TAILNET'"
  [ "$output" = work ]
  in_repo "$repo" tailnet-as nonesuch true
  [ "$status" -eq 1 ]
  [[ "$output" == *"tailnet-as: unknown tailnet 'nonesuch'"* ]]
  [[ "$output" == *$'installed tailnets:\npersonal\nwork'* ]]
  in_repo "$repo" tailnet-as work
  [ "$status" -eq 1 ]
  [[ "$output" == *"usage: tailnet-as <name> <command> [args...]"* ]]
}

@test "wrappers: with nothing installed they are plain passthroughs and never call tailscale" {
  rm -rf "$STATE"
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  in_repo "$repo" ssh workbox
  [ "$output" = "RAN ssh: workbox" ]
  in_repo "$repo" curl http://workbox/
  [ "$output" = "RAN curl: http://workbox/" ]
  in_repo "$repo" scp workbox:x .
  [ "$output" = "RAN scp: workbox:x ." ]
  [ ! -s "$TS_LOG" ]
  # Same without the script on PATH.
  rm "$TAILNET_BIN"
  in_repo "$repo" ssh workbox
  [ "$output" = "RAN ssh: workbox" ]
}

# --- functions: option independence -------------------------------------------

@test "wrappers: behave the same under Claude Code's zsh options (no bare glob qualifiers, no extendedglob)" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  # The crash: with tailnets installed, tailnet_active's `*/port(N)` glob
  # aborted every wrapper under NO_BARE_GLOB_QUAL — a curl to loopback died
  # with "no matches found" and never ran.
  ZOPTS=$CLAUDE_CODE_OPTS in_repo "$repo" tailnet_active
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  ZOPTS=$CLAUDE_CODE_OPTS in_repo "$repo" curl -s http://127.0.0.1:8321/
  [ "$status" -eq 0 ]
  [ "$output" = "RAN curl: -s http://127.0.0.1:8321/" ]
  [ ! -s "$TS_LOG" ]
  # And routing still works there — the same verdicts as the default shell.
  ZOPTS=$CLAUDE_CODE_OPTS in_repo "$repo" ssh -p 2222 admin@workbox uptime
  [ "$output" = "RAN ssh: -o ProxyCommand=$TAILNET_BIN nc work %h %p -p 2222 admin@workbox uptime" ]
  ZOPTS=$CLAUDE_CODE_OPTS in_repo "$repo" ssh homebox
  [ "$output" = "RAN ssh: homebox" ]
  ZOPTS=$CLAUDE_CODE_OPTS in_repo "$repo" curl workbox:9000/health
  [ "$output" = "RAN curl: --proxy socks5h://localhost:1056 workbox:9000/health" ]
  ZOPTS=$CLAUDE_CODE_OPTS in_repo "$repo" scp -P 2222 ./file.txt admin@workbox:/tmp/
  [ "$output" = "RAN scp: -o ProxyCommand=$TAILNET_BIN nc work %h %p -P 2222 ./file.txt admin@workbox:/tmp/" ]
  ZOPTS=$CLAUDE_CODE_OPTS in_repo "$repo" sftp admin@workbox:/srv
  [ "$output" = "RAN sftp: -o ProxyCommand=$TAILNET_BIN nc work %h %p admin@workbox:/srv" ]
  ZOPTS=$CLAUDE_CODE_OPTS in_repo "$repo" "TAILNET=work ssh 10.9.8.7"
  [ "$output" = "RAN ssh: -o ProxyCommand=$TAILNET_BIN nc work %h %p 10.9.8.7" ]
  ZOPTS=$CLAUDE_CODE_OPTS in_repo "$repo" "tailnet-as work sh -c 'echo T=\$TAILNET A=\$ALL_PROXY'"
  [ "$output" = "T=work A=socks5h://localhost:1056" ]
  ZOPTS=$CLAUDE_CODE_OPTS in_repo "$repo" tailnet-doctor workbox
  [ "$status" -eq 0 ]
  [[ "$output" == *"route:   workbox -> via work (ProxyCommand=$TAILNET_BIN nc work %h %p; curl --proxy socks5h://localhost:1056)"* ]]
  ZOPTS=$CLAUDE_CODE_OPTS in_repo "$repo" tailnet_hostish 100.102.3.4
  [ "$status" -eq 0 ]
  ZOPTS=$CLAUDE_CODE_OPTS in_repo "$repo" tailnet_hostish github.com
  [ "$status" -eq 1 ]
}

# --- functions: fail open ------------------------------------------------------

# A function body that aborts the shell running it: NOMATCH on a glob that
# matches nothing — the exact failure mode of the original crash. Redefined
# over a helper, it stands in for "something unexpected broke in here".
CRASH='local d; for d in /nonexistent-tailnet-test/*/port; do :; done; print -ru2 -- "SHOULD NOT GET HERE"'

# What the stub for the command line $1 prints when it runs it untouched.
ran() { echo "RAN ${1%% *}: ${1#* }"; }

@test "wrappers: a destination whose shape cannot be a node runs direct before any state or daemon lookup" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  # tailnet_active is the state lookup; crashing it proves it is never
  # reached for these destinations. The real script/state are all present.
  for shell_opts in "" "$CLAUDE_CODE_OPTS"; do
    for cmd in "curl -s http://127.0.0.1:8321/" "curl localhost:3000" "curl -sSL https://api.github.com/user" \
               "curl http://203.0.113.5/" "ssh localhost" "ssh git@github.com" "ssh -p 22 admin@198.51.100.9" \
               "scp ./file.txt git@github.com:/srv/" "sftp user@example.org"; do
      : > "$TS_LOG"
      ZOPTS=$shell_opts in_repo "$repo" "tailnet_active() { $CRASH; }; $cmd"
      [ "$status" -eq 0 ]
      # Exact: no crash output either, since the crashing helper never ran.
      [ "$output" = "$(ran "$cmd")" ]
      [ ! -s "$TS_LOG" ]
    done
  done
}

@test "wrappers: any helper breaking degrades to running the command direct, never to blocking it" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  for helper in tailnet_state_root tailnet_installed tailnet_active tailnet_hostish tailnet_for_cwd \
                tailnet_route tailnet_ssh_host tailnet_scp_host tailnet_curl_host tailnet_for_cmd; do
    for shell_opts in "" "$CLAUDE_CODE_OPTS"; do
      # Non-node destinations: direct, and still no tailscale call.
      for cmd in "curl -s http://127.0.0.1:8321/" "ssh localhost" "curl https://api.github.com/user" "ssh git@github.com"; do
        : > "$TS_LOG"
        ZOPTS=$shell_opts in_repo "$repo" "$helper() { $CRASH; }; $cmd"
        [ "$status" -eq 0 ]
        # `run` merges stderr: the crash message may precede the run line.
        [[ "$output" == *"$(ran "$cmd")" ]]
        [ ! -s "$TS_LOG" ]
      done
      # A destination that would have been routed: the command still runs —
      # direct when a helper on its path broke, routed (without a
      # preference) when only tailnet_for_cwd did or the helper is not on
      # this command's path at all — never dead. Blocking is the one outcome
      # that must not happen.
      for cmd in "ssh workbox" "curl http://workbox:8080/" "scp ./f workbox:/tmp/" "sftp workbox"; do
        ZOPTS=$shell_opts in_repo "$repo" "$helper() { $CRASH; }; $cmd"
        [ "$status" -eq 0 ]
        [[ "$output" == *"RAN ${cmd%% *}: "*"${cmd#* }" ]]
      done
    done
  done
}

@test "wrappers: a misbehaving script (garbage verdict, failing proxy-url) means direct" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  # A verdict that names no installed tailnet is not acted on.
  cat > "$TAILNET_BIN" <<'STUB'
#!/bin/sh
case $1 in route) echo "oops: something went wrong";; *) exit 3;; esac
STUB
  in_repo "$repo" ssh workbox
  [ "$status" -eq 0 ]
  [ "$output" = "RAN ssh: workbox" ]
  in_repo "$repo" curl http://workbox/
  [ "$output" = "RAN curl: http://workbox/" ]
  # A good verdict whose proxy-url cannot be produced: curl runs direct.
  cat > "$TAILNET_BIN" <<'STUB'
#!/bin/sh
case $1 in route) echo work;; *) exit 3;; esac
STUB
  in_repo "$repo" curl http://workbox/
  [ "$status" -eq 0 ]
  [ "$output" = "RAN curl: http://workbox/" ]
  # The script exiting non-zero with no output: direct.
  printf '#!/bin/sh\nexit 7\n' > "$TAILNET_BIN"
  in_repo "$repo" ssh workbox
  [ "$output" = "RAN ssh: workbox" ]
  in_repo "$repo" curl workbox:9000/health
  [ "$output" = "RAN curl: workbox:9000/health" ]
}

# --- doctor ------------------------------------------------------------------

@test "tailnet-doctor: traces the machinery, the cwd's preference, and a host's route" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  in_repo "$repo" tailnet-doctor workbox
  [ "$status" -eq 0 ]
  [[ "$output" == *"wrapper: ssh: function / curl: function"* ]]
  [[ "$output" == *"defined: ok (14 helpers)"* ]]
  [[ "$output" == *"helpers: ok"* ]]
  [[ "$output" == *"script:  $TAILNET_BIN"* ]]
  [[ "$output" == *"binary:  $BIN/tailscaled"* ]]
  [[ "$output" == *"cli:     $BIN/tailscale"* ]]
  [[ "$output" == *"system: Running, tailnet personal-net.ts.net"* ]]
  [[ "$output" == *"state:   $STATE"* ]]
  [[ "$output" == *"  work:"* ]]
  [[ "$output" == *"account: personal-account"* ]]
  [[ "$output" == *"repo pin: <none>"* ]]
  [[ "$output" == *"mapping: tailnet.profile.personal-account = personal"* ]]
  [[ "$output" == *"env:     TAILNET=<unset>"* ]]
  [[ "$output" == *"wants:   personal first, then the other installed tailnets"* ]]
  [[ "$output" == *"route:   workbox -> via work (ProxyCommand=$TAILNET_BIN nc work %h %p; curl --proxy socks5h://localhost:1056)"* ]]
  in_repo "$repo" tailnet-doctor homebox
  [[ "$output" == *"route:   homebox -> direct (a node of the tailnet the app is on)"* ]]
  in_repo "$repo" tailnet-doctor github.com
  [[ "$output" == *"route:   github.com -> direct (shape cannot be a tailnet node; no daemon asked)"* ]]
  in_repo "$repo" tailnet-doctor nobody
  [[ "$output" == *"route:   nobody -> direct (a node of no installed tailnet)"* ]]
  # A dropped helper (Claude Code's shell snapshot has done this) is named
  # first, before any line that would silently misreport without it.
  in_repo "$repo" "unfunction tailnet_for_cmd; tailnet-doctor 2>/dev/null"
  [[ "$output" == *"defined: MISSING tailnet_for_cmd — a shell snapshot or partial source dropped them; source ~/.functions again"* ]]
  [[ "$output" == *"helpers: BROKEN — tailnet-doctor:"*"command not found: tailnet_for_cmd (the wrappers run every command direct until this is fixed)"* ]]
}

@test "tailnet-doctor: helpers: runs the real decision path and reports the first thing that breaks" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  # The wrappers fail open, so a crashed helper is silent there; the doctor
  # names it — in the default shell and under Claude Code's options.
  for shell_opts in "" "$CLAUDE_CODE_OPTS"; do
    ZOPTS=$shell_opts in_repo "$repo" "tailnet_ssh_host() { $CRASH; }; tailnet-doctor"
    [ "$status" -eq 0 ]
    [[ "$output" == *"helpers: BROKEN — tailnet_ssh_host: no matches found: /nonexistent-tailnet-test/*/port (the wrappers run every command direct until this is fixed)"* ]]
    ZOPTS=$shell_opts in_repo "$repo" "tailnet_curl_host() { $CRASH; }; tailnet-doctor"
    [ "$status" -eq 0 ]
    [[ "$output" == *"helpers: BROKEN — tailnet_curl_host: no matches found:"* ]]
  done
  # A crash in a helper the doctor itself later calls bare (tailnet_active)
  # kills a non-interactive shell mid-doctor — which is exactly why helpers:
  # is printed first: the diagnosis is on screen before that happens.
  in_repo "$repo" "tailnet_active() { $CRASH; }; tailnet-doctor"
  [[ "$output" == *"helpers: BROKEN — tailnet_active: no matches found:"* ]]
  # A verdict for a host no tailnet has means misrouting, the opposite of
  # direct — its own wording.
  cat > "$TAILNET_BIN" <<'STUB'
#!/bin/sh
case $1 in route) echo work;; names) printf 'personal\nwork\n';; *) exit 0;; esac
STUB
  in_repo "$repo" tailnet-doctor
  [ "$status" -eq 0 ]
  [[ "$output" == *"helpers: BROKEN — verdict 'work' for tailnet-doctor-probe, a host no tailnet has (the wrappers would proxy hosts that are nodes nowhere)"* ]]
  # Under tailnet-as, TAILNET is set: the probe must not read the forced
  # verdict as breakage.
  cp "$BATS_TEST_DIRNAME/../bin/executable_tailnet" "$TAILNET_BIN"
  in_repo "$repo" "TAILNET=work tailnet-doctor"
  [[ "$output" == *"helpers: ok"* ]]
  # No machinery at all: the decision path exits early, and that is fine.
  rm -rf "$STATE"
  in_repo "$repo" tailnet-doctor
  [[ "$output" == *"helpers: ok"* ]]
}

@test "tailnet-doctor: mapped but not installed, repo pin, forced TAILNET" {
  repo=$(make_repo 'git@github.com:octo-newbie/some-repo.git')
  in_repo "$repo" tailnet-doctor
  [[ "$output" == *"mapping: tailnet.profile.newbie-account = never-installed"* ]]
  [[ "$output" == *"wants:   never-installed — NOT INSTALLED — run: tailnet install never-installed && tailnet up never-installed"* ]]
  repo=$(make_repo 'git@github.com:octo-personal/side-project.git')
  in_repo "$repo" tailnet-doctor
  [[ "$output" == *"repo pin: tailnet.octo-personal/side-project.profile = work"* ]]
  [[ "$output" == *"wants:   work first, then the other installed tailnets"* ]]
  in_repo "$repo" "TAILNET=personal tailnet-doctor 10.9.8.7"
  [[ "$output" == *"wants:   personal (forced via TAILNET — node check skipped)"* ]]
  [[ "$output" == *"route:   10.9.8.7 -> direct (a node of the tailnet the app is on)"* ]]
  rm -rf "$STATE"
  in_repo "$repo" tailnet-doctor
  [[ "$output" == *"<no tailnet installed — tailnet install <name> && tailnet up <name>>"* ]]
}

@test "tailnet-doctor: a subnet route's verdict says which case it is" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  add_route work 10.20.30.0/24
  in_repo "$repo" tailnet-doctor 10.20.30.40
  [ "$status" -eq 0 ]
  [[ "$output" == *"route:   10.20.30.40 -> via work (ProxyCommand=$TAILNET_BIN nc work %h %p; curl --proxy socks5h://localhost:1056)"$'\n'"subnet:  10.20.30.0/24 on work: this machine is not on that subnet"* ]]
  fake_ifconfig 10.20.30.7
  in_repo "$repo" tailnet-doctor 10.20.30.40
  [[ "$output" == *"route:   10.20.30.40 -> via work ("*$'\n'"subnet:  10.20.30.0/24 on work: this network overlaps it and is not a known LAN, so work carries it (tailnet lan shows how to mark a known LAN)"* ]]
  fake_gateway 10.20.30.1 0:0:5e:0:53:1
  known_lan homelan 00:00:5e:00:53:01
  in_repo "$repo" tailnet-doctor 10.20.30.40
  [[ "$output" == *"route:   10.20.30.40 -> direct (on a known LAN)"$'\n'"subnet:  10.20.30.0/24 on work: this machine is on it (known LAN homelan)"* ]]
  # a route of the tailnet the app is on, this machine elsewhere: direct, with its reason
  rm -f "$BIN/ifconfig"; fake_ifconfig 192.0.2.5
  add_route personal 10.20.31.0/24
  in_repo "$repo" tailnet-doctor 10.20.31.1
  [[ "$output" == *"route:   10.20.31.1 -> direct (a subnet route of the tailnet the app is on)"$'\n'"subnet:  10.20.31.0/24 on personal: this machine is not on that subnet"* ]]
  # a node has no reason line
  in_repo "$repo" tailnet-doctor homebox
  [[ "$output" == *"route:   homebox -> direct (a node of the tailnet the app is on)"* ]]
  [[ "$output" != *"subnet:  "* ]]
}

@test "tailnet-doctor: the lan block appears with a known LAN or a tally, and not otherwise" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  in_repo "$repo" tailnet-doctor
  [[ "$output" != *"lan:"* ]]
  known_lan homelan 00:00:5e:00:53:01
  fake_gateway 10.20.30.1 0:0:5e:0:53:1
  in_repo "$repo" tailnet-doctor
  [[ "$output" == *"lan:"$'\n'"  gateway: 10.20.30.1 at 00:00:5e:00:53:01 — known LAN homelan"$'\n'"  known:   homelan = 00:00:5e:00:53:01"$'\n'*"  tally:   0"$'\n'"cwd:"* ]]
  git config --file "$GIT_CONFIG_GLOBAL" --unset-all tailnet-lan.homelan.gateway
  in_repo "$repo" tailnet-doctor
  [[ "$output" != *"lan:"* ]]
  printf x > "$STATE/lan-unrecognised.count"
  in_repo "$repo" tailnet-doctor
  [[ "$output" == *"lan:"$'\n'"  gateway:"* ]]
  [[ "$output" == *"  tally:   1"$'\n'"cwd:"* ]]
}

@test "tailnet-doctor: reports rclone and the mounts when any are configured" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  # rclone missing: named with its remediation, mounts still listed. The
  # host machine may have a real rclone, so these run on a PATH of just the
  # stub dir and the system dirs.
  in_repo "$repo" "PATH=$BIN:/usr/bin:/bin; tailnet-doctor"
  [ "$status" -eq 0 ]
  [[ "$output" == *"rclone:  NOT FOUND — brew install rclone (tailnet mount needs it)"* ]]
  [[ "$output" == *"mounts:"$'\n'"  baredata: sftp://workbox/srv/bare via work on $STATE/mnt/baredata — not mounted"* ]]
  [[ "$output" == *"  workdata: sftp://tester@workbox/srv/data via work on $STATE/mnt/workdata — not mounted"* ]]
  # rclone present: its path, like the binary: line.
  make_rclone_stub
  in_repo "$repo" "PATH=$BIN:/usr/bin:/bin; tailnet-doctor"
  [[ "$output" == *"rclone:  $BIN/rclone"* ]]
  # No mounts configured anywhere: neither line appears.
  git config --file "$GIT_CONFIG_GLOBAL" --remove-section tailnet-mount.workdata
  git config --file "$GIT_CONFIG_GLOBAL" --remove-section tailnet-mount.baredata
  in_repo "$repo" tailnet-doctor
  [[ "$output" != *"rclone:"* ]]
  [[ "$output" != *"mounts:"* ]]
}

@test "doctor: runs the tailnet doctor after the others" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  in_repo "$repo" doctor
  [ "$status" -eq 0 ]
  [[ "$output" == *"== wrangler-doctor"*"== tailnet-doctor"*"wants:   personal first"* ]]
}

@test "doctor: opens with the calling shell's version and pattern options, read before any emulate" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  ver=$(zsh -c 'print -r -- $ZSH_VERSION')
  # A plain non-interactive zsh with no rc files: nothing off default.
  in_repo "$repo" doctor
  [ "$status" -eq 0 ]
  [[ "$output" == "shell:   zsh $ver, options: none"$'\n'* ]]
  # Claude Code's Bash tool: its marker and its option set, in setopt's order.
  ZOPTS=$CLAUDE_CODE_OPTS in_repo "$repo" "CLAUDECODE=1 doctor"
  [ "$status" -eq 0 ]
  [[ "$output" == "shell:   zsh $ver, under Claude Code, options: nobareglobqual nocaseglob globstarshort (the tailnet wrappers reset these with emulate -L zsh)"$'\n'* ]]
  # The marker alone, options alone.
  in_repo "$repo" "CLAUDECODE=1 doctor"
  [[ "$output" == "shell:   zsh $ver, under Claude Code, options: none"$'\n'* ]]
  ZOPTS="extendedglob nomatch" in_repo "$repo" doctor
  [[ "$output" == "shell:   zsh $ver, options: extendedglob (the tailnet wrappers reset these with emulate -L zsh)"$'\n'* ]]
  # The line comes from the caller's options even though the doctors that
  # follow emulate their own: the tailnet doctor still works underneath.
  ZOPTS=$CLAUDE_CODE_OPTS in_repo "$repo" doctor
  [[ "$output" == *"== tailnet-doctor"*"helpers: ok"* ]]
}
