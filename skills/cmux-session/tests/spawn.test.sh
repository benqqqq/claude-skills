#!/usr/bin/env bash
# Unit tests for spawn.sh. Nothing here touches cmux — every case stops at
# validation or --dry-run.
#
# Run: bash ~/.claude/skills/cmux-session/tests/spawn.test.sh

set -uo pipefail

SPAWN="$(cd "$(dirname "$0")/../scripts" && pwd)/spawn.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

HANDOFF="$TMP/handoff.md"
printf '# handoff\n' > "$HANDOFF"

export CMUX_WORKSPACE_ID="11111111-1111-1111-1111-111111111111"
export CMUX_SURFACE_ID="22222222-2222-2222-2222-222222222222"
export CMUX_HANDOFF_ROOT="$TMP/state"

PASS=0; FAIL=0

ok()   { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL %s\n     %s\n' "$1" "$2"; }

# expect_exit <code> <name> -- <args...>
expect_exit() {
  local want="$1" name="$2"; shift 3
  local out; out="$(bash "$SPAWN" "$@" 2>&1)"; local got=$?
  if [ "$got" -eq "$want" ]; then ok "$name"; else bad "$name" "exit $got (want $want): $out"; fi
}

# expect_json <jq-ish python expr> <name> -- <args...>
expect_json() {
  local expr="$1" name="$2"; shift 3
  local out; out="$(bash "$SPAWN" "$@" 2>&1)" || { bad "$name" "non-zero exit: $out"; return; }
  if printf '%s' "$out" | python3 -c "
import json,sys
d=json.load(sys.stdin)
sys.exit(0 if ($expr) else 1)
" 2>/dev/null; then ok "$name"; else bad "$name" "expr failed on: $out"; fi
}

echo "spawn.sh unit tests"

# --- argument validation ------------------------------------------------------
expect_exit 2 "missing --slug is refused" -- --handoff "$HANDOFF" --dry-run
expect_exit 2 "missing --handoff is refused" -- --slug ok-slug --dry-run
expect_exit 2 "slug with a space is refused" -- --slug "bad slug" --handoff "$HANDOFF" --dry-run
expect_exit 2 "slug with a single quote is refused" -- --slug "bad'slug" --handoff "$HANDOFF" --dry-run
expect_exit 2 "slug with a semicolon is refused" -- --slug "a;rm -rf" --handoff "$HANDOFF" --dry-run
expect_exit 2 "slug starting with a hyphen is refused" -- --slug "-lead" --handoff "$HANDOFF" --dry-run
expect_exit 2 "uppercase slug is refused" -- --slug "BadSlug" --handoff "$HANDOFF" --dry-run
expect_exit 2 "unknown flag is refused" -- --slug ok-slug --handoff "$HANDOFF" --bogus --dry-run
expect_exit 2 "invalid --mode is refused" -- --slug ok-slug --handoff "$HANDOFF" --mode wat --dry-run
expect_exit 2 "invalid --model is refused" -- --slug ok-slug --handoff "$HANDOFF" --model 'a b' --dry-run
expect_exit 2 "non-numeric --health-wait is refused" -- --slug ok-slug --handoff "$HANDOFF" --health-wait soon --dry-run
expect_exit 1 "missing handoff file is refused" -- --slug ok-slug --handoff "$TMP/nope.md" --dry-run
expect_exit 1 "missing cwd is refused" -- --slug ok-slug --handoff "$HANDOFF" --cwd "$TMP/nodir" --dry-run

QUOTED="$TMP/it's.md"; printf '# q\n' > "$QUOTED"
expect_exit 2 "handoff path containing a quote is refused" -- --slug ok-slug --handoff "$QUOTED" --dry-run

# cmux send turns \n and \t into key presses, so a backslash in a path would be retyped
# as Enter/Tab inside the child terminal.
BSLASH="$TMP/ho\\nrm.md"; printf '# b\n' > "$BSLASH"
expect_exit 2 "handoff path containing a backslash is refused" -- --slug ok-slug --handoff "$BSLASH" --dry-run
expect_exit 2 "cwd containing a backslash is refused" -- --slug ok-slug --handoff "$HANDOFF" --cwd "$TMP/a\\nb" --dry-run

# A flag given as the last argument must not die silently under `set -e`.
for flag in --slug --handoff --model --health-wait --cwd --mode --workspace --parent-surface; do
  out="$(bash "$SPAWN" "$flag" 2>&1)"; got=$?
  if [ "$got" -eq 2 ] && printf '%s' "$out" | grep -q "needs a value"; then
    ok "$flag with no value exits 2 with a message"
  else
    bad "$flag with no value exits 2 with a message" "exit $got, output [$out]"
  fi
done

# --- environment guard --------------------------------------------------------
out="$(env -u CMUX_WORKSPACE_ID bash "$SPAWN" --slug ok-slug --handoff "$HANDOFF" --dry-run 2>&1)"
if [ $? -eq 3 ] && printf '%s' "$out" | grep -q "not inside a cmux terminal"; then
  ok "no CMUX_WORKSPACE_ID gives a clear exit 3"
else
  bad "no CMUX_WORKSPACE_ID gives a clear exit 3" "$out"
fi

out="$(env -u CMUX_SURFACE_ID bash "$SPAWN" --slug ok-slug --handoff "$HANDOFF" --dry-run 2>&1)"
if [ $? -eq 3 ] && printf '%s' "$out" | grep -q "not inside a cmux terminal"; then
  ok "no CMUX_SURFACE_ID gives a clear exit 3"
else
  bad "no CMUX_SURFACE_ID gives a clear exit 3" "$out"
fi

# --- payload construction -----------------------------------------------------
# Enter is sent separately with send-key: a trailing \n in a long payload lands as a
# line break inside a paste, not a submit.
expect_json "'\\\\n' not in d['send_payload']" \
  "payload carries no escaped newline" \
  -- --slug ok-slug --handoff "$HANDOFF" --dry-run

expect_json "'\n' not in d['send_payload']" \
  "payload has no real newline" \
  -- --slug ok-slug --handoff "$HANDOFF" --dry-run

expect_json "'--dangerously-skip-permissions' in d['send_payload']" \
  "payload always carries --dangerously-skip-permissions" \
  -- --slug ok-slug --handoff "$HANDOFF" --dry-run

expect_json "'--model sonnet' in d['send_payload']" \
  "--model reaches the payload" \
  -- --slug ok-slug --handoff "$HANDOFF" --model sonnet --dry-run

expect_json "'--model' not in d['send_payload']" \
  "no --model flag when none was asked for" \
  -- --slug ok-slug --handoff "$HANDOFF" --dry-run

expect_json "d['send_payload'].count(chr(39)) == 4" \
  "cwd and prompt are each single-quoted, nothing else" \
  -- --slug ok-slug --handoff "$HANDOFF" --dry-run

SPACEY="$TMP/a dir"; mkdir -p "$SPACEY"
expect_json "\"cd '$SPACEY'\" in d['send_payload']" \
  "cwd with a space stays quoted" \
  -- --slug ok-slug --handoff "$HANDOFF" --cwd "$SPACEY" --dry-run

# A relative --handoff resolves against the caller's PWD, not --cwd.
out="$(cd "$TMP" && bash "$SPAWN" --slug ok-slug --handoff handoff.md --dry-run 2>&1)"
if printf '%s' "$out" | python3 -c 'import json,sys; d=json.load(sys.stdin); sys.exit(0 if d["handoff"].startswith("/") and d["handoff"].endswith("/handoff.md") else 1)' 2>/dev/null; then
  ok "relative handoff path is absolutised against PWD"
else
  bad "relative handoff path is absolutised against PWD" "$out"
fi

expect_json "d['report'].endswith('/ok-slug/report.md')" \
  "report path is derived from the slug" \
  -- --slug ok-slug --handoff "$HANDOFF" --dry-run

expect_json "d['parent_surface'] == '$CMUX_SURFACE_ID'" \
  "parent surface defaults to the caller" \
  -- --slug ok-slug --handoff "$HANDOFF" --dry-run

expect_json "d['mode'] == 'verify'" \
  "--mode is recorded" \
  -- --slug ok-slug --handoff "$HANDOFF" --mode verify --dry-run

# --- health classification ----------------------------------------------------
# classify <screen text> <expected> <name>
classify() {
  local got; got="$(printf '%s' "$1" | bash "$SPAWN" --classify-screen)"
  if [ "$got" = "$2" ]; then ok "$3"; else bad "$3" "got '$got', want '$2'"; fi
}

# Precedence: a running TUI renders its own transcript, so error strings quoted inside
# it must lose to the status bar. Every fixture here is deliberately multi-signal.
classify "  Bash(foo --version)
  zsh: command not found: foo
  -- INSERT -- bypass permissions on · Context: 30k/1.0M" ok \
  "'command not found' in a live transcript still classifies as ok"

classify "  Read(auth.md)
  Run /login to authenticate
  -- INSERT -- bypass permissions on · Context: 12k/1.0M" ok \
  "'run /login' in a live transcript still classifies as ok"

classify "  The handoff says: Do you trust the files in this folder?
  -- INSERT -- bypass permissions on · esc to interrupt" ok \
  "trust-prompt wording in a live transcript still classifies as ok"

classify "  -- INSERT -- bypass permissions on (shift+tab to cycle)" ok \
  "a live claude TUI classifies as ok"
# `Context:` survives in the scrollback after the session exits, so on its own it must
# NOT mean healthy.
classify "Context: [###] 40k/1.0M" suspect \
  "a context meter alone does not classify as ok"
classify "Claude Code'll be able to read, edit, and execute files here.
 ❯ 1. Yes, I trust this folder
   2. No, exit" trust_prompt \
  "the trust-folder prompt classifies as trust_prompt, not ok"
classify "zsh: command not found: claude" dead \
  "a missing claude binary classifies as dead"
classify "Your login expired · run /login to renew" blocked \
  "an expired login classifies as blocked"
classify "Last login: Sun Aug 23 03:10:44 on ttys012" suspect \
  "a login banner alone classifies as suspect"

# A session that ran and quit leaves its own scrollback above a returned shell prompt.
classify "● Done.
  Context: 45k/1.0M
user@host ~ %" suspect \
  "a claude session that already exited does not classify as ok"

classify "➜  myproject git:(main) ✗ " suspect \
  "a returned shell prompt does not classify as ok"

# --- OK-line parsing ----------------------------------------------------------
# parse <field> <cmux output> <expected> <name>
parse() {
  local got; got="$(printf '%s' "$2" | bash "$SPAWN" --parse-ok "$1")"
  if [ "$got" = "$3" ]; then ok "$4"; else bad "$4" "got '$got', want '$3'"; fi
}

OKLINE='OK surface:29 (AAAAAAAA-1111-1111-1111-111111111111) pane:20 (BBBBBBBB-2222-2222-2222-222222222222) workspace:4 (CCCC0000-3333-3333-3333-333333333333)'
parse surface "$OKLINE" "AAAAAAAA-1111-1111-1111-111111111111" "surface id is parsed from the OK line"
parse pane    "$OKLINE" "BBBBBBBB-2222-2222-2222-222222222222" "pane id is parsed from the OK line"

parse surface "cmux: warning: reattaching surface:1 (DEADBEEF-0000-0000-0000-000000000000)
$OKLINE" "AAAAAAAA-1111-1111-1111-111111111111" \
  "a stderr line mentioning another surface does not poison the parse"

parse pane "OK surface:29 (AAAAAAAA-1111-1111-1111-111111111111)" "" \
  "a missing pane field parses as empty, not as garbage"

# --- dry run really is dry ----------------------------------------------------
bash "$SPAWN" --slug dryrun-check --handoff "$HANDOFF" --dry-run >/dev/null 2>&1
if [ -e "$CMUX_HANDOFF_ROOT/dryrun-check" ]; then
  bad "--dry-run creates no session dir" "$CMUX_HANDOFF_ROOT/dryrun-check exists"
else
  ok "--dry-run creates no session dir"
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
