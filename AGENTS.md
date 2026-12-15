# Notes for coding agents

purr is a Neovim plugin for local code review (Lua, no dependencies) with a
bash CLI, `bin/purr`. Before changing code, read:

- `docs/architecture.md`: principles, module map, how a session works, and
  the non-obvious details (highlight priorities, key mapping, headless test
  caveats);
- `docs/agents.md`: the file contract (`.purr/<key>/`, `guide.json`,
  comments, the CLI). Changing a format there is a breaking change for
  every guide producer;
- `docs/plan.md`, when you were given a task from it (T1, T2, …): the spec
  for that task, what is out of scope and which tasks touch the same files.

Rules:

- `make check` must pass. Add tests for every behaviour change: unit tests
  for pure logic, headless tests on the demo repo for UI. See
  `CONTRIBUTING.md`.
- Keep it simple. No new dependencies, config layers, servers or features
  the docs don't call for. Note ideas under "Follow-ups" in
  `docs/architecture.md` instead.
- When you add a key, subcommand or CLI command, document it in both
  `README.md` and `doc/purr.txt`; `tests/docs_spec.lua` enforces this.
- purr handles no credentials: GitHub goes through `gh`, chats through the
  user's `claude` CLI.
- Never put real company code or PR content in fixtures, tests or docs; use
  the generated demo repo (`fixtures/make-demo-repo.sh`).
- Don't edit a user's `.purr/<key>/review.json` or `comments.md` by hand;
  use `purr resolve`. Those files belong to purr.
