# claude-skills

Personal collection of [Claude Code skills](https://docs.claude.com/en/docs/claude-code/skills).

## Install

Symlink (or copy) a skill into `~/.claude/skills/`:

```bash
ln -s "$(pwd)/skills/cmux-session" ~/.claude/skills/cmux-session
```

## Skills

- [`cmux-session`](skills/cmux-session) — spawn, monitor, question, and close child Claude
  sessions in [cmux](https://cmux.sh) panes, with a written handoff and a report back to
  the parent. Useful for offloading bloated context, running independent tasks in
  parallel, or getting a finished piece of work independently verified.

## Tests

Each skill that ships tests documents how to run them in its own `SKILL.md`. For example:

```bash
bash skills/cmux-session/tests/spawn.test.sh
bash skills/cmux-session/tests/spawn.integration.test.sh
```
