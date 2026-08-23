# Handoff templates

Every handoff is one file: `~/.claude/cmux-handoff/<slug>/handoff.md`. It is the child
session's first and only user turn, so it must stand alone — the child cannot see this
conversation, this screen, or anything you did not write down.

Substitute:

- `<SLUG>` — the session slug
- `<PARENT_SURFACE>` — `$CMUX_SURFACE_ID` of the session doing the spawning
- `<REPORT>` — `~/.claude/cmux-handoff/<slug>/report.md`

---

## Shared blocks — every handoff ends with these two, verbatim

```markdown
## Rules (non-negotiable)

- Do only what the Task section lists. If you find adjacent problems, write them in the
  report instead of fixing them.
- You are a child session. Do NOT spawn further cmux sessions. If you need help, use a
  subagent inside your own session.
- Do not touch files outside the paths named above.
- You must report back before you stop — including when you fail, get blocked, or give up.

## Report back (mandatory final step)

1. Write your findings to `<REPORT>` — markdown, tight, evidence over prose. Include the
   exact commands you ran and their real output for anything you claim to have verified.
2. Then send one line to the parent, followed by a separate Enter. Pick the status that
   matches what actually happened:

   cmux send --surface <PARENT_SURFACE> -- '[cmux-child <SLUG>] DONE — <one line> — report: <REPORT>'
   cmux send-key --surface <PARENT_SURFACE> enter

   Use `FAILED — <one line>` instead of `DONE` if the task did not succeed, or
   `BLOCKED — <what you need>` if you could not proceed.

   Two commands, always. Do NOT put a trailing `\n` in the text: the parent is a Claude
   TUI, and a long string arrives there as a paste, where a trailing newline becomes a
   line break rather than a submit. `send-key enter` is what actually submits it.

3. Verify it landed: `cmux read-screen --surface <PARENT_SURFACE> --lines 5`. If your line
   is still sitting unsent in the parent's input box, send `send-key enter` again.
4. Then stop. Do not exit the session; stay open in case the parent asks a follow-up.
```

---

## distill

The parent's context is bloated with research. Only the conclusions are worth carrying
over. Give the child the verified facts and nothing else — no exploration trail, no
"we first tried X".

```markdown
# Handoff: <SLUG> (distill)

You are a fresh Claude session spawned by another session that already did the research.
Everything you need is below. Do not go re-derive it.

## Verified facts

- <fact>
  └ evidence: <the command that was run / the file that was read>
- <fact>
  └ evidence: <...>

## Task

1. <step>
2. <step>

## Definition of done

- <observable outcome — a passing command, a file that exists, a diff that applies>

<shared Rules block>
<shared Report back block>
```

Rules for filling it in: every bullet under Verified facts carries its evidence line. If
something was inferred rather than observed, either leave it out or put it under a
`## Unverified (treat as a guess)` heading — never launder a guess into a fact.

---

## fanout

N independent tasks running at once. The danger is two children writing the same file.

```markdown
# Handoff: <SLUG> (fanout, 1 of N)

You are one of N parallel Claude sessions. The others are working in the same repo at the
same time.

## Your scope

- Own these paths (you may write here): <paths>
- Read-only everywhere else.
- Other sessions own: <paths owned by siblings> — do not open, do not edit, do not
  `git add`, do not commit.

## Context

- <only what this task needs>

## Task

1. <step>

## Definition of done

- <observable outcome>

<shared Rules block>
<shared Report back block>
```

If more than one child needs to write code, the parent should have offered a git worktree
per child before spawning. If they are sharing one working tree, say so explicitly here
and keep the path ownership strict.

---

## verify

The parent already reached a conclusion and wants it independently checked. The whole
point is that the child must not be told the answer — a child that knows the expected
result will find it.

```markdown
# Handoff: <SLUG> (verify)

You are a fresh Claude session. Investigate the question below from scratch and report
what you actually observe. Another session has its own opinion about this; you are not
being told what it is, on purpose. Do not try to guess what answer is wanted.

## What to check

<the phenomenon / the claim to test, stated neutrally — "does X happen when Y", not
"confirm that X happens">

## How to reproduce

1. <exact steps, exact commands>

## What counts as evidence

- <the command output, log line, or file state that settles it either way>

## Task

1. Reproduce the steps above.
2. Report exactly what you observed, including the raw output.
3. State your own conclusion and how confident you are.

<shared Rules block>
<shared Report back block>
```

Never include: the parent's conclusion, the parent's diagnosis, the fix the parent
applied, or wording that implies which outcome is expected.
