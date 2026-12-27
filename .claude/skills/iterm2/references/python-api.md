# Python API

The supported scripting interface, and the one to reach for in new work.
Docs: <https://iterm2.com/python-api/> and
<https://iterm2.com/documentation-scripting-fundamentals.html>.
Auth model: <https://iterm2.com/python-api-auth.html>.

## Shape of a script

```python
#!/usr/bin/env python3
import iterm2

async def main(connection):
    app = await iterm2.async_get_app(connection)
    window = app.current_terminal_window
    if window is not None:
        await window.async_create_tab()

iterm2.run_until_complete(main)
```

`run_until_complete(main)` returns when `main` does. `run_forever(main)` never
returns and is what a daemon, an RPC, a title provider or a status-bar
component needs. Both take `retry=False, debug=False`.

Naming convention: **every coroutine is named `async_*`**. Forgetting `await`
does not raise — you get a warning in the Script Console (Scripts > Manage >
Console) and a coroutine object where you wanted a value.

## The package and the runtime

`iterm2` is on PyPI. It is built on **protobuf and websockets**; the wire
format is `proto/api.proto` in the GitHub repo.

Two dependency facts worth knowing before pinning anything: the package
declares `protobuf` and `websockets` **unpinned**, and sets no
`requires_python`. So a fresh `pip install iterm2` resolves whatever those two
projects released most recently, and nothing stops it installing under a
Python it was never tested on. In a script you intend to keep, pin all three
yourself.

iTerm2 also ships its own runtime, `iterm2env`, and two script flavours:

| Flavour | Interpreter |
| --- | --- |
| Basic | `~/Library/ApplicationSupport/iTerm2/iterm2env/versions/*/bin/python3` |
| Full Environment | `~/Library/ApplicationSupport/iTerm2/Scripts/YourScript/iterm2env/versions/*/bin/python3` |

`ApplicationSupport` with no space is a symlink iTerm2 creates, because shell
scripts cannot have spaces in their interpreter paths. A basic script is run
as `<basic interpreter> YourScript.py`.

The Scripts menu lists, from `~/Library/Application Support/iTerm2/Scripts`:
any `.py` file (basic), any folder containing an `iterm2env` folder (full
environment), and AppleScript files. Update the runtime from Scripts > Manage
> Check for updated runtime.

Two gotchas the docs call out: **unset `PYTHONPATH`** before running a script,
and a Homebrew `pip3 install iterm2` is an explicitly sanctioned alternative
to the bundled runtime. For a one-off from a terminal, `uv run --no-project
--with iterm2 python -` works with no runtime installed at all.

`iterm2env` is still the runtime's name in 3.7.6; the directory itself only
appears once the runtime has been installed (Scripts > Manage > Install
Python Runtime), so its absence under `~/Library/Application Support/iTerm2/`
means "never installed", not "broken install". Anything that probes for it
must check *before* talking to iTerm2, or iTerm2 offers to download it in a
dialog.

**3.7 can provision scripts with uv instead.** Advanced setting *Use uv to
provision the Python runtime for API scripts?* (key `pythonRuntimeUsesUV`,
off by default): "iTerm2 uses uv to download Python and build per-script
environments instead of the bundled Python runtime. Scripts already
provisioned continue to run regardless of this setting; it only affects
creating, importing, and migrating scripts." uv itself is downloaded from a
signed manifest at `https://iterm2.com/downloads/uv/manifest.json`, and
`CheckForUpdatedUv` in the prefs records the last check. 3.7 also stopped
needing Rosetta for scripts (Intel-only runtimes are replaced by Apple
Silicon builds), and the Script Console keeps only the 200 most recent
finished scripts and connections — `it2` connects once per command.

## Enabling it, and the auth model

Settings > General > Magic > **Enable Python API**. The backing plist key is
`EnableAPIServer` (`defaults write com.googlecode.iterm2 EnableAPIServer -bool true`) —
present in the binary, and **documented nowhere on iterm2.com**, not even on
its hidden-settings page. Treat it as reverse-engineered.

How access is granted, from the 3.4+ page:

- Disabled by default; nothing can use the API in that state.
- Enabled, iTerm2 listens on a **unix domain socket**. Any local program may
  open it, so a connection must authenticate.
- A **cookie is a 128-bit random number**. When iTerm2 launches a script
  itself, it sets `ITERM2_COOKIE` in the environment; the script passes it
  back on connect (header `x-iterm2-cookie`). `ITERM2_KEY` accompanies it.
- An outside program must **request a cookie through AppleScript**
  (`request cookie`, see `references/applescript.md`). That is deliberate: it
  routes the request through macOS's Automation permission.
- Administrator escape hatch, "Allow all apps to connect": a file at
  `$HOME/Library/Application Support/iTerm2/disable-automation-auth` that must
  be **owned by root**, whose contents are the hex-encoded absolute path of
  the file itself followed by the magic string
  `61DF88DC-3423-4823-B725-22570E01C027`. The root ownership and the embedded
  path exist to stop a non-administrator creating a hard link to it. If your
  home directory moves or the file changes, the API is disabled and you
  re-enable it in Settings.

**3.7.10: `it2` can ride on an earlier approval.** Once a program has been
allowed to request a cookie, iTerm2 accepts `it2` run by it without one: the
binary logs "Accepting it2 without a cookie because the program that ran it got
one with an Apple Event" and names the reason "it2, run by a program that has
already been allowed to request an API cookie". The release notes give the
effect: a program that runs `it2` again and again, such as Claude Code from its
hooks, sends one Apple Event instead of one per call. So an approval covers
more than the one connection it was asked for. How long a grant lasts was not
read. 3.7.10 also fixes `it2` failing after another client had used an
`ITERM2_COOKIE` it inherited (it now asks for a fresh one), and the API server
no longer stops accepting connections for good when iTerm2 runs out of file
descriptors (release notes).

All five of `ITERM2_COOKIE`, `ITERM2_KEY`, `x-iterm2-cookie`,
`disable-automation-auth` and that magic string are in the 3.6.11 and 3.7.6
binaries.

**The client library makes that request for you.** With no `ITERM2_COOKIE`
in the environment, `iterm2/auth.py` (package 2.30) runs `osascript` with
`request cookie and key for app named "<script>"` — which is why a script
started from a terminal just works. It is still AppleScript underneath, so
the caller's Automation grant still applies. It honours `IT2_APP_PATH` to pick
one iTerm2 when several builds run (3.7 can set that variable in new
sessions, an advanced setting off by default) and `IT2_SUITE` for the
`disable-automation-auth` check. 3.7 also lets a cookie be **reusable**
(`request cookie reusable true`, see `references/applescript.md`).

**Several instances (3.7).** iTerm2 can run as more than one instance, each
launched with `-suite com.iterm2.<id>` and given its own application-support
directory. The API server takes an advisory lock on its socket directory, so a
second instance sharing one refuses to start its API server, and a script
launched from an instance's Scripts menu connects to that instance.

**Superseded, but still linked from the current page**: the GitLab wiki
describing iTerm2 3.3 says the API listens on **TCP port 1912** on 127.0.0.1.
That was replaced by the unix socket in 3.4.0. If you find port 1912 in a
guide, the guide is at least two majors old. The wiki does still carry the one
useful thing the 3.4 page dropped: grants may be one-time or persistent, and
persistent grants expire after thirty days.

Failure signatures worth recognising: a script dying immediately with a **401**
means permission denied — check Settings > General > Magic > Permissions. An
unregistered title provider renders as `…`; a broken status-bar component
renders as a ladybug.

## AutoLaunch

Put a script in `~/Library/Application Support/iTerm2/Scripts/AutoLaunch/` and
iTerm2 runs it at startup. AppleScript's equivalent is the single file
`Scripts/AutoLaunch.scpt`.

A newly added AutoLaunch script **does not start until iTerm2 restarts**, but
you can run it immediately from the Scripts menu.

**A script iTerm2 launches this way needs no Automation (TCC) grant** —
measured on this machine, see `references/applescript.md` for the method. The
cookie is injected, self-automation is implicitly allowed, and no TCC row is
created for either a read or a write.

Startup ordering matters here: iTerm2 opens one window of its own at every
launch (see `references/preferences.md`), so an AutoLaunch script that builds
a layout usually wants `OpenNoWindowsAtStartup` set, or it races the app.

## RPCs, hooks, monitors

```python
@iterm2.RPC
async def clear_session(session_id=iterm2.Reference("id")):
    ...
await clear_session.async_register(connection)
```

- Registered RPCs live in **one global namespace**, identified by the function
  name plus the *set* of argument names, order-insensitive. Name collisions
  are silent and confusing.
- `iterm2.Reference("id")` injects a variable. If the variable is undefined
  the call is simply not made; `Reference("id?")` passes `None` instead.
- **If a session does not have keyboard focus, no `session.` variables are
  available.**
- Invocation syntax is not Python: `my_func(session: id, nickname: "Joe")`.
  Bind it from Settings > Keys (action *Invoke Script Function*) or from a
  trigger. Calls compose and independent ones may run concurrently.
- **Default timeout is five seconds** — iTerm2 stops waiting, the function
  keeps running. Pass `timeout=` to `async_register`.

Two hooks, both daemons, both therefore in `AutoLaunch/`:

- `@iterm2.TitleProviderRPC`, registered with `display_name=` and
  `unique_identifier=`. Selected in Settings > Profiles > General > Title. It
  re-runs once on attach and thereafter only when a variable named by an
  `iterm2.Reference` default changes — to force a redraw you must change a
  `user.*` variable.
- `iterm2.StatusBarComponent(...)` plus `@iterm2.StatusBarRPC`. Selected in
  Settings > Profiles > Session > Configure Status Bar.

Monitors, used as async context managers: `FocusMonitor`, `KeystrokeMonitor`,
`KeystrokeFilter`, `LayoutChangeMonitor`, `NewSessionMonitor`, `PromptMonitor`,
`ScreenStreamer`, `SessionTerminationMonitor`, `VariableMonitor`,
`CustomControlSequenceMonitor`, and `Transaction`.

Two sharp edges: a custom control sequence **stays registered after `main`
returns**, and running several monitors at once needs each wrapped in its own
`asyncio.create_task` — otherwise control never leaves the first one. And
always catch exceptions inside an async task; Python swallows them silently.

## Main menu items

`iterm2.MainMenu.async_select_menu_item(connection, identifier)` clicks a menu
item, and `async_get_menu_item_state` reads its check mark first — needed
because selecting a toggle flips it. The identifier is the item's title, or
`Parent.Title` where titles repeat: `Show Toolbelt`, `Toolbelt.Session
Status`, `Floating Panes.Dock Floating Pane`. This is the scriptable route to
anything with a menu item and no API of its own, such as the toolbelt: no
`it2` subcommand and no AppleScript command opens it. Measured on 3.7.6: both
calls work from a script run in a Claude Code Bash tool inside iTerm2.

## New in 3.7

From the 3.7.0–3.7.6 release notes (the package documents them; the app
binary has nothing to check, so they are not in the manifest):

- `App.async_apply_layout` reshapes one or more tabs atomically: swap panes,
  rearrange the split tree, move sessions across tabs and windows.
- Sessions can be moved to new tabs or windows, and URLs loaded in browser
  sessions (the Open URL call gained a per-domain allowlist).
- `GetPromptResponse.excluded_subranges` lists cells inside a command that
  the shell marked as non-input with `OSC 133;A;k=s|c|r` (PS2 prefixes, right
  prompts). Always empty on `PromptMonitor.PROMPT` notifications.
- `CellStyle.url` is populated for OSC 8 hyperlinks (3.7.3).
- The API server bounds its inbound buffer and disconnects ping-flooding
  clients.

3.7.7, from its release notes:

- `Session.async_eval_javascript` runs JavaScript in a browser session's page
  and returns the result. The first time a script does it on a site, iTerm2
  asks; these grants and the URL-loading ones are reviewed in Settings >
  General > Magic.
- `Session.async_set_browser_toolbar_hidden` hides a browser session's
  toolbar so the page fills the pane (the menu item is Web > Show Toolbar).
- `set_session_status` takes a `progress` argument, matching `it2 session
  set-status --progress`.
- Context menu providers can group items into submenus and show them only
  where an expression is true (`ContextMenuProviderRPC`'s `submenu` and
  `visible_when`).
- The package ships type annotations, so mypy and editors check scripts.
- Fixed: subscribing to profile change notifications always failed;
  `Color.hex` failed on profile colours; nested `MainMenu` submenus were
  unreachable on Python 3.12 and earlier; `Selection.async_get_string` added
  line breaks a copy would not; approving a URL-load prompt after the script
  gave up waiting no longer loads the URL.

3.7.8: tab groups nest one level deep. `Window.async_create_tab_group(name,
tabs, color=None, parent=None)` takes the parent (source at tag v3.7.9;
`create_tab_group` is only the RPC name), and a `TabGroup` has
`parent_group_id` and `async_set_parent` (the package is not in the bundle); see "Nested tab
groups" in `session-status.md`.

3.7.10, from its release notes (package versions are the notes'):

- `Window.async_create_tab`, `Window.async_create` and
  `Session.async_split_pane` take `profile_guid`, which survives a profile
  rename and carries a session's own changes to the new one (2.34).
- `App.async_move_session_beside` and the `move_session_beside` function take
  the side to put the session on. `App.async_move_session` and `move_session`
  are deprecated: their `before` argument puts a session below, not above, in a
  horizontal split. They still behave as before (2.33).
- Many more settings can be read and changed, about a hundred more profile
  settings among them (2.32), and `async_set` of a named value such as the
  cursor type no longer raises.
- A function `iterm2.escape_html(string:)`, and `run_tmux_command` fails at
  once after a detach instead of timing out.

## LocalWriteOnlyProfile

The way to restyle one session without editing the profile every other
session shares:

```python
p = iterm2.LocalWriteOnlyProfile()
p.set_foreground_color(iterm2.Color(255, 0, 0))
await session.async_set_profile_properties(p)
```

Per the docs it is "A profile that can be modified but not read and does not
send changes on each write." Also reachable as `Profile.local_write_only_copy`.
The full family on that page is `Profile`, `LocalWriteOnlyProfile`,
`PartialProfile`.

This is a Python-side class, so it is deliberately **not** in the manifest —
there is no string in the app binary to check it against. It moves with the
`iterm2` package version, not with the app.

## One session's picture, and which lookups reach a peer

`ScreenshotRequest` (protocol 1.17, `capabilities.py`; the server speaks 1.23)
takes a session id and returns a PNG of that session alone, drawn off screen
from its own lines at 2x when the session's view has no window. It holds that
pane's cells and no Toolbelt, tab bar, neighbour pane or other application. The
library has it as `iterm2.rpc.async_screenshot(connection, session_id)`
(`response.screenshot_response`: `status` 0 ok, 1 no such session, 2 malformed,
3 not drawn; `png`). Call the RPC directly: `iterm2.App` is built from the
session list. The binary carries the handler (`apiServerScreenshot:handler:`)
and `screenshotPNGData`, both in the manifest. Measured on 3.7.7: a running
workgroup peer that was not showing came back as a full-size PNG of its pane
alone; a peer that has never been shown may have nothing to draw (status 3).

Which lookups reach a workgroup peer that is not swapped in: the API's
session-id resolution (`anySessionWithGUID:`, which walks peer ports and the
workgroup registry) does, so `session read`, `session get-var` and the render
all work on it by id. The session list (`it2 session list`, `tab.sessions`) and
AppleScript's `sessions of tab` do not. `it2 session get-var` prints a JSON
string for a string variable (`"\/dev\/ttys010"`, slashes escaped, in quotes)
and a message (`Variable 'path' not set`) for an unset one. `it2 session read
--lines N` counts trailing blank rows, so read the screen and take the tail.
`pane-sight` is built on these (`.claude/rules/pane-sight.md`).

## Signatures you will reach for

```python
# Window
await iterm2.Window.async_create(connection, profile=None, command=None,
                                 profile_customizations=None)
await window.async_create_tab(profile=None, command=None, index=None)
await window.async_activate(); await window.async_close(force=False)
await window.async_set_variable(name, value)
window.current_tab, window.tabs, window.window_id

# Tab
await tab.async_activate(); await tab.async_set_title(t)
await tab.async_select_pane_in_direction(d); await tab.async_update_layout()
tab.current_session, tab.sessions, tab.tab_id, tab.window

# Session
await session.async_split_pane(vertical=False, before=False, profile=None)
await session.async_send_text(text, suppress_broadcast=False)
await session.async_inject(data)                 # bytes, as if received
await session.async_get_variable(name)
await session.async_set_variable(name, value)    # name must begin with "user."
await session.async_get_screen_contents()
await session.async_get_contents(first_line, number_of_lines)
await session.async_invoke_function(invocation, timeout=-1)
session.session_id, session.tab, session.window, session.grid_size

# Variables
iterm2.VariableMonitor(connection, scope, name, identifier)
# VariableScopes.SESSION=1 TAB=2 WINDOW=3 APP=4
# identifier: "all" or "active" for SESSION/WINDOW; None for APP
```

## Docs vs. the binary (3.6.11, re-checked on 3.7.6)

| Claim | Reality |
| --- | --- |
| `EnableAPIServer` | Real key in the binary, documented nowhere on iterm2.com. Unsupported. |
| Wiki: API on TCP port 1912 | Superseded in 3.4.0 by a unix domain socket. The current page still links that wiki without qualification. |
| running.html: "Any folder having an `itermenv` folder" | Typo for `iterm2env`; every other mention spells it correctly. |
| Wiki: "In the future, the Python API will perform the cookie request automatically" | The *client library* does it (it shells out to `osascript`); the app still requires the AppleScript request, so the Automation grant still applies. |
| hooks.html sample shebang `#!/usr/bin/env python3.7` | Dated; use `python3`. |
| `iterm2` package pins its dependencies | It does not, and it declares no `requires_python`. |
