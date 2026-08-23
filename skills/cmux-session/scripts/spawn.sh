#!/usr/bin/env bash
# spawn.sh — launch a child Claude session in a cmux pane/tab and register it.
#
# Usage:
#   spawn.sh --slug <slug> --handoff <path> [options]
#
# Options:
#   --slug <slug>            required; [a-z0-9][a-z0-9-]{0,39}
#   --handoff <path>         required; must exist
#   --mode <distill|fanout|verify>   recorded in session.json (default: distill)
#   --parent-surface <uuid>  default: $CMUX_SURFACE_ID
#   --workspace <uuid>       default: $CMUX_WORKSPACE_ID
#   --cwd <path>             working dir for the child (default: $PWD)
#   --model <name>           passed to claude as --model
#   --health-wait <secs>     seconds to wait before the health check (default: 15)
#   --dry-run                print the plan as JSON, touch nothing
#
# Env overrides: CMUX_BIN (default: cmux), CMUX_HANDOFF_ROOT (default: ~/.claude/cmux-handoff)
#
# Exit codes: 0 ok (check .health) · 2 usage · 1 missing file/dir · 3 not in cmux · 4 cmux call failed
#
# State written: $CMUX_HANDOFF_ROOT/<slug>/session.json
#                $CMUX_HANDOFF_ROOT/.helper-pane-<workspace>   (one helper pane per workspace)
#
# Emits one JSON object on stdout.

set -euo pipefail

STATE_ROOT="${CMUX_HANDOFF_ROOT:-$HOME/.claude/cmux-handoff}"
CMUX="${CMUX_BIN:-cmux}"

die() { printf 'spawn.sh: %s\n' "$1" >&2; exit "${2:-1}"; }
warn() { printf 'spawn.sh: warning: %s\n' "$1" >&2; }

# tail_lines <text> [n] — last n non-empty lines. The live TUI keeps its status bar
# there, so classification looks only at the tail: a running session renders its own
# transcript, and error strings quoted inside it must not be read as the session's state.
tail_lines() {
  printf '%s' "$1" | awk 'NF' | tail -n "${2:-8}"
}

# classify_health <screen-text> -> ok | trust_prompt | blocked | dead | suspect
#
# `ok` requires a live TUI status-bar marker in the tail. `Context:` is deliberately NOT
# one: it stays in the scrollback after the session exits, so it would report a dead pane
# as healthy. A session that has already quit therefore lands in `suspect`, and the
# caller reads screen_tail to see what actually happened.
classify_health() {
  local tail
  tail="$(tail_lines "$1" 8)"

  case "$tail" in
    # Liveness first: the TUI status bar is authoritative, and it outranks any error
    # string that merely appears in the transcript above it.
    *"bypass permissions"*|*"esc to interrupt"*|*"-- INSERT --"*) printf 'ok\n' ;;
    # A first-time cwd makes Claude ask the user to trust the folder.
    # --dangerously-skip-permissions does NOT skip it. Needs a human decision.
    *"trust this folder"*|*"Do you trust the files"*)             printf 'trust_prompt\n' ;;
    *"Invalid API key"*|*"/login"*|*"login expire"*)              printf 'blocked\n' ;;
    *"command not found"*|*"Terminal surface not found"*)         printf 'dead\n' ;;
    *)                                                            printf 'suspect\n' ;;
  esac
}

# parse_ok_field <field> <cmux-output> — UUID from the first `OK ... field:N (UUID)` line.
# Anchored to the OK line and stops at the first match: stray stderr or a warning
# mentioning surface:N (UUID) must not be mistaken for the created surface.
parse_ok_field() {
  printf '%s' "$2" | sed -n "/^OK /{s/.*$1:[0-9]* (\([0-9A-Fa-f-]*\)).*/\1/p;q;}"
}

# Hidden hooks so the test suite can exercise the pure functions without cmux.
case "${1:-}" in
  --classify-screen) classify_health "$(cat)"; exit 0 ;;
  --parse-ok)        parse_ok_field "${2:?field}" "$(cat)"; exit 0 ;;
esac

SLUG=""; HANDOFF=""; MODE="distill"; PARENT="${CMUX_SURFACE_ID:-}"
WORKSPACE="${CMUX_WORKSPACE_ID:-}"; CWD="$PWD"; MODEL=""; HEALTH_WAIT=15; DRY_RUN=0

# need_val <flag> <count-remaining>
need_val() { [ "$2" -ge 2 ] || die "$1 needs a value" 2; }

while [ $# -gt 0 ]; do
  case "$1" in
    --slug)           need_val "$1" $#; SLUG="$2"; shift 2 ;;
    --handoff)        need_val "$1" $#; HANDOFF="$2"; shift 2 ;;
    --mode)           need_val "$1" $#; MODE="$2"; shift 2 ;;
    --parent-surface) need_val "$1" $#; PARENT="$2"; shift 2 ;;
    --workspace)      need_val "$1" $#; WORKSPACE="$2"; shift 2 ;;
    --cwd)            need_val "$1" $#; CWD="$2"; shift 2 ;;
    --model)          need_val "$1" $#; MODEL="$2"; shift 2 ;;
    --health-wait)    need_val "$1" $#; HEALTH_WAIT="$2"; shift 2 ;;
    --dry-run)        DRY_RUN=1; shift ;;
    -h|--help)        awk 'NR>1 && /^#/ {print; next} NR>1 {exit}' "$0"; exit 0 ;;
    *)                die "unknown argument: $1" 2 ;;
  esac
done

# --- validation ---------------------------------------------------------------
[ -n "$SLUG" ] || die "--slug is required" 2
printf '%s' "$SLUG" | grep -Eq '^[a-z0-9][a-z0-9-]{0,39}$' \
  || die "invalid --slug '$SLUG' (allowed: lowercase letters, digits, hyphen; max 40; must not start with a hyphen)" 2

[ -n "$HANDOFF" ] || die "--handoff is required" 2
# cmux send treats \n, \r and \t as key presses, so a backslash in a path would be
# retyped as Enter/Tab inside the child's terminal. Reject both quote and backslash.
case "$HANDOFF" in *\'*|*\\*) die "--handoff path must not contain a single quote or backslash" 2 ;; esac
[ -f "$HANDOFF" ] || die "handoff file not found: $HANDOFF" 1
HANDOFF="$(cd "$(dirname "$HANDOFF")" && pwd)/$(basename "$HANDOFF")"

case "$CWD" in *\'*|*\\*) die "--cwd must not contain a single quote or backslash" 2 ;; esac
[ -d "$CWD" ] || die "cwd not found: $CWD" 1
CWD="$(cd "$CWD" && pwd)"

case "$MODE" in distill|fanout|verify) ;; *) die "invalid --mode '$MODE'" 2 ;; esac

if [ -n "$MODEL" ]; then
  printf '%s' "$MODEL" | grep -Eq '^[A-Za-z0-9._-]+$' || die "invalid --model '$MODEL'" 2
fi
printf '%s' "$HEALTH_WAIT" | grep -Eq '^[0-9]+$' || die "invalid --health-wait '$HEALTH_WAIT'" 2

[ -n "$WORKSPACE" ] || die "not inside a cmux terminal: CMUX_WORKSPACE_ID is unset and --workspace was not given. Use a subagent instead." 3
[ -n "$PARENT" ] || die "not inside a cmux terminal: CMUX_SURFACE_ID is unset and --parent-surface was not given. Use a subagent instead." 3

SESSION_DIR="$STATE_ROOT/$SLUG"
REPORT="$SESSION_DIR/report.md"

# The command typed into the child terminal. Must stay on one physical line, and must
# NOT carry a trailing \n: a long string arrives as a paste, where a trailing newline
# becomes a line break rather than a submit. Enter is always sent separately, via
# `cmux send-key enter`.
PROMPT="Read $HANDOFF and follow it exactly."
CHILD_CMD="cd '$CWD' && claude --dangerously-skip-permissions"
[ -n "$MODEL" ] && CHILD_CMD="$CHILD_CMD --model $MODEL"
CHILD_CMD="$CHILD_CMD '$PROMPT'"
SEND_PAYLOAD="$CHILD_CMD"

# write_session <status> [surface] [pane] — (re)write session.json
write_session() {
  python3 - "$SESSION_DIR/session.json" "$1" "${2:-}" "${3:-}" "$SLUG" "$MODE" \
    "$WORKSPACE" "$PARENT" "$CWD" "$MODEL" "$HANDOFF" "$REPORT" <<'PY'
import json, sys, datetime, os
p, status, surface, pane, slug, mode, ws, parent, cwd, model, handoff, report = sys.argv[1:13]
prev = {}
if os.path.exists(p):
    try:
        prev = json.load(open(p))
    except ValueError:
        prev = {}
prev.update({
    "slug": slug, "mode": mode, "status": status,
    "surface_id": surface, "pane_id": pane, "workspace_id": ws,
    "parent_surface_id": parent, "cwd": cwd, "model": model or None,
    "handoff": handoff, "report": report,
})
prev.setdefault("spawned_at",
                datetime.datetime.now().astimezone().isoformat(timespec="seconds"))
json.dump(prev, open(p, "w"), indent=2)
PY
}

if [ "$DRY_RUN" -eq 1 ]; then
  python3 - "$SLUG" "$MODE" "$HANDOFF" "$REPORT" "$CWD" "$MODEL" "$WORKSPACE" "$PARENT" "$SEND_PAYLOAD" <<'PY'
import json, sys
k = ["slug","mode","handoff","report","cwd","model","workspace","parent_surface","send_payload"]
print(json.dumps({"dry_run": True, **dict(zip(k, sys.argv[1:]))}, indent=2))
PY
  exit 0
fi

command -v "$CMUX" >/dev/null 2>&1 || die "cmux CLI not found on PATH" 3
mkdir -p "$SESSION_DIR"

# --- pick the helper pane -----------------------------------------------------
# One helper pane per workspace, reused as tabs. Only ever reuse a pane this script
# created (recorded below); never adopt a pane the user opened.
HELPER_STATE="$STATE_ROOT/.helper-pane-$WORKSPACE"
HELPER_PANE=""
if [ -f "$HELPER_STATE" ]; then
  CANDIDATE="$(cat "$HELPER_STATE")"
  if [ -n "$CANDIDATE" ] && "$CMUX" list-panes --workspace "$WORKSPACE" --json --id-format both 2>/dev/null \
      | grep -qF "\"$CANDIDATE\""; then
    HELPER_PANE="$CANDIDATE"
  fi
fi

if [ -n "$HELPER_PANE" ]; then
  CREATED="$("$CMUX" new-surface --workspace "$WORKSPACE" --pane "$HELPER_PANE" \
    --type terminal --working-directory "$CWD" --focus false --id-format both 2>&1)" \
    || die "new-surface failed: $CREATED" 4
else
  CREATED="$("$CMUX" new-pane --workspace "$WORKSPACE" --type terminal \
    --direction right --focus false --id-format both 2>&1)" \
    || die "new-pane failed: $CREATED" 4
fi

# `OK surface:29 (UUID) pane:20 (UUID) workspace:4 (UUID)`
SURFACE_ID="$(parse_ok_field surface "$CREATED")"
PANE_ID="$(parse_ok_field pane "$CREATED")"
[ -n "$SURFACE_ID" ] || die "could not parse surface id from: $CREATED" 4
if [ -n "$PANE_ID" ]; then
  printf '%s' "$PANE_ID" > "$HELPER_STATE"
else
  warn "no pane id in cmux output; helper-pane reuse is disabled for this workspace, so the next child will open its own split. Raw output: $CREATED"
fi

write_session spawning "$SURFACE_ID" "$PANE_ID"

"$CMUX" rename-tab --workspace "$WORKSPACE" --surface "$SURFACE_ID" -- "▶ $SLUG" >/dev/null 2>&1 \
  || warn "rename-tab failed; the tab keeps its default title"
"$CMUX" send --workspace "$WORKSPACE" --surface "$SURFACE_ID" -- "$SEND_PAYLOAD" >/dev/null \
  || die "send failed for surface $SURFACE_ID" 4
"$CMUX" send-key --workspace "$WORKSPACE" --surface "$SURFACE_ID" enter >/dev/null \
  || die "send-key enter failed for surface $SURFACE_ID" 4

# --- health check -------------------------------------------------------------
sleep "$HEALTH_WAIT"
SCREEN="$("$CMUX" read-screen --workspace "$WORKSPACE" --surface "$SURFACE_ID" --lines 25 2>&1 || true)"
HEALTH="$(classify_health "$SCREEN")"

case "$HEALTH" in
  ok) write_session running "$SURFACE_ID" "$PANE_ID" ;;
  *)  write_session "$HEALTH" "$SURFACE_ID" "$PANE_ID" ;;
esac

python3 - "$SLUG" "$SURFACE_ID" "${PANE_ID:-}" "$WORKSPACE" "$HEALTH" "$SESSION_DIR" "$(tail_lines "$SCREEN" 6)" <<'PY'
import json, sys
slug, surface, pane, ws, health, sdir, screen = sys.argv[1:8]
print(json.dumps({
    "slug": slug, "surface": surface, "pane": pane, "workspace": ws,
    "health": health, "session_dir": sdir, "screen_tail": screen,
}, indent=2))
PY
