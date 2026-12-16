# Plan: polish — safe cleanup, a dashboard, leaner code

A spec for the next round of work, split into tasks that one agent can pick
up each. It comes from a review of the whole plugin (code, docs, the UI on
the demo repo). The previous plan (T1–T10) is done except its screenshots,
which moved to P9 here.

**Status:** planned. Tick a task in [Tasks](#tasks) when it lands on the
branch, and delete this file when the last one does (move anything left to
"Follow-ups" in [architecture.md](architecture.md)).

## The problems

1. **Removing a review can lose work.** `init.remove` force-deletes the
   worktree's buffers, unsaved edits included, and `git.remove_worktree`
   runs `git worktree remove --force`. The README invites editing there.
2. **Neovim freezes on the network.** `target.resolve` (`gh pr view`,
   `git fetch`) and `target.pr_list` (two `gh pr list` calls) run
   synchronously: `:Purr 123` and `:Purr prs` lock the editor for seconds.
3. **No home screen.** Every key is buffer-local inside a session; the only
   ways in are `:Purr` subcommands and two `vim.ui.select` pickers
   (`:Purr prs`, `:Purr reviews` / `reviews!`). There is no place to see
   open PRs, your reviews and their state, or clean up old worktrees.
4. **The code is getting heavy.** `ask.lua` (1,292 lines) and `overlay.lua`
   (1,196) hold several modules each; highlight groups are defined in six
   modules with five `ColorScheme` autocmds; small helpers are copied
   around; `:Purr` dispatch is an 18-branch `if` plus two lists that must
   agree.
5. **Small UI rough edges.** The panel's view tabs sit in the statusline at
   the bottom; a file row's count (`M notebooks.py 2 app/handlers`) doesn't
   say what it counts; the overview's own tab page is clunky to move in
   and out of.

## For the agent picking up a task

- Read `AGENTS.md`, then **only** this section, [Tasks](#tasks) and your
  own task's section. Read [architecture.md](architecture.md) sections
  only where your task names them. Don't read other tasks' sections.
- Read the files your task lists, not the whole codebase. Use `grep -n`
  to find functions; the line numbers below were right when this was
  written.
- Work on the branch or worktree you were given. **Commit** your task as
  one commit (message: what changed, then `Pn`). **Don't push and don't
  open a PR**; the coordinator merges.
- Rules from `AGENTS.md` apply: no dependencies, pure logic apart from UI,
  tests for every behaviour change. Run your own specs while you work
  (`nvim -l tests/run.lua <pattern>`, e.g. `worktree`), then `make check`
  once before you commit; it must pass.
- New keys, subcommands and CLI commands go in `README.md` and
  `doc/purr.txt` (`tests/docs_spec.lua` checks). User-visible changes go in
  `CHANGELOG.md` under "Unreleased". Update `docs/architecture.md` where
  your task changes the design.
- Stay in scope. Each task lists what is **out of scope** and which tasks
  touch the same files; don't refactor beyond your task. Note ideas under
  "Follow-ups" in `architecture.md`.
- **Report back in at most 15 lines:** the commit, what changed (files),
  tests added, anything left undone or surprising. No code in the report.

## Tasks

| | Task | Size | Wave | Depends on | Mostly touches |
|---|---|---|---|---|---|
| [x] | [P1 Safe review removal](#p1-safe-review-removal) | S | 1 | | `init.lua` (`remove`, `reviews`, `clean`), `git.lua`, `store.lua`, `cli.lua` (`clean`) |
| [x] | [P2 `gh` and fetch in the background](#p2-gh-and-fetch-in-the-background) | M | 1 | | `target.lua`, `init.lua` (`open`, `prs`) |
| [x] | [P3 Shared helpers and one dispatch table](#p3-shared-helpers-and-one-dispatch-table) | M | 1 | | new `util.lua`, `hl.lua`, the UI modules' `set_hl`, `init.lua` (`command`, `complete`), `plugin/purr.lua` |
| [x] | [P4 The dashboard](#p4-the-dashboard) | L | 2 | P1, P2, P3 | new `dashboard.lua`, `init.lua` (subcommands) |
| [x] | [P5 Panel polish](#p5-panel-polish) | S | 2 | P3 | `tree.lua`, `panel.lua`, `ask.lua` (`title_bar`) |
| [x] | [P6 Split `overlay.lua`](#p6-split-overlaylua) | M | 3 | P3, P5 | `overlay.lua` → `lua/purr/overlay/` |
| [x] | [P7 Split `ask.lua`](#p7-split-asklua) | M | 3 | P3, P5 | `ask.lua` → `lua/purr/chat/` |
| [x] | [P8 The overview in a float](#p8-the-overview-in-a-float) | M | 4 | P4, P6 | `overview.lua`, `panel.lua`, overlay `code_win` |
| [x] | [P9 README, install, screenshots](#p9-readme-install-screenshots) | S | 4 | all | `README.md`, `doc/purr.txt`, `docs/` |

**Waves.** Tasks in one wave run side by side; a wave starts when the one
before has landed. Wave 1's tasks each change different functions of
`init.lua`; merge them one after another. P6 and P7 are mechanical moves
and conflict with everything else, so they run alone after waves 1–2.
**P8 needs the user's go-ahead** before it starts: it changes how the
overview works, not just how the code is laid out.

---

### P1 Safe review removal

**Problem.** `init.remove` (`init.lua:382`) deletes every buffer under the
worktree with `force = true`, and `git.remove_worktree` (`git.lua:305`)
runs `git worktree remove --force`. `:Purr reviews!`, `:Purr clean` and
`purr clean` all go through these and lose unsaved buffers and
uncommitted edits without a word.

**Do.**

- `store.risks(home, key)` → `{ unsaved = { paths… }, edited = bool }`.
  `unsaved` is every modified buffer under `.purr/<key>/wt/`, and `edited`
  is whether the worktree has uncommitted changes (`git.dirty` on the
  worktree). Keep the decision about what to say in a pure helper,
  `store.risk_text(risks)` → nil or a one-line warning such as
  "2 unsaved buffers and uncommitted edits in the worktree will be lost".
- `:Purr reviews!` and `:Purr clean`: put the warning in the confirm
  message, and default the confirm to "No" (it already defaults to No; keep
  that).
- `init.remove` closes the buffers only after the confirm. It still uses
  `force`, because the user agreed.
- `purr clean`: with risks, refuse with the warning and exit 1, unless
  `--force` is given. Document `--force` in `agents.md`, `README.md` and
  `doc/purr.txt`, and in the CLI usage text.
- P4's dashboard will call `store.risks` and `store.risk_text`; keep them
  free of UI code.

**Tests.** Unit: `risk_text` for none, unsaved only, edited only, and
both. Headless (`worktree_spec` / `prs_spec` style): a worktree review
with an edited file, so that `reviews!` shows the warning in the confirm
(stub `vim.fn.confirm` to capture its text) and `purr clean` exits 1
without `--force` and removes the review with it.

**Out of scope.** The dashboard UI (P4). Moving or stashing the edits.

---

### P2 `gh` and fetch in the background

**Problem.** `target.resolve` for a PR (`target.lua:152`) runs
`gh pr view`, and possibly `git fetch`, synchronously. `target.pr_list`
(`target.lua:83`) runs two `gh pr list` calls one after the other.
Neovim freezes meanwhile.

**Do.**

- `target.pr_list_async(top, cb)`: start both `gh pr list` calls at once
  (`vim.system` with an on-exit callback), and call `cb(groups)` or
  `cb(nil, err)` once, scheduled on the main loop, when both are done.
  Keep `pr_list` (sync) for the CLI. Share the argument building and the
  decoding with `gh_json` (`target.lua:62`); don't duplicate them.
- `:Purr <pr>` (`init.open`): for a PR target, run the network part
  (`gh pr view`, and a fetch when the head or base is missing) in the
  background, with a notification "purr: fetching PR #n…". Then do the
  rest of `prepare` (sync and local) in the callback. One way: split
  `target.resolve`'s PR branch into `target.fetch_pr(top, spec, cb)`
  (async, network) and the local part. `init.prepare` stays sync for the
  CLI and the tests that call it; add `init.prepare_async(cwd, words, cb)`,
  which uses the async PR step and otherwise calls the same code.
- A second `:Purr <pr>` while one is fetching: ignore it with a notification.
  An answer that arrives after another session opened: drop it.
- `:Purr prs` uses `pr_list_async`. P4 will replace its picker with the
  dashboard, so keep the picker code as it is.

**Tests.** The `gh` stub is on `PATH` already (see `tests/prs_spec.lua`).
Headless: `:Purr 7` returns at once, and the session exists after
`vim.wait`. `pr_list_async` gives the same groups as `pr_list`, and reports
an error when the stub fails. Keep the existing sync tests passing.

**Out of scope.** Async `git diff` and the other local git calls; making
the CLI async.

---

### P3 Shared helpers and one dispatch table

**Problem.** Highlight groups are defined in `ask`, `comments`,
`overview`, `panel` and `tree` (`set_hl`) and `overlay`
(`set_highlights`), each with its own `ColorScheme` autocmd created at
`require` time, and `set_hl()` is called on every render. Small helpers are
copied: the `{ line, start, end, group }` → extmark loop (5 copies),
`n == 1 and "" or "s"` (about 17), the UTC timestamp (4). `:Purr` dispatch
is an `if` chain (`init.lua:431`) plus `M.subcommands` and `needs_session`,
which must agree, and an unreachable "not built yet" branch.

**Do.**

- `hl.lua`: one `hl.setup()` that defines every `Purr*` group (links and
  the tints `overlay.set_highlights` mixes today, moved here unchanged),
  and one `ColorScheme` autocmd, created once from `hl.setup()`. It runs
  at session start and when any UI first needs it, not at `require` time.
  Remove the per-module `set_hl` functions and their autocmds, and the
  per-render calls. Keep every group name and every link exactly as it is
  (themes and the README's table depend on them).
- New `lua/purr/util.lua`: `apply_hls(buf, ns, hls)`, `plural(n, word)`
  ("1 comment", "2 comments"), `now()` (the UTC timestamp). Use them in the
  UI modules (`ask`, `comments`, `overview`, `panel`, `tree`, `overlay`,
  `guidegen`). Leave `target.lua`, `cli.lua`, `context.lua` and `store.lua`
  alone (P1 and P2 are changing them in the same wave).
- `init.lua`: one table, `M.commands = { next = { run = fn, session = true,
  desc = "…" }, … }`. `M.subcommands`, `needs_session` and the dispatch
  are built from it, and completion reads its names. Drop the "not built
  yet" branch. `:Purr` with an unknown word still opens it as a target.
- Dead code in `overlay.lua`: `M.order` (`:29`) only returns the files'
  indices, so use `ipairs(s.files)` directly; `open_file`'s first changed
  line (`:619`) repeats `M.hunk_line` (`:640`), so call it; drop
  `M.blend = hl.blend` (`:1131`, use `hl.blend`); fix the stray docstring at
  `:217`. Check `grep -rn` for callers and tests first.

**Tests.** Unit: `util.plural`; `hl.setup()` defines every group the README
lists (read the table from `README.md`, so they stay in step). Every
existing spec must pass unchanged. A test that needed a change shows a
behaviour change, so stop and report it.

**Out of scope.** Splitting modules (P6, P7). Renaming highlight groups.
Moving session state around.

---

### P4 The dashboard

**Problem.** See [problem 3](#the-problems). Mason (`:Mason`) is the
model: one centred float, the tabs and keys in its header, opening
instantly.

**Do.** New `lua/purr/dashboard.lua`, with a pure `build(data, opts)` →
`{ lines, hls, rows }` and a thin UI.

```
╭──────────────────────────────── purr ────────────────────────────────╮
│  [R] Reviews (3)   [P] Pull requests (5)             g? help   q close │
│                                                                        │
│  Here                                                                  │
│    uncommitted changes                 4 files                         │
│    feature/notebook-members vs main    7 files                         │
│                                                                        │
│  Reviews                                                               │
│  ▸ PR #42  Authorise notebook reads    3/7 viewed · 2 open · guide     │
│      worktree · opened 2h ago                                          │
│    branch feature/x                    0/4 viewed                      │
│    PR #38  Old migration               merged · worktree ⚠ edited      │
│                                                                        │
│  <CR> open   dd remove   D remove merged/closed   r refresh            │
╰────────────────────────────────────────────────────────────────────────╯
```

- **`:Purr home`** opens it on the Reviews tab; **`:Purr prs`** opens it on
  the Pull requests tab; **`:Purr reviews`** opens it on Reviews.
  `:Purr reviews!` goes, because `dd` replaces it: remove it from the
  command table, README, `doc/purr.txt` and the specs, and say so in
  CHANGELOG. The two `vim.ui.select` pickers (`init.prs`, `init.reviews`)
  go.
- **Reviews tab.** "Here" lists what `:Purr` and the current branch would
  open (only rows that have changes; get file counts from `git diff
  --numstat`, which is cheap). A review row comes from `store.reviews`:
  title, viewed `x/y` (from `review.json` against `target.json`'s files),
  open comments, guide present, worktree, PR state, `store.risks` (P1) as
  `⚠ edited` / `⚠ unsaved`, and the age from the `target.json` mtime. Mark
  the open session's row.
- **Pull requests tab.** `target.pr_list_async` (P2), with "loading…" and
  a spinner until it answers, and an error line if `gh` fails or is
  missing. Groups "Review requested" and "Yours", one row per PR, with
  draft, author, age (`target.age`), and a marker when a review of it
  exists in `.purr/`.
- **Keys** (buffer-local, shown in the header and footer): `R` / `P`, or
  `<Tab>`, switch tabs; `<CR>` opens the row (it closes the float, then
  `init.open`); `dd` removes a review after a confirm that includes
  `store.risk_text`; `D` removes every merged or closed review in one
  confirm that lists them (with their risks); `r` refreshes; `g?` shows
  help; `q` and `<Esc>` close. A row that doesn't apply to a key says so
  in a notification.
- **Layout.** About 80% of the editor's width and height, capped at 120
  columns; `border = "rounded"`, `title = " purr "`. It recomputes on
  `VimResized`. Group highlights come from `hl.setup()` (P3): add
  `PurrDashTab`, `PurrDashTabActive`, `PurrDashDim`, `PurrDashWarn`, with
  links only, and add them to the README's colour table.
- Document `:Purr home` and the dashboard keys in `README.md` (a short
  section with the mock above, replacing the `:Purr prs` / `:Purr reviews`
  prose) and `doc/purr.txt`. Add the module to architecture.md's module map
  and a short "The dashboard" section.

**Tests.** Unit: `build` for an empty repo, reviews with each marker,
loading, an error, and both PR groups with dedup (reuse
`target.pr_rows`'s fixtures). Headless on the demo repo: `:Purr home`
opens a float; `<CR>` on a review opens it; `dd` on a worktree review
removes it after a stubbed confirm; `P` with the `gh` stub lists PRs.

**Out of scope.** CI status, reviewers, or other extra PR data; filtering
or search; anything beyond the two tabs; the overview (P8).

---

### P5 Panel polish

**Do.**

- **Counts say what they count.** In the files view (`tree.lua`
  `file_row` and the section part rows), show a row's open comments and
  findings as `●2` (`PurrTreeCount`), not a bare `2`. Header line 3 stays.
- **View tabs at the top.** Move the panel's tabs from the statusline
  (`panel.statusline`) to the panel window's winbar: ` files  comments
  chat `, the current one `PurrPanelTabActive`. In the chat view the
  thread title (`ask.lua` `title_bar`, `:746`) follows on the same winbar
  after ` · `, cut to fit. The statusline keeps the guide's progress
  (`guidegen.status`), or is blank.
- Keep `panel.statusline` as a function, because tests and users may call
  it.

**Tests.** Update `tree_spec` and `keys_spec` expectations for `●n`; a
headless check of the winbar text in each view, including a chat with a
thread.

**Out of scope.** Other panel layout changes; the overview.

---

### P6 Split `overlay.lua`

Mechanical: **no behaviour change**. Move `lua/purr/overlay.lua` into
`lua/purr/overlay/`:

- `init.lua`: what's left (state, `start`, `stop`, `refresh`, `mark`,
  `code_win`, `open_file`) and re-exports, so `require("purr.overlay").x`
  keeps working for every `x` callers use today (`grep -rn
  'overlay")\.\|ov()\.\|ov\.' lua tests`);
- `marks.lua`: pure `marks`, `changes`, `change_lines`, `change_marks`,
  `map_line`;
- `split.lua`: side by side (`sync_split`, `unsplit`, `pad`);
- `nav.lua`: `]]` / `[[`, steps, sections, viewed;
- `keys.lua`: `key_actions`, `key_desc`, `help_lines`, `help`,
  `map_keys`, `unmap_keys`.

While moving, replace the `is_finding` weak table (`:215`) with explicit
kinds: build the box list as `{ kind = "comment" | "finding" | "github",
item }`. Update architecture.md's module map and the "Real files" and
"Side by side" sections' references. Every spec passes unchanged.

**Out of scope.** Any behaviour change; renaming public functions.

---

### P7 Split `ask.lua`

Mechanical: **no behaviour change**. Move `lua/purr/ask.lua` into
`lua/purr/chat/`: `prompt.lua` (pure: `where`, `ref_at`, `prompt`, `args`,
`parser`, `usage*`, `render`, `decorations`, `tools_summary`,
`history_lines`), `ui.lua` (chat buffer, input, drawing, sending),
`history.lua`. Keep `lua/purr/ask.lua` as a thin module that re-exports
what callers use (`grep -rn 'purr.ask'`), so `guidegen`, `panel` and the
specs don't change. Update architecture.md's module map and "Chats"
section. Every spec passes unchanged.

**Out of scope.** Behaviour changes; other chat CLIs.

---

### P8 The overview in a float

**Start only after the user agrees.**

The overview leaves its tab page and becomes a large float (like the
dashboard: about 80% of the editor, at most `overview.max_width` + borders
wide), opened over the review. `<CR>` closes it and jumps; `q` and the
overview key close it. This removes `overview.tabs`, `show`/`leave`/`shown`
and the `overview.leave()` calls in `code_win` and `panel.show`. A PR still
opens on the overview. Update the README and architecture.md ("The panel
and the overview").

**Tests.** Update `e2e_spec` and `open_spec`, which check the overview's
tab. Check `<CR>` on a finding, a section and a comment, and the
DESCRIPTION fold, in the float.

**Out of scope.** The overview's content.

---

### P9 README, install, screenshots

- **README.** Put Features (shorter), Install and a five-line Quick start
  above the fold, starting from `:Purr home`. Move the long key table, the
  GitHub threads section and the side-by-side details to `doc/purr.txt`,
  leaving a short summary and a pointer. `tests/docs_spec.lua` still needs
  every key and command in both files; keep a compact key table in the
  README.
- **Install.** In the lazy.nvim spec, add
  `keys = { { "<leader>pr", "<cmd>Purr home<cr>", desc = "purr" } }` and a
  `build` that links the CLI
  (`ln -sf "$PWD/bin/purr" ~/.local/bin/purr`; check it works from lazy's
  build directory). Keep the manual symlink line for other managers.
- **Screenshots and the GIF** (the old T10): regenerate
  `docs/screenshot.png`, `chat.png`, `overview.png`, `side-by-side.png`,
  and add `dashboard.png`, on the demo repo in LazyVim with `github_dark`
  and no theme overrides. If the environment can't run LazyVim, do the
  README and install parts, and report the screenshots as left for the
  user.

**Out of scope.** New features; changes to `doc/purr.txt` beyond what the
README moves into it.

## Not planned here

Still in "Follow-ups" in `architecture.md`: comments that follow the code,
commit ranges, other chat CLIs, inline word diff. Hanging all UI state off
the session (instead of module globals) is worth doing after P6 and P7,
once the modules are smaller; note it there.
