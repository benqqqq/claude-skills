---
name: cmux-session
description: "Spawn, monitor, question, and close child Claude sessions in cmux panes with a written handoff and a report back to the parent. Use when this session's context is bloated and only the conclusions are worth carrying forward, when several independent tasks should run at once, or when a finished piece of work needs independent verification. Triggers: 開個 session 做 X, 分頭做, 另開一個驗證, context 太肥, spawn a session, run these in parallel, hand this off to a fresh session, check on the child sessions, ask the child session, close the child sessions."
---

# cmux-session

Orchestration layer on top of cmux: this session spawns other **full Claude sessions** in
the same cmux workspace, hands each a written brief, and gets a one-line report back that
lands mid-turn in this session's input.

For CLI mechanics (pane/surface hierarchy, focus rules, command reference) defer to the
official `cmux-workspace` and `cmux-cli` skills. This skill only owns the orchestration.

**Why a cmux session instead of a subagent:** it is a real session — its own context
window, its own permissions, its own transcript, and it stays alive after reporting, so it
can be asked follow-ups with the full context still loaded. Cost: it burns quota like a
real session, and the user can see it. Use subagents for cheap fan-out reads; use this for
work that deserves a clean, durable, independently-verifiable session.

## Preconditions

Requires `$CMUX_SURFACE_ID` and `$CMUX_WORKSPACE_ID` — i.e. this session is running in a
cmux terminal. If they are unset, say so plainly and offer a subagent instead. Never fake
it with `tmux`, `nohup`, or a detached background process.

## Verbs

`spawn` · `status` · `ask` · `close`. State lives in `~/.claude/cmux-handoff/<slug>/`
(`handoff.md`, `report.md`, `session.json`). Never inside the user's repo.

---

## spawn

### 1. Pick the mode

| mode | when | the handoff's defining property |
|---|---|---|
| `distill` | this session's context is bloated with research; only the conclusions matter | verified facts + evidence, **no** exploration trail |
| `fanout` | N independent tasks worth running at once | strict per-child path ownership |
| `verify` | this session finished something and wants it independently checked | **omits** this session's conclusion, on purpose |

If none fits, do the work here. Not everything needs a session.

### 2. Draft the handoff

Read `references/handoff-templates.md` and fill the matching template. Write it to
`~/.claude/cmux-handoff/<slug>/handoff.md`.

For `distill`, build the fact list from this conversation and mark each bullet with its
evidence (a command that was run, a file that was read). Anything that was inferred rather
than observed goes under `## Unverified (treat as a guess)` or gets dropped — never
promote a guess to a fact. The user prunes this list; that is the point of the confirm step.

### 3. Confirm before spawning — always

Never spawn without an explicit go. Show:

```
spawn N session(s) in <workspace>

[1] slug: <slug>   mode: <mode>   model: <model>   cwd: <path>
    task: <one line>
[2] ...

--- handoff.md (<slug>) ---
<the full text, not a summary>
---------------------------
```

Then ask. The user prunes facts, changes the model, or calls it off. Pick a model per task
(cheap model for legwork, strong model for judgement) and show the choice so they can
override it.

Guardrails to raise at this step:

- **Soft cap 3 concurrent children.** Beyond that, stop and ask, noting quota.
- **Working tree.** `distill` and `verify` share this session's working tree (they need to
  see uncommitted changes). `fanout` shares it too when every child is read-only — but if
  two or more children will write code, say so and propose a `git worktree` per writer.

### 4. Launch

```bash
~/.claude/skills/cmux-session/scripts/spawn.sh \
  --slug <slug> --mode <mode> \
  --handoff ~/.claude/cmux-handoff/<slug>/handoff.md \
  --cwd "$PWD" [--model <model>]
```

It reuses one helper pane per workspace — first child gets a right-hand split, every child
after that becomes a tab in that same pane — labels the tab `▶ <slug>`, sends the launch
command and then a separate Enter, writes `session.json`, waits ~15s, and prints JSON with
a `health` field. Run `spawn.sh --help` for the full flag list (`--parent-surface`,
`--workspace`, `--health-wait`, `--dry-run`) and the exit-code contract (2 usage, 1 missing
file, 3 not in cmux, 4 cmux call failed).

Besides `<slug>/session.json` it keeps one more file: `~/.claude/cmux-handoff/.helper-pane-<workspace>`,
the id of that workspace's helper pane. Delete it and the next child opens a fresh split.
`CMUX_BIN` and `CMUX_HANDOFF_ROOT` override the cmux binary and the state root; the tests
use both.

Never pass `--focus`-style overrides or call `focus-pane` / `select-workspace`. The user
may be looking at another workspace; stealing focus is the same as clicking for them.

### 5. Check the health field, once

- `ok` — report the spawn and move on. **Do not poll.** The child pushes its report into
  this session's input when it is done.
- `trust_prompt` — the cwd is one Claude has not been run in before, so it is asking the
  user to trust the folder. `--dangerously-skip-permissions` does not skip this. It is a
  security prompt: tell the user which folder is being trusted and let them decide. Only
  after they say so, answer it with `cmux send-key --surface <uuid> enter`. Prefer avoiding
  it entirely by leaving `--cwd` at this session's own working directory, which is already
  trusted.
- `blocked` / `dead` / `suspect` — read the `screen_tail`, tell the user what is wrong
  (expired login, missing binary, crashed shell), and do not pretend it is running.
  `suspect` also covers a session that started and already exited: the classifier only
  calls a child `ok` on a live TUI status-bar marker, never on scrollback that a dead pane
  would still be showing.

`health` is written straight into `session.json`'s `status`, so `status` never claims
`running` for a child that never started.

---

## Receiving a report

A child's report arrives as a line in this session's input:

```
[cmux-child <slug>] DONE — <one line> — report: <path>
```

Then:

1. Read `report.md` in full.
2. **Spot-check the evidence.** Claims are not results. If it says tests pass, run them. If
   it says it changed X, read the diff. If it says it measured something, look for the raw
   output in the report. A child session is as capable of confident nonsense as any other.
3. Only then relay to the user — with what you checked and what you took on faith.
4. Retitle the tab: `cmux rename-tab --surface <uuid> -- "✓ <slug>"` (`✗` on failure).
   Update `status` in `session.json`. **Leave the session running.**
5. If the report contains something durable — a fact that is not derivable from the code
   and will matter next time — offer to save it to memory. Do not save it unasked.

---

## status

```bash
for d in ~/.claude/cmux-handoff/*/session.json; do :; done   # read slug, surface_id, status
cmux read-screen --surface <surface_id> --lines 15
```

One line per child: slug, mode, running/done/failed, and what the screen currently shows.
Read-only — no focus changes, no input.

## ask

The child is still alive with its full context. To follow up:

```bash
cmux send     --surface <surface_id> -- 'your question here'
cmux send-key --surface <surface_id> enter
cmux read-screen --surface <surface_id> --lines 5   # confirm it submitted
```

**Always two commands.** Never rely on a trailing `\n` in the text: the target is a Claude
TUI, where a long string arrives as a paste and a trailing newline becomes a line break
instead of a submit — the message then sits unsent in the input box. `send-key enter` is
what submits. Keep the text to one line with no real newlines, and read the screen back to
confirm; if it is still sitting there, send `enter` again.

Tell the child to report back the same way it did before. Use this instead of spawning a
second session to re-tread the same ground.

## close

Only when asked, or when the user has confirmed the work is accepted:

```bash
cmux send     --surface <surface_id> -- '/exit'
cmux send-key --surface <surface_id> enter
cmux close-surface --surface <surface_id>
```

Then mark `session.json` closed. Never close a surface you cannot positively identify as a
child of this skill from `session.json`.

---

## Rules

- Never spawn without explicit confirmation, and never without showing the full handoff text.
- Handoff files live in `~/.claude/cmux-handoff/`, never in the user's repo.
- One helper pane per workspace; children beyond the first become tabs in it.
- Never call `focus-pane`, `focus-panel`, `select-workspace`, or any focus-changing verb.
- Sending to a Claude TUI is always `send` then `send-key enter`, never a trailing `\n`.
- Children may not spawn grandchildren — the handoff template says so explicitly.
- No `--append-system-prompt`: the rules belong in the handoff text the user reviewed.
- Health-check once after spawn, then stop polling.
- Spot-check every report before relaying it.
- Leave finished children running unless the user asks to close them.
- Not in cmux → say so and offer a subagent. No hidden background fallbacks.

## Tests

```bash
bash ~/.claude/skills/cmux-session/tests/spawn.test.sh              # unit, no cmux
bash ~/.claude/skills/cmux-session/tests/spawn.integration.test.sh  # stub cmux via CMUX_BIN
```

The unit suite covers argument validation, the cmux-environment guard, payload/quoting via
`--dry-run`, health classification, and OK-line parsing. The integration suite drives a
stub `cmux` to cover helper-pane reuse and staleness, the `send` → `send-key enter`
ordering, and what lands in `session.json`. Run both after any change to `spawn.sh`.

Health-classification fixtures are deliberately **multi-signal** — a live status bar plus a
quoted error string in the same screen — because a single-signal fixture passes no matter
how the `case` arms are ordered, and arm order is exactly what goes wrong there.
