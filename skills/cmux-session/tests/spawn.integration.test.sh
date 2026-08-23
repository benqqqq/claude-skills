#!/usr/bin/env bash
# Integration tests for spawn.sh, driven through a stub cmux (CMUX_BIN).
#
# These cover the parts --dry-run cannot reach: helper-pane reuse, the send -> send-key
# ordering, and what actually lands in session.json. No real cmux, no real panes.
#
# Run: bash ~/.claude/skills/cmux-session/tests/spawn.integration.test.sh

set -uo pipefail

SPAWN="$(cd "$(dirname "$0")/../scripts" && pwd)/spawn.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL %s\n     %s\n' "$1" "$2"; }

HANDOFF="$TMP/handoff.md"; printf '# handoff\n' > "$HANDOFF"
export CMUX_WORKSPACE_ID="WS-1"
export CMUX_SURFACE_ID="PARENT-1"

# --- stub cmux ----------------------------------------------------------------
# Logs every invocation to $CMUX_LOG. $SCREEN_FIXTURE is what read-screen returns.
STUB="$TMP/cmux"
cat > "$STUB" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CMUX_LOG"
case "$1" in
  list-panes)
    printf '{"panes":[{"id":"%s","ref":"pane:20"}]}\n' "${STUB_EXISTING_PANE:-none}" ;;
  new-pane)
    printf 'OK surface:29 (AAAAAAAA-1111-1111-1111-111111111111) pane:20 (BBBBBBBB-1111-1111-1111-111111111111) workspace:4 (WS-1)\n' ;;
  new-surface)
    printf 'OK surface:30 (AAAAAAAA-2222-2222-2222-222222222222) pane:20 (BBBBBBBB-1111-1111-1111-111111111111) workspace:4 (WS-1)\n' ;;
  read-screen)
    printf '%s\n' "${SCREEN_FIXTURE:-  -- INSERT -- bypass permissions on}" ;;
  *) : ;;
esac
STUBEOF
chmod +x "$STUB"
export CMUX_BIN="$STUB"

# run_spawn <state-root> <slug> [extra args...]
run_spawn() {
  local root="$1" slug="$2"; shift 2
  CMUX_HANDOFF_ROOT="$root" CMUX_LOG="$root/cmux.log" \
    bash "$SPAWN" --slug "$slug" --handoff "$HANDOFF" --health-wait 0 "$@" 2>"$root/stderr.log"
}

field() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get(sys.argv[2],""))' "$1" "$2"; }

echo "spawn.sh integration tests (stub cmux)"

# --- 1. first spawn: new pane, registered as running --------------------------
R1="$TMP/r1"; mkdir -p "$R1"
OUT="$(run_spawn "$R1" first)"

grep -q '^new-pane ' "$R1/cmux.log" \
  && ok "first child opens a new pane" \
  || bad "first child opens a new pane" "$(cat "$R1/cmux.log")"

grep -q '^new-surface ' "$R1/cmux.log" \
  && bad "first child does not open a tab" "$(cat "$R1/cmux.log")" \
  || ok "first child does not open a tab"

[ "$(cat "$R1/.helper-pane-WS-1" 2>/dev/null)" = "BBBBBBBB-1111-1111-1111-111111111111" ] \
  && ok "the helper pane id is recorded for the workspace" \
  || bad "the helper pane id is recorded for the workspace" "$(ls -a "$R1")"

[ "$(field "$R1/first/session.json" status)" = "running" ] \
  && ok "a healthy child is registered as running" \
  || bad "a healthy child is registered as running" "$(cat "$R1/first/session.json")"

[ "$(field "$R1/first/session.json" surface_id)" = "AAAAAAAA-1111-1111-1111-111111111111" ] \
  && ok "the surface id is parsed and stored" \
  || bad "the surface id is parsed and stored" "$(cat "$R1/first/session.json")"

# send must be followed by an explicit Enter, in that order.
ORDER="$(grep -nE '^(send|send-key) ' "$R1/cmux.log" | cut -d: -f2- | awk '{print $1}' | tr '\n' ' ')"
[ "$ORDER" = "send send-key " ] \
  && ok "the command is sent, then Enter is pressed separately" \
  || bad "the command is sent, then Enter is pressed separately" "order was [$ORDER]"

# --- 2. second spawn in the same workspace: a tab in the same pane ------------
STUB_EXISTING_PANE=BBBBBBBB-1111-1111-1111-111111111111 run_spawn "$R1" second >/dev/null
tail -n 20 "$R1/cmux.log" | grep -q '^new-surface ' \
  && ok "the second child becomes a tab in the same pane" \
  || bad "the second child becomes a tab in the same pane" "$(tail -5 "$R1/cmux.log")"

# --- 3. a stale helper-pane record is not adopted -----------------------------
R2="$TMP/r2"; mkdir -p "$R2"; printf 'BBBBBBBB-9999-9999-9999-999999999999' > "$R2/.helper-pane-WS-1"
STUB_EXISTING_PANE=BBBBBBBB-8888-8888-8888-888888888888 run_spawn "$R2" stale >/dev/null
grep -q '^new-pane ' "$R2/cmux.log" \
  && ok "a stale helper-pane record falls back to a new pane" \
  || bad "a stale helper-pane record falls back to a new pane" "$(cat "$R2/cmux.log")"

# --- 4. health must reach session.json ----------------------------------------
R3="$TMP/r3"; mkdir -p "$R3"
SCREEN_FIXTURE='zsh: command not found: claude' run_spawn "$R3" broken >/dev/null
[ "$(field "$R3/broken/session.json" status)" = "dead" ] \
  && ok "a child that never started is NOT registered as running" \
  || bad "a child that never started is NOT registered as running" "$(cat "$R3/broken/session.json")"

R4="$TMP/r4"; mkdir -p "$R4"
SCREEN_FIXTURE='  1. Yes, I trust this folder' run_spawn "$R4" trust >/dev/null
[ "$(field "$R4/trust/session.json" status)" = "trust_prompt" ] \
  && ok "a trust-prompt child is registered as trust_prompt" \
  || bad "a trust-prompt child is registered as trust_prompt" "$(cat "$R4/trust/session.json")"

# --- 5. a missing pane id warns instead of failing silently -------------------
R5="$TMP/r5"; mkdir -p "$R5"
cat > "$TMP/cmux-nopane" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CMUX_LOG"
case "$1" in
  list-panes)  printf '{"panes":[]}\n' ;;
  new-pane)    printf 'OK surface:29 (AAAAAAAA-1111-1111-1111-111111111111) workspace:4 (WS-1)\n' ;;
  read-screen) printf '  -- INSERT -- bypass permissions on\n' ;;
  *) : ;;
esac
STUBEOF
chmod +x "$TMP/cmux-nopane"
CMUX_BIN="$TMP/cmux-nopane" run_spawn "$R5" nopane >/dev/null
grep -q 'helper-pane reuse is disabled' "$R5/stderr.log" \
  && ok "a missing pane id warns on stderr" \
  || bad "a missing pane id warns on stderr" "$(cat "$R5/stderr.log")"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
