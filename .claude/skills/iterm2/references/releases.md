# How iTerm2 ships, and how to find what changed

This is the file the version nudge points at. When `verify.sh` or
`iterm2-doctor` says the installed version has moved past the stamp, this is
how to find out what that means.

## The one link that matters

<https://iterm2.com/downloads.html>

It is the **complete changelog** — 95 stable versions back to 2.1.1 and 272
beta builds when first counted (at 3.6.11), each with its full release notes in a collapsed block plus a
PGP-signed SHA-256 of the zip. Expand the entries between the stamp and the
installed version.

Do not go looking anywhere else first:

- **GitHub publishes no releases.** `gnachman/iTerm2` has an empty releases
  list.
- **There is no CHANGELOG file** in the repo. The only version-shaped file at
  the root is `version.txt`, containing the build template `3.7.%(extra)s`
  (unchanged with 3.7 stable).
- **<https://iterm2.com/news.html> is stale** — its most recent entry is the
  3.5 release in May 2024. It carries major releases and security advisories
  only, and has not been touched for the 3.6 line. Absence of news there is
  not evidence that nothing changed.

The page is 1.25 MB with every changelog inside collapsed blocks, so a
summarising fetch will truncate it and may report sections that are plainly
there as missing. Fetch the raw HTML and search it.

## Channels

Four, all served from iterm2.com. The site's own headings are *Stable
Releases*, *Test Releases*, *Older Stable Releases*, *Older Test Releases*,
*Nightly Builds*.

| Channel | Site's wording | Zip | Appcast |
| --- | --- | --- | --- |
| Stable | "update rarely but have no serious bugs" | `/downloads/stable/iTerm2-3_7_10.zip` | `appcasts/final_modern.xml` |
| Beta ("Test Releases") | "update many times a year and are occasionally unstable" | `/downloads/beta/iTerm2-3_7_11beta1.zip` | `appcasts/testing_modern.xml` |
| Nightly | "made at midnight Pacific time on days where a change was committed" | `/downloads/nightly/iTerm2-3_7_20261225-nightly.zip` | `appcasts/nightly_modern.xml` |

The appcasts are **not** histories. On 2026-12-26 `final_modern.xml` held two
items — the last 3.6 (3.6.11) and the newest 3.7 (3.7.10, dated 2026-12-11) —
`testing_modern.xml` one (3.7.11beta1) and `nightly_modern.xml` three spanning
2020 to the day before.
Items run **oldest first**.

The project's word for beta is **"test release"** — which is why the
preference key is `CheckTestRelease` and the feed is `testing_modern.xml`.
"Beta" appears only in the URL path and the version string. Legacy feeds
(`final.xml`, `testing.xml`, `nightly.xml`, `canary.xml`, `legacy_*.xml`)
still resolve but are pre-Sparkle-2.

`https://iterm2.com/nightly/latest` is a 302 to the current nightly zip — a
stable endpoint for "what is the newest nightly".

Homebrew has all three, mutually `conflicts_with`, all installing to the same
`/Applications/iTerm.app`:

```
iterm2           stable, depends_on macos: :ventura,  auto_updates true   (was :monterey through 3.6.11)
iterm2@beta      depends_on macos: :ventura,          auto_updates true
iterm2@nightly   depends_on macos: :ventura,          no auto_updates
```

Note the stable and beta casks deliberately **do not** livecheck iterm2.com's
appcast; both point at the website repo instead
(`raw.githubusercontent.com/gnachman/iterm2-website/master/source/appcasts/...`)
to work around an upstream issue. Nightly uses `iterm2.com/nightly/latest`
with a header-match strategy.

## Reading a version number

| Shape | Channel | Example |
| --- | --- | --- |
| `MAJOR.MINOR.PATCH` | stable | `3.7.10` (the patch is not one digit: it follows `3.7.9`, and `3.7.11beta1` is beta of the release after it) |
| `MAJOR.MINOR.PATCHbetaN` | beta | `3.7.0beta11`, `3.7.11beta1` |
| `MAJOR.MINOR.YYYYMMDD-nightly` | nightly | `3.7.20261225-nightly` |

`CFBundleShortVersionString` and `CFBundleVersion` are the same string; there
is no separate build number.

**A beta is numbered for the release it leads to.** Before a minor ships,
that is the next minor — 3.7.0beta1 through beta12 ran from April to
September 2026 alongside stable 3.6.x, as 3.5.0betaN ran alongside 3.4.x.
Once it ships, betas target the next patch: 3.7.1beta1, 3.7.4beta1,
3.7.7beta1 (after stable 3.7.6). So the word `beta` in the string is the
only reliable tell. An earlier version of this file said "a 3.7.x means the
beta channel"; that stopped being true when 3.7.0 went stable (listed
2026-09-08 — its own changelog heading says "built June 8").

Stable 3.7 shipped seven times in six weeks (3.7.0 to 3.7.6). One was a
mistake: 3.7.5 "was accidentally built without the bug fixes" listed under
3.7.6, which followed the next day. A short-lived point release can be
missing what its notes promise. 3.7.7 (built 2026-11-03), 3.7.8 (11-18) and
3.7.9 (11-20) followed; 3.7.9's changelog lists one fix, a security hardening
of replies sent back to programs. The 3.7.7, 3.7.8 and 3.7.9 bundles were
compared: everything this skill records as new since 3.7.7 except
`stringByReplacingControlCharactersWithSpace` (3.7.9) is already in 3.7.8. Between 3.7.8 and 3.7.9 `ai-models.json`, `imgcat`, the `.sdef` and
`it2tip` are byte-identical, the `strings` of `it2` are the same, and the
executable's differ, build-directory paths aside, by the build date and two
method names, `stringByReplacingControlCharactersWithSpace` and
`it_reportUnsafeControlCharacterSet`.

3.7.10 (built 2026-12-11) is a feature release, not a patch: tabs that show
several lines, a search field and three orderings for the vertical tab bar,
multi-tab selection, web Quick Look on hover, workgroup browsers that follow a
variable, an offer to resume agent conversations after a restart, chosen
status colours, timed snooze, restored windows returning to their Spaces, and
a run of security and kitty-graphics fixes. Against 3.7.9's bundle: the
`.sdef` gains only `access="r"` on eleven properties; `it2tip` grows from 123
titles to 143; of the other utilities only `it2` and `cc-status` differ;
`Info.plist` differs only in the version; `ai-models.json` goes from version 6
to 7; `it2` gains `set-agent-conversation` and `--peer-name`; and the Sparkle
version string is unchanged. 3.7.11beta1, listed the same day, turns a new
Settings window on by default in betas (release notes).

Zip filenames underscore the dots (`3.6.11` becomes `iTerm2-3_6_11.zip`), and
the nightly cask drops the `-nightly` suffix (`3_7_20260823`).

Minimum macOS is **13** on every channel since 3.7.0 (`LSMinimumSystemVersion`
13.0, checked by `verify.sh`); 3.6.11 wanted 12.4. That is why the stable
appcast still carries 3.6.11: it is the last build a macOS 12 machine can
take.

## Diffing two versions

Mostly you cannot, with git. All ~1,200 tags on `gnachman/iTerm2` are
`v<YYYYMMDD>-nightly`; there are **no stable tags and no beta tags** (one
stray `vv3.4.0beta13` aside).

- Nightly to nightly works:
  `https://github.com/gnachman/iTerm2/compare/v20260801-nightly...v20260823-nightly`
- Stable to stable, e.g. 3.6.11 to 3.7.6, has no tag pair. Use the per-release
  notes on downloads.html, date-bounded commits on `master` — or diff the two
  **bundles**, which is the only way to see what the notes leave out (3.7's
  notes mention no AppleScript or preference-key change, and there were
  both). The zips stay downloadable at their `/downloads/stable/` URLs; the
  procedure is in SKILL.md, *Refreshing this skill*.
- Per-version branches (`3.0.x`, `3.1.1`, `3.3.1`) exist but stop long before
  3.4.

The Sparkle release-note text files are **latest-only deltas**, not archives:
`appcasts/full_changes.txt` (stable, a handful of lines about the newest
release), `appcasts/testing_changes3.txt` (headed "Changes since <previous
beta>"), `appcasts/nightly_changes.txt`. `appcasts/canary_changes.txt` is dead,
frozen at 1.0.0 from 2012.

Cheapest "is anything newer" probe is the appcast the app itself would use —
one small XML, read the `sparkle:version` attributes. Take the **last** one:
items run oldest first, and `head -1` on the stable feed answers 3.6.11.

```bash
curl -s https://iterm2.com/appcasts/final_modern.xml | grep -o 'sparkle:version="[^"]*"' | tail -1
```

## Where the project actually lives

- Code: <https://github.com/gnachman/iTerm2> — `master`, active, pushed daily.
  No releases, no changelog.
- **Bug tracker and wiki: GitLab**, not GitHub —
  <https://gitlab.com/gnachman/iterm2>. The website redirects a dozen help
  URLs into its wiki, and some documentation (the API security model, the
  AppleScript commands that bridge to the Python API) exists *only* there.
- Website source, if you want the appcasts under version control:
  <https://github.com/gnachman/iterm2-website>, appcasts in `source/appcasts/`.
  Its `source/3.6/downloads.md` and `source/3.7/downloads.md` are **stale**;
  the live page is generated and ahead of the committed markdown. Always fetch
  the live page.
- User forum: <https://groups.google.com/g/iterm2-discuss>. Q&A, not a release
  feed.
- Shipping mechanism: **Sparkle**, one appcast per channel.

## How the updater picks its feed

In the app's `Info.plist` (iTerm2's own keys, not Sparkle's):

```
SUFeedURLForFinal    https://iterm2.com/appcasts/final_modern.xml
SUFeedURLForTesting  https://iterm2.com/appcasts/testing_modern.xml
```

Since 3.7.8 iTerm2 hands Sparkle the feed through Sparkle 2's delegate method
`feedURLString(for:)` (`sources/AppLaunch/iTermSoftwareUpdater.swift` at the
upstream `v3.7.8beta1` and `v3.7.9` tags; the selector
`feedURLStringForUpdater:` is in the executable). Each time Sparkle asks, it
reads `CheckTestRelease` (user domain, default `NO`), picks one of those two
keys and appends `?shard=N` for staged rollout. Nothing is stored. The
`Info.plist` also has a plain `SUFeedURL`, equal to the final feed, which the
source calls the fallback if that method returns nil. Sparkle's own
automatic-check key is `SUEnableAutomaticChecks` (default `YES`). Both feed
keys are checked by `scripts/verify.sh`.

Through 3.7.7 it worked differently: at launch, and again whenever "Check for
test releases" changed, iTerm2 wrote the chosen URL into the **user-defaults
`SUFeedURL`** for its Sparkle 1.22.0 fork to read, and set
`SUFeedAlternateAppNameKey` there too (`refreshSoftwareUpdateUserDefaults`,
in 3.7.7's executable and in none later).

Consequences worth remembering:

- A user-domain `SUFeedURL` is neither a setting nor, any more, an output.
  When the updater starts, 3.7.8 and later delete it and the user-domain
  `SUFeedAlternateAppNameKey` (the executable logs "Removed stale feed URL
  from user defaults"); neither exists in this machine's domain on 3.7.9.
- "Check for test releases" has no change handler since 3.7.8; the preference
  is read when the feed is next asked for.
- Because a shard is random per install, two machines can legitimately be
  offered different versions on the same day.
- `SUFeedAlternateAppNameKey` is still a literal in the executable, but since
  3.7.8 its one use is that deletion. It was the key the Sparkle fork read
  (1.22.0, whose binary has the literal too) to accept a zip whose app folder
  is named `iTerm.app`. 3.7.8 and later bundle a different build, version
  string `2.10.1-3254-g0858e9bc` (a git-describe form: a build from Sparkle's
  2.10.1 line, not the release tag), in which the literal is absent: in 3.7.9
  it appears only in the iTerm2 executable.
- `NoSyncSoftwareUpdateTestFeed` (3.7.8) holds a token of letters, digits,
  `-` and `_`; when set, a `test=<token>` query parameter is added to the
  feed URL to ask iterm2.com for a test appcast (source; not exercised).
- 3.7.8 added a second, backup check (`appcasts/backup_update.xml?betas=`
  in the binary) and `NoSyncBackupUpdate*` state (`references/preferences.md`).

## Why the Homebrew version disagrees with the app

`auto_updates true` on the cask means Homebrew installs it once and Sparkle
takes over. On this machine the Caskroom directory said **3.6.3** while the
bundle said **3.6.11**, and now says **3.7.3** while the bundle says
**3.7.6**. Homebrew is not wrong — it is recording what it
installed — but it is the wrong thing to ask.

Always:

```bash
defaults read /Applications/iTerm.app/Contents/Info CFBundleShortVersionString
```

`iterm2-doctor` prints both, labelled, for exactly this reason.
