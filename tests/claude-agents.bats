#!/usr/bin/env bats

# The shared Claude Code agent definitions under .chezmoitemplates/claude-agents
# and the one-line stubs that deploy them into each profile. No external linter
# covers the current frontmatter fields, and `claude plugin validate` passes a
# deliberately broken agent file (checked 2026-09-17), so the checks live here.
# Frontmatter is flat `key: value` lines (one nested map, `experimental`), so it
# is parsed with awk rather than a YAML library — PyYAML is not on every CI
# image. Documented rules and this repo's own conventions are marked as such.

load shared-memory

TEMPLATES="$BATS_TEST_DIRNAME/../.chezmoitemplates/claude-agents"
# Every directory in THIS source that deploys the shared set. Discovered, not
# listed: a hardcoded pair is what hid an overlay-owned profile having no
# agents at all until 2026-09-18 — that profile's directory is not in this
# source, so it is invisible here whatever we write, which is why the neutral
# `dot_claude-shared/agents` copy exists for an overlay to symlink at. A new
# profile directory added to this repo is picked up with no edit to this line.
# `.claude/agents` is deliberately excluded: those are this repo's own seats,
# loaded from the clone and deployed nowhere, so they have no stubs to check.
# The exclusions are relative to the repository root: a checkout that itself
# lives under a `.claude/worktrees` directory must not exclude everything.
ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
STUB_DIRS=()
# find runs from $ROOT so its -path patterns never contain the clone's own
# path, whose `[`, `*` or `?` would be read as wildcards.
while IFS= read -r d; do STUB_DIRS+=("$ROOT/${d#./}"); done < <(
  cd "$ROOT" && find . -maxdepth 2 -type d -name agents \
    -not -path './.git/*' -not -path './.claude/*' | sort
)

@test "the stub directories are discovered: at least the three this source deploys" {
  # dot_claude/agents, dot_claude-shared/agents and private_dot_claude-*/agents.
  # Finding none would make every per-directory check below pass vacuously.
  [ "${#STUB_DIRS[@]}" -ge 3 ] || { echo "found ${#STUB_DIRS[@]}: ${STUB_DIRS[*]}"; false; }
}

# Seats that belong to this repo alone, loaded from the clone rather than
# deployed to every profile. Same frontmatter and body rules; no stubs, since
# nothing deploys them anywhere.
LOCAL_AGENTS="$BATS_TEST_DIRNAME/../.claude/agents"

# Documented frontmatter fields (code.claude.com/docs/en/sub-agents), plus the
# nested key of the `experimental` map. Anything else is a typo the loader
# would reject at session start — too late to be useful.
DOCUMENTED_KEYS='name description tools disallowedTools model effort permissionMode maxTurns skills mcpServers hooks memory background omitClaudeMd isolation color initialPrompt experimental cacheTtl'

# Frontmatter body of a template: the lines between the first two `---`.
frontmatter() {
  awk 'NR==1 && $0!="---" {exit 1} NR>1 && $0=="---" {exit} NR>1 {print}' "$1"
}

# Value of a top-level or nested key, trimmed.
fmval() {
  frontmatter "$1" | awk -v k="$2" '{ sub(/^[[:space:]]+/, "") } index($0, k ":")==1 { sub("^" k ":[[:space:]]*", ""); print; exit }'
}

# Everything after the frontmatter, with line wraps flattened so a phrase
# that breaks across lines still matches.
body() {
  awk 'NR>1 && $0=="---" {found=1; next} found {print}' "$1" | tr '\n' ' ' | tr -s ' '
}

# Section headings survive the flattening as "## Name" inside the one line;
# check for them with a leading space rather than a line anchor.
has_heading() {
  grep -q -- " ## $2" <<< "$1"
}

# The shared definitions are templates: a seat's body may live in a fragment
# under .chezmoitemplates/claude-agent-bodies (outside claude-agents/, whose
# *.md files are all discovered as definitions), so a raw template can be just
# frontmatter and one `template` call. The lint rules therefore read what the
# stub renders, once per file, into a sandbox HOME. A missing chezmoi fails the
# file here rather than silently skipping every body check.
#
# The render is `chezmoi cat` of the deployed path, not `execute-template`: the
# latter reads the source for template data only, and that pass walks into
# dot-directories, so every worktree's own `.chezmoitemplates` under
# `.claude/worktrees` or `.worktrees` is loaded after the root's and replaces
# it. `cat`, like `apply`, skips dot-directories and reads the root's alone.
# plan-gpt and cleanroom-gpt are ignored unless claude-codex is installed in the sandbox HOME, so
# an empty file stands in for it.
setup_file() {
  command -v chezmoi > /dev/null 2>&1 || { echo "chezmoi is required: the lint reads the rendered definitions"; return 1; }
  local home="$BATS_FILE_TMPDIR/home" src="$BATS_TEST_DIRNAME/.." t
  export RENDERED="$BATS_FILE_TMPDIR/rendered"
  mkdir -p "$home/.cargo/bin" "$RENDERED"
  : > "$home/.cargo/bin/claude-codex"
  chez() {
    HOME="$home" XDG_CONFIG_HOME="$home/.config" XDG_DATA_HOME="$home/.local/share" \
    XDG_STATE_HOME="$home/.local/state" XDG_CACHE_HOME="$home/.cache" chezmoi "$@"
  }
  chez init --source "$src" --promptString machineClass=linux > /dev/null || return 1
  for t in "$TEMPLATES"/*.md; do
    chez cat --source "$src" "$home/.claude/agents/$(basename "$t")" > "$RENDERED/$(basename "$t")" || return 1
  done
}

@test "a worktree's own .chezmoitemplates under a dot-directory does not replace the root's" {
  # Worktrees live in <repo>/.claude/worktrees, each a full copy of the source.
  # The render in setup_file must read the root's templates whatever sits there.
  local home="$BATS_TEST_TMPDIR/home" src="$BATS_TEST_TMPDIR/src" d
  mkdir -p "$home/.config/chezmoi" "$src/dot_claude/agents"
  printf '[data]\n    machineClass = "linux"\n' > "$home/.config/chezmoi/chezmoi.toml"
  cp -R "$ROOT/.chezmoitemplates" "$src/"
  cp "$ROOT/dot_claude/agents/plan-fable.md.tmpl" "$src/dot_claude/agents/"
  for d in .claude/worktrees/x .worktrees/y; do
    mkdir -p "$src/$d/.chezmoitemplates/claude-agents"
    echo STALE > "$src/$d/.chezmoitemplates/claude-agents/plan-fable.md"
  done
  HOME="$home" XDG_CONFIG_HOME="$home/.config" XDG_DATA_HOME="$home/.local/share" \
  XDG_STATE_HOME="$home/.local/state" XDG_CACHE_HOME="$home/.cache" \
    chezmoi cat --source "$src" "$home/.claude/agents/plan-fable.md" > "$BATS_TEST_TMPDIR/out.md"
  ! grep -q STALE "$BATS_TEST_TMPDIR/out.md" || { echo "a nested copy replaced the root's template"; false; }
  cmp "$BATS_TEST_TMPDIR/out.md" "$RENDERED/plan-fable.md"
}

# Every definition the lint rules apply to: the shared definitions as rendered
# plus this repo's own seats.
templates() {
  ls "$RENDERED"/*.md "$LOCAL_AGENTS"/*.md 2>/dev/null
}

# Only the shared ones are deployed into the profiles, so only they need stubs.
shared_templates() {
  ls "$TEMPLATES"/*.md
}

@test "every template has a frontmatter block with name and description" {
  for t in $(templates); do
    frontmatter "$t" > /dev/null || { echo "$t: no leading ---"; false; }
    [ -n "$(fmval "$t" name)" ] || { echo "$t: no name"; false; }
    [ -n "$(fmval "$t" description)" ] || { echo "$t: no description"; false; }
  done
}

@test "name matches the filename (convention: the filename is how the seat is referred to)" {
  for t in $(templates); do
    stem="$(basename "$t" .md)"
    [ "$(fmval "$t" name)" = "$stem" ] || { echo "$t: name '$(fmval "$t" name)' != '$stem'"; false; }
  done
}

@test "name is lowercase letters and hyphens only (documented: no leading -, no :)" {
  for t in $(templates); do
    n="$(fmval "$t" name)"
    [[ "$n" =~ ^[a-z][a-z-]*$ ]] || { echo "$t: bad name '$n'"; false; }
  done
}

@test "only documented frontmatter keys are used" {
  for t in $(templates); do
    while IFS= read -r key; do
      [ -z "$key" ] && continue
      grep -qw -- "$key" <<< "$DOCUMENTED_KEYS" || { echo "$t: unknown key '$key'"; false; }
    done < <(frontmatter "$t" | sed -E 's/^[[:space:]]+//' | awk -F: '/^[A-Za-z]/ {print $1}')
  done
}

@test "model is a documented alias or full id, or a gpt-* id the claude-codex gateway serves" {
  # gpt-* is not a native Claude model: it works only in a session routed
  # through the gateway (docs/claude-proxy.md), which claude_gpt_ready checks
  # before dispatch. The grammar is the one claude_gpt_ready accepts.
  for t in $(templates); do
    m="$(fmval "$t" model)"
    case "$m" in
      haiku|sonnet|opus|fable|inherit|claude-*) ;;
      *) [[ "$m" =~ ^gpt-[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "$t: model '$m'"; false; } ;;
    esac
  done
}

@test "effort is a documented level, and absent on haiku (which has none)" {
  for t in $(templates); do
    e="$(fmval "$t" effort)"
    m="$(fmval "$t" model)"
    if [ "$m" = haiku ]; then
      [ -z "$e" ] || { echo "$t: effort on haiku is undocumented behaviour"; false; }
    else
      case "$e" in
        low|medium|high|xhigh|max) ;;
        *) echo "$t: effort '$e'"; false ;;
      esac
    fi
  done
}

@test "every seat pins the one-hour cache TTL (subagents default to five minutes)" {
  for t in $(templates); do
    [ "$(fmval "$t" cacheTtl)" = 1h ] || { echo "$t: cacheTtl '$(fmval "$t" cacheTtl)'"; false; }
    frontmatter "$t" | grep -q '^experimental:' || { echo "$t: cacheTtl must sit under experimental"; false; }
  done
}

@test "maxTurns, when set, is a positive integer" {
  for t in $(templates); do
    n="$(fmval "$t" maxTurns)"
    [ -z "$n" ] && continue
    [[ "$n" =~ ^[1-9][0-9]*$ ]] || { echo "$t: maxTurns '$n'"; false; }
  done
}

@test "tools is an allowlist that never grants Agent (no seat dispatches subagents)" {
  for t in $(templates); do
    tools="$(fmval "$t" tools)"
    [ -n "$tools" ] || { echo "$t: no tools allowlist"; false; }
    ! grep -qw Agent <<< "$tools" || { echo "$t: tools grants Agent"; false; }
    [ -z "$(fmval "$t" disallowedTools)" ] || { echo "$t: use the allowlist, not disallowedTools"; false; }
  done
}

@test "a read-only seat has no Edit or Write in its allowlist" {
  for t in $(templates); do
    has_heading "$(body "$t")" "Read-only, strictly" || continue
    tools="$(fmval "$t" tools)"
    ! grep -qEw 'Edit|Write|NotebookEdit' <<< "$tools" || { echo "$t: read-only seat can write"; false; }
  done
}

@test "description is trigger conditions: when, when not, no output summary, no economics" {
  for t in $(templates); do
    d="$(fmval "$t" description)"
    [ "${#d}" -le 600 ] || { echo "$t: description ${#d} chars"; false; }
    grep -q 'Do NOT' <<< "$d" || { echo "$t: no 'Do NOT' clause"; false; }
    ! grep -qiE 'token|expensive|cheap|price|cost|\$[0-9]' <<< "$d" || { echo "$t: economics in description"; false; }
    # Superpowers' tested failure: a description that summarises the workflow
    # gets followed instead of the body. These verbs are how that creeps in.
    ! grep -qiE '(^| )(returns|reports|writes|verifies|reproduces|runs the)' <<< "$d" || { echo "$t: description summarises the workflow"; false; }
  done
}

@test "every seat ends with the report contract, and a decision seat with the decision contract" {
  for t in $(templates); do
    b="$(body "$t")"
    grep -q 'You do not dispatch subagents' <<< "$b" || { echo "$t: no nested-dispatch rule"; false; }
    # A seat whose whole reply is one JSON object read by a program has no
    # human-facing report. The exemption is these four checks, not a heading.
    if has_heading "$b" "Decision contract"; then
      grep -q 'one JSON object' <<< "$b" || { echo "$t: no JSON-only rule"; false; }
      grep -q '"confidence"' <<< "$b" || { echo "$t: no confidence field"; false; }
      ! has_heading "$b" "Report" || { echo "$t: a decision seat has no Report section"; false; }
      ! grep -qEw 'Edit|Write|NotebookEdit|Bash' <<< "$(fmval "$t" tools)" || { echo "$t: a decision seat can change things"; false; }
      continue
    fi
    has_heading "$b" "Report" || { echo "$t: no Report section"; false; }
    grep -q 'DONE_WITH_CONCERNS' <<< "$b" || { echo "$t: no status line"; false; }
    grep -q 'under 15 lines' <<< "$b" || { echo "$t: no reply cap"; false; }
  done
}

@test "each template has a stub in every stub dir, and every stub points at a template" {
  for t in $(shared_templates); do
    stem="$(basename "$t" .md)"
    for d in "${STUB_DIRS[@]}"; do
      s="$d/$stem.md.tmpl"
      [ -f "$s" ] || { echo "missing stub $s"; false; }
      [ "$(cat "$s")" = "{{ template \"claude-agents/$stem.md\" . }}" ] || { echo "$s: unexpected content"; false; }
    done
  done
  # Only a stub that calls a shared template is checked against the shared
  # set. The shared ones are the cross-profile seats, not an allowlist: a profile
  # dir may carry agents of its own, and those are not this test's business.
  for d in "${STUB_DIRS[@]}"; do
    for s in "$d"/*.md.tmpl; do
      ref="$(grep -o 'template "claude-agents/[^"]*"' "$s" | sed 's|.*claude-agents/||; s|"$||')"
      [ -n "$ref" ] || continue
      [ -f "$TEMPLATES/$ref" ] || { echo "$s calls claude-agents/$ref, which does not exist"; false; }
    done
  done
}

@test "stubs render through chezmoi to the template's own frontmatter, fully expanded" {
  for t in $(shared_templates); do
    stem="$(basename "$t" .md)"
    [ "$(fmval "$RENDERED/$stem.md" name)" = "$stem" ] || { echo "$stem: stub did not render the template"; false; }
    ! grep -qF '{{' "$RENDERED/$stem.md" || { echo "$stem: unresolved template delimiters"; false; }
  done
}

@test "body fragments stay outside the discovered definitions and no stub deploys one" {
  # A *.md under claude-agents/ is a definition: it needs a stub, a name and a
  # report contract. A fragment there would be a bogus agent.
  local f
  for f in "$BATS_TEST_DIRNAME/../.chezmoitemplates/claude-agent-bodies"/*.md; do
    [ -f "$f" ]
    [ ! -e "$TEMPLATES/$(basename "$f")" ] || { echo "$f: fragment sits among the definitions"; false; }
    ! grep -q '^---$' "$f" || { echo "$f: a fragment has no frontmatter"; false; }
  done
  for d in "${STUB_DIRS[@]}"; do
    ! grep -rq 'claude-agent-bodies' "$d" || { echo "$d: a stub deploys a body fragment"; false; }
  done
}

@test "plan-fable's report path carries its own seat name" {
  grep -q 'claude-reports/<repository name>/plan-fable-<short slug>.md' "$RENDERED/plan-fable.md"
}

@test "both rendered planners ask for a Sign-off section in the report" {
  grep -qF '**Sign-off**' "$RENDERED/plan-fable.md"
  grep -qF '**Sign-off**' "$RENDERED/plan-gpt.md"
}

# plan-fable's rendered body, byte for byte, as it was when the planner body
# moved into a shared fragment (sha256 of everything after the frontmatter).
# plan-gpt's one permitted difference is the marked block below, so a change to
# the shared body that is meant to reach both seats means updating this pin.
FABLE_BODY_SHA256=36b0cfedb0fa14791c024f16b9e99e333b596375e35b92eb6e4bef5d7de94460
GPT_BLOCK_START='<!-- gpt-assumptions:start -->'
GPT_BLOCK_END='<!-- gpt-assumptions:end -->'

# The raw text after the frontmatter, as rendered.
raw_body() {
  awk 'NR>1 && $0=="---" {found=1; next} found {print}' "$1"
}

@test "plan-gpt is plan-fable's planner on a GPT model: same tools and effort, own report path" {
  grep -q 'claude-reports/<repository name>/plan-gpt-<short slug>.md' "$RENDERED/plan-gpt.md"
  [ "$(fmval "$RENDERED/plan-gpt.md" model)" = gpt-6-astra ]
  [ "$(fmval "$RENDERED/plan-gpt.md" tools)" = "$(fmval "$RENDERED/plan-fable.md" tools)" ]
  [ "$(fmval "$RENDERED/plan-gpt.md" effort)" = "$(fmval "$RENDERED/plan-fable.md" effort)" ]
}

@test "plan-fable's rendered body is unchanged, and plan-gpt differs from it by exactly the marked assumptions block" {
  local sum
  sum="$(raw_body "$RENDERED/plan-fable.md" | python3 -c 'import sys,hashlib; print(hashlib.sha256(sys.stdin.buffer.read()).hexdigest())')"
  [ "$sum" = "$FABLE_BODY_SHA256" ] || { echo "plan-fable body changed: $sum"; false; }
  [ "$(grep -c -F "$GPT_BLOCK_START" "$RENDERED/plan-gpt.md")" -eq 1 ]
  [ "$(grep -c -F "$GPT_BLOCK_END" "$RENDERED/plan-gpt.md")" -eq 1 ]
  ! grep -q -e 'gpt-assumptions' -e 'Claude-behaviour' "$RENDERED/plan-fable.md" || { echo "plan-fable carries the GPT block"; false; }
  # Remove exactly the block, flatten the way body() does, normalise only the seat name.
  [ "$(raw_body "$RENDERED/plan-gpt.md" | sed "/$GPT_BLOCK_START/,/$GPT_BLOCK_END/d" | tr '\n' ' ' | tr -s ' ')" \
    = "$(body "$RENDERED/plan-fable.md" | sed 's/plan-fable/plan-gpt/g')" ]
}

@test "both rendered planners plan from the findings files, and a gap is NEEDS_CONTEXT, not a sweep (#312)" {
  local f b
  for f in plan-fable plan-gpt; do
    b="$(body "$RENDERED/$f.md" | tr '\n' ' ' | tr -s ' ')"
    grep -qF 'Plan from the findings, not from a sweep.' <<< "$b" || { echo "$f: no findings-first rule"; false; }
    grep -qF 'Open a source file only to check a line a finding cites' <<< "$b" || { echo "$f: no cited-line limit"; false; }
    grep -qF 'is a `NEEDS_CONTEXT` reply naming the question, not a search of the repository' <<< "$b" || { echo "$f: no gap rule"; false; }
    ! grep -qF 'Read the code and its CLAUDE.md before proposing anything' <<< "$b" || { echo "$f: still told to read the code first"; false; }
    grep -qF 'A revision brief needs none beyond the existing report' <<< "$b" || { echo "$f: a revision would be handed back"; false; }
    grep -qF 'unless it says no helpers ran' <<< "$b" || { echo "$f: a direct session would be handed back"; false; }
    grep -qF "The report gives the helpers' token totals the brief states." <<< "$b" || { echo "$f: no token totals"; false; }
    ! grep -qF 'Settle the ones the repository, the installed tools or research can settle' <<< "$b" || { echo "$f: still settles gaps from the repository"; false; }
  done
  grep -qF 'No helpers ran' "$ROOT/dot_config/claude-peer/contexts/30-plan.ctx" || { echo "30-plan.ctx no longer tells the planner no helpers ran"; false; }
}

@test "the delegation topic tells the orchestrator to name the findings files and their token totals in the planner's brief (#312)" {
  local d; d="$(tr '\n' ' ' < "$ROOT/dot_claude-shared/topics/delegation-and-model-routing.md" | tr -s ' ')"
  grep -qF 'each reply filed as findings, named in its brief with its token total' <<< "$d"
}

@test "both rendered planners ask what each step needs" {
  local f
  for f in plan-fable plan-gpt; do
    body "$RENDERED/$f.md" | grep -qF 'State what each step needs, never an order' || { echo "$f: no needs rule"; false; }
    body "$RENDERED/$f.md" | grep -qF '`Needs`' || { echo "$f: no Needs column"; false; }
  done
}

@test "plan-gpt's assumptions block states the trigger, the omission rule, the table and the no-dispatch rule" {
  local blk p
  blk="$(sed -n "/$GPT_BLOCK_START/,/$GPT_BLOCK_END/p" "$RENDERED/plan-gpt.md" | tr '\n' ' ' | tr -s ' ')"
  for p in 'how Claude reads, loads or follows' '## Claude-behaviour assumptions' 'before `## Unverified`' \
    'omit the section' 'do not manufacture' '| ID | Assumption | Affected steps | Basis / check |' \
    '^CB[1-9][0-9]*$' 'Never dispatch the advisor yourself'; do
    grep -qF -- "$p" <<< "$blk" || { echo "assumptions block: no '$p'"; false; }
  done
}

@test "neither planner can edit, write or dispatch, and both keep the read-only and report rules" {
  local f
  for f in plan-fable plan-gpt; do
    ! fmval "$RENDERED/$f.md" tools | grep -qwE 'Edit|Write|Agent' || { echo "$f: gained a tool"; false; }
    grep -q 'You do not dispatch subagents' "$RENDERED/$f.md"
    grep -q 'You have no editing tools' "$RENDERED/$f.md"
    grep -q 'The one file you write is the report' "$RENDERED/$f.md"
  done
}

@test "work-sonnet takes a step from either planner, and the shared memory carries the GPT gate" {
  local d shared p
  d="$(fmval "$TEMPLATES/work-sonnet.md" description)"
  grep -q 'plan-fable or plan-gpt plan' <<< "$d" || { echo "work-sonnet: does not name both planners"; false; }
  grep -qF 'the steps it needs are verified' <<< "$d" || { echo "work-sonnet: no P1"; false; }
  ! grep -qF 'steps before it have landed' <<< "$d" || { echo "work-sonnet: old wording"; false; }
  shared="$(shared_memory_all | tr '\n' ' ' | tr -s ' ')"
  for p in 'claude_gpt_ready MODEL' 'seven_day_overage_included' 'Fable limit reached' "You've hit your Fable limit" \
    'GPT_HANDOVER attempted=' 'GPT_PLAN outcome=' 'GPT_ADVISOR dispatched='; do
    grep -qF -- "$p" <<< "$shared" || { echo "shared memory: no '$p'"; false; }
  done
}

@test "the neutral shared copy exists, because an overlay-owned profile can only symlink at it" {
  # A profile directory owned by a private overlay cannot render these
  # templates: chezmoi resolves .chezmoitemplates within one source dir. So the
  # overlay symlinks its agents dir at ~/.claude-shared/agents, which THIS repo
  # deploys. Deleting this directory would leave that link dangling and the
  # profile silently back on the built-in seats — the failure found on
  # 2026-09-18 — so the cross-repo contract is pinned here.
  local shared="$BATS_TEST_DIRNAME/../dot_claude-shared/agents"
  [ -d "$shared" ]
  for t in "$TEMPLATES"/*.md; do
    [ -f "$shared/$(basename "$t" .md).md.tmpl" ]
  done
}

@test "plan-fable's trigger and the shared memory agree on the hand-off (a big idea fleshed out in chat)" {
  # The main conversation reads both: the description when it picks a seat,
  # the shared memory as its standing rule. Two statements of one trigger
  # must say the same thing — fd71d53 fixed the same disagreement for
  # work-sonnet. One frozen phrase is the pin; the shared file is flattened
  # the way body() flattens a definition, since prose there wraps.
  local d shared
  d="$(fmval "$TEMPLATES/plan-fable.md" description)"
  grep -q 'fleshed out in chat' <<< "$d" || { echo "plan-fable: description does not name the hand-off"; false; }
  grep -q 'by name' <<< "$d" || { echo "plan-fable: the explicit by-name route is gone"; false; }
  shared="$(shared_memory_expanded | tr '\n' ' ' | tr -s ' ')"
  grep -q 'fleshed out in chat' <<< "$shared" || { echo "shared memory: no big-idea hand-off rule"; false; }
}

@test "the shared memory carries the Claude Peers rule: ask before start/stop, warn and never block, small" {
  # The mechanics live in the claude-peer rule file; the shared memory loads
  # in every session, so it holds only the behaviour and may not grow into a
  # manual (26457 characters before this section; at most 700 more, then 500
  # more for the peer-contexts bullet, then 1050 more for the three hand-back
  # bullets, then 1900 more for the Lead section, then 600 more for Seeing
  # another pane, then 450 more for the iTerm2 relaunch section).
  local shared
  shared="$(shared_memory_all | tr '\n' ' ' | tr -s ' ')"
  grep -q 'only when I ask' <<< "$shared" || { echo "shared memory: no ask-first rule for start/stop"; false; }
  grep -q 'Warn, never block' <<< "$shared" || { echo "shared memory: no warn-never-block rule"; false; }
  grep -q 'log claim' "$BATS_TEST_DIRNAME/../.claude/rules/claude-peer.md" || { echo "claude-peer.md: no log claim"; false; }
  # Code points, counted by python: wc -m counts bytes under the C locale of
  # the Rocky CI container.
  # The ceiling is a total over the expansion (the index plus the topic files it
  # imports): the always-loaded part. On-demand topics are bounded per hook
  # output by tests/claude-shared-memory.bats. Lower it, never raise it.
  n="$(shared_memory_expanded | python3 -c 'import sys; print(len(sys.stdin.read()))')"
  [ "$n" -le 16200 ] || { echo "shared memory is $n characters, limit 16200"; false; }
}

@test "the shared memory carries the Lead rule, and names the line postbox prints" {
  # Two statements of one trigger must say the same thing: the memory names
  # the line, and postbox prints it.
  local shared p
  shared="$(shared_memory_all | tr '\n' ' ' | tr -s ' ')"
  for p in 'postbox: you are Lead of' 'Unless you are Lead' 'only when I ask' 'One at a time' \
    'gh pr update-branch' 'Never `--admin`' 'never `--force` unasked' 'Lead still asks before' \
    'see or feel' 'reaches beyond this machine' 'cannot be undone' 'spends money' \
    'One go covers what I named to its end' 'no second ask per step'; do
    grep -qF -- "$p" <<< "$shared" || { echo "shared memory: no '$p'"; false; }
  done
  grep -qF 'postbox: you are Lead of' "$BATS_TEST_DIRNAME/../bin/executable_postbox" || { echo "postbox no longer prints the Lead line"; false; }
}

@test "the shared memory says what the operator types is his word in that session" {
  # A session once sent the operator to another tab four times to repeat a go,
  # because a peer had said it took his go only there, and carried the peer's
  # condition through its summaries as a rule of his.
  local shared p
  shared="$(shared_memory_all | tr '\n' ' ' | tr -s ' ')"
  for p in 'What I type to you is my word' 'binds that session alone' \
    'never my rule in a summary' 'Never send me to another tab'; do
    grep -qF -- "$p" <<< "$shared" || { echo "shared memory: no '$p'"; false; }
  done
}

@test "the shared memory keeps other repos' news from the operator" {
  # A Lead passed on what other repositories' sessions told it about their
  # own work (a tag, a merge, a finished step); none of it needed him.
  local shared
  shared="$(shared_memory_all | tr '\n' ' ' | tr -s ' ')"
  grep -qF -- "Other repos' news is not for me" <<< "$shared" || { echo "shared memory: no other-repos'-news line"; false; }
}

@test "context-sonnet renders in every stub directory, keeps a short description, and carries its method" {
  local d b p
  for d in "${STUB_DIRS[@]}"; do
    [ -f "$d/context-sonnet.md.tmpl" ] || { echo "missing stub in $d"; false; }
  done
  d="$(fmval "$RENDERED/context-sonnet.md" description)"
  [ "${#d}" -lt 400 ] || { echo "description is ${#d} characters"; false; }
  # A reviewer starts no helpers of its own.
  ! grep -qw 'Agent' <<< "$(fmval "$RENDERED/context-sonnet.md" tools)" || { echo "reviewer can dispatch"; false; }
  b="$(body "$RENDERED/context-sonnet.md")"
  for p in 'The five questions' 'moved and not trimmed' 'never ask the operator' 'REFRESH:' 'context-practice.md'; do
    grep -qF -- "$p" <<< "$b" || { echo "context-sonnet: no '$p'"; false; }
  done
}

@test "cleanroom-opus renders in every stub directory, keeps a short description, and carries its method" {
  local d b p
  for d in "${STUB_DIRS[@]}"; do
    [ -f "$d/cleanroom-opus.md.tmpl" ] || { echo "missing stub in $d"; false; }
  done
  d="$(fmval "$RENDERED/cleanroom-opus.md" description)"
  [ "${#d}" -lt 400 ] || { echo "description is ${#d} characters"; false; }
  [ "$(fmval "$RENDERED/cleanroom-opus.md" model)" = opus ] || { echo "not on opus"; false; }
  ! grep -qw 'Agent' <<< "$(fmval "$RENDERED/cleanroom-opus.md" tools)" || { echo "reviewer can dispatch"; false; }
  [ "$(body "$RENDERED/cleanroom-opus.md")" = "$(body "$RENDERED/cleanroom-gpt.md")" ] || { echo "the two clean-room seats differ"; false; }
  [ "$(fmval "$RENDERED/cleanroom-gpt.md" model)" = gpt-6-astra ] || { echo "cleanroom-gpt is not on gpt-6-astra"; false; }
  for d in "${STUB_DIRS[@]}"; do
    [ -f "$d/cleanroom-gpt.md.tmpl" ] || { echo "missing cleanroom-gpt stub in $d"; false; }
  done
  b="$(body "$RENDERED/cleanroom-opus.md")"
  for p in 'clean room' 'by execution' 'never one fix' 'resolveReviewThread' 'A thread a teammate opened' 'Never in the repository' 'never ask the operator' 'repo-relative' 'outside the repository' '.git/info/exclude' 'briefed `report only`, post nothing'; do
    grep -qF -- "$p" <<< "$b" || { echo "cleanroom-opus: no '$p'"; false; }
  done
}

@test "the cleanroom-review skill reaches every profile this source deploys, and keeps its loop" {
  local d b
  for d in "${STUB_DIRS[@]}"; do
    [ -f "${d%/agents}/skills/cleanroom-review/SKILL.md.tmpl" ] || { echo "missing skill stub beside $d"; false; }
  done
  b="$(cat "$ROOT/.chezmoitemplates/claude-skills/cleanroom-review/SKILL.md")"
  for p in 'name: cleanroom-review' 'cleanroom-opus' 'in one batch' 'model: "fable"' 'unstick-fable' 'Never your account' 'cleanroom-gpt' 'gpt-seats.md' 'cleanroom.gpt.<account>'; do
    grep -qF -- "$p" <<< "$b" || { echo "cleanroom-review: no '$p'"; false; }
  done
}
