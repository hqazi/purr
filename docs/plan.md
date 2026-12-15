# Plan: easier start, better keys, a real chat, a clearer look

A spec for a set of improvements, split into tasks that one agent can pick
up each. It comes from a review of the plugin against how it is used day to
day (LazyVim, `github_dark`, a company Claude Code account whose sandbox
asks permission for `gh`).

**Status:** planned. Tick a task in [Tasks](#tasks) when its PR merges, and
delete this file when the last one does (move anything left to "Follow-ups"
in [architecture.md](architecture.md)).

## The problems

1. **Starting a review takes too many steps.** Today: open Claude Code, ask
   for a guide, wait, approve `gh` in the sandbox, then open Neovim and run
   `:Purr`. The user wants to open Neovim, pick a PR and get the AI guide
   from there.
2. **Keys.** Eleven keys sit behind `<localleader>` (`\`), which is awkward
   to reach, and nothing shows what they are.
3. **The chat doesn't feel like a chat.** It is one editable markdown
   buffer: you type under a `## You` heading and send with `:w`.
4. **The look.** Diff tints are nearly invisible without theme overrides,
   every box has the same blue border whatever its severity, and the panel
   has no header.

## For the agent picking up a task

- Read `AGENTS.md`, [architecture.md](architecture.md) and, for T1, T2 and
  T9, [agents.md](agents.md) first. Their rules apply: no dependencies,
  pure logic separate from UI, a test for every behaviour change,
  `make check` green.
- Read only the sections of this plan for your own tasks, plus this one and
  [Tasks](#tasks).
- Do **one branch and PR per session**, with one commit per task when you
  were given several. Branch from the feature branch that holds this plan
  (`claude/beautiful-mayer-h5i61n`), not from `main`, and open the PR
  against it.
- New keys, subcommands and CLI commands go in `README.md` and
  `doc/purr.txt` (`tests/docs_spec.lua` fails otherwise). User-visible
  changes go in `CHANGELOG.md` under "Unreleased". Update
  `docs/architecture.md` where the task says the design changes.
- Screenshots in `docs/` will go stale with T5–T8. Don't regenerate them
  per task; T10 does it once at the end.
- Each task lists what is **out of scope**. Note further ideas under
  "Follow-ups" in `architecture.md` rather than building them.
- The file and line references below were right when this was written.
  Check them before relying on them.

## Tasks

| | Task | Size | Depends on | Mostly touches |
|---|---|---|---|---|
| [ ] | [T1 `:Purr guide`: write the guide from Neovim](#t1-purr-guide-write-the-guide-from-neovim) | L | | new `lua/purr/guidegen.lua`, `init.lua`, `skills/purr-guide` |
| [ ] | [T2 `:Purr prs`: pick a PR](#t2-purr-prs-pick-a-pr) | S | (T1 for the guide offer) | `target.lua`, `init.lua` |
| [ ] | [T3 Keys: one prefix, which-key, `g?`](#t3-keys-one-prefix-which-key-g) | M | | `init.lua`, `overlay.lua` |
| [ ] | [T4 Chat: read-only transcript and an input box](#t4-chat-read-only-transcript-and-an-input-box) | L | | `ask.lua`, `panel.lua` |
| [ ] | [T5 Chat: message styling](#t5-chat-message-styling) | S | T4 | `ask.lua` |
| [ ] | [T6 Diff tints that show in any theme](#t6-diff-tints-that-show-in-any-theme) | S | | `overlay.lua` |
| [ ] | [T7 Boxes: a severity bar and a tinted background](#t7-boxes-a-severity-bar-and-a-tinted-background) | M | | `comments.lua` |
| [ ] | [T8 Panel: a header and a sidebar background](#t8-panel-a-header-and-a-sidebar-background) | S | | `tree.lua`, `panel.lua` |
| [ ] | [T9 Small things: one-step reviews picker, `purr open`](#t9-small-things-one-step-reviews-picker-purr-open) | S | | `init.lua`, `cli.lua` |
| [ ] | [T10 Docs: screenshots and the GIF](#t10-docs-screenshots-and-the-gif) | S | all | `docs/`, `README.md` |

**Order.** T1 removes the most friction; do it first. T3, T6, T7, T8 and T9
are independent of it and of each other.

**What can run in parallel.** T1, T4, T6, T7 and T8 touch different modules
and can run side by side. T2, T3 and T9 all add to `init.lua`
(`M.subcommands`, `M.command`, `M.defaults`), the README key table and
`doc/purr.txt`: run them one after another, or expect small merge conflicts
there. T5 waits for T4.

---

### T1 `:Purr guide`: write the guide from Neovim

**Why.** Generating the guide in Claude Code needs `gh` and `git`
permissions in a sandbox. purr itself already runs `gh pr view` from Neovim
(`target.lua`, `gh_pr`), fetches the head, makes the worktree, and writes
the whole diff to `.purr/<key>/diff.patch` for the chat (`ask.write_diff`).
With all of that in place, an agent needs only read tools to write a guide,
so there is nothing left for a sandbox to ask about.

**Behaviour.**

- `:Purr guide [model]` (session required) starts a background `claude -p`
  run for the open review. The model is the argument when given (any name
  `claude --model` takes, e.g. `:Purr guide sonnet`), else a new option
  `guide_model`, default `"opus"` (a guide is one careful pass, not a quick
  chat answer). Complete the argument with `opus`, `sonnet`, `haiku`. No
  `!` variant.
- The run is locked down exactly like a chat (`ask.args`): tools
  `Read,Grep,Glob`, `--setting-sources user`, `--strict-mcp-config`,
  `--disable-slash-commands`, cwd = `session.top`, `--add-dir` on
  `.purr/<key>/` for a worktree review. No Bash, no `gh`, no Write. Raise
  `--max-turns` for this run (a guide needs more than the chat's 8;
  start with 40 and make it a constant).
- The prompt holds: the target (kind, PR title and body, base and head),
  the files changed (`ask.files_lines`), the path of `diff.patch`, and the
  instructions for a good guide. The agent **answers with the guide JSON
  and nothing else**.
- purr takes the last ```` ```json ```` block of the answer (or the whole
  answer when it is bare JSON), runs `guide.decode` and `guide.check`
  against the session's files, and:
  - valid: writes `.purr/<key>/guide.json`, calls `init.refresh()`, and
    notifies with the summary line, the count of required findings and the
    usage (`ask.usage_text`);
  - errors: resumes the same session **once** with the error list
    (`--resume`), then tries again; a second failure keeps the bad answer
    in `.purr/<key>/guide.rejected.json` and reports the first error.
- An existing `guide.json` is not overwritten without `vim.fn.confirm`.
- The review is usable the whole time. Progress shows in the panel's
  statusline (`panel.statusline`): a spinner and the last tool
  (`ask.tool_text`), e.g. `guide · Read app/authz.py`. `:Purr guide` again
  while one runs offers to stop it; `:Purr close` and `VimLeavePre` stop
  it.
- Refreshing when the guide lands must not move the cursor out of the file
  being read. Sections change the review order, so only the panel and the
  boxes change; say so in the notification ("guide ready: 6 sections, 1
  required finding").

**One source for the instructions.** The guide instructions live in
`skills/purr-guide/SKILL.md` today. Split the part that says what a good
guide contains ("What a good guide contains" through the JSON shape) into
`skills/purr-guide/guide.md`, have `SKILL.md` point to it, and have purr
read the same file from its own runtime path
(`vim.api.nvim_get_runtime_file`). `tests/docs_spec.lua` reads the example
JSON from `SKILL.md`; move that check with the text.

**Design notes.**

- New module `lua/purr/guidegen.lua`: pure part (`prompt(ctx)`,
  `extract(answer)` → JSON text or nil) and the run. Reuse `ask.parser`,
  `ask.args` (give it a `max_turns` option) and `ask.write_diff` rather
  than copying them.
- This changes a principle in `architecture.md`: "a guide producer owns
  `guide.json`; purr never writes it". Reword it: purr's guide run is one
  more producer that goes through the same validation, and `purr validate`
  and outside producers work as before. Update `agents.md` to list
  `guide.rejected.json` and say purr may write `guide.json` on
  `:Purr guide`.
- `health.lua`: say whether `claude` is there for guides as well as chats.

**Tests.** Golden prompt (`tests/golden/guide-prompt.txt`); `extract` on
bare JSON, fenced JSON, prose around a fence, no JSON; headless run on the
demo repo with the `claude` stub replaying a recorded stream whose answer
is `fixtures/demo-guide.json` (asserts `guide.json` written, session has
sections, panel shows them); an invalid answer followed by a valid one on
resume; two invalid answers (asserts `guide.rejected.json`, no
`guide.json`); an existing guide is kept when the confirm says no.

**Out of scope.** Other agent CLIs; streaming the guide into the overview
as it is written; regenerating only part of a guide.

**Settled.** The owner confirmed headless `claude -p` works on their
account (chats work today).

---

### T2 `:Purr prs`: pick a PR

**Why.** Opening a PR means knowing its number.

**Behaviour.**

- `:Purr prs` runs `gh pr list --json number,title,author,headRefName,isDraft,updatedAt,reviewDecision`
  twice, with `--search "review-requested:@me"` and `--author @me`, and
  shows both groups in one `vim.ui.select` ("review requested" first), one
  row per PR: `#123  title  · author · 2d`. Choosing one runs
  `M.open({ tostring(number) })`.
- A PR that already has a review in `.purr/` shows its open comment count
  (`store.reviews`).
- `gh` missing or not logged in: the same error text `gh_pr` gives.
- After opening, when the review has no guide and T1 is merged: ask once
  with `vim.ui.select({ "Write a guide", "Not now" })`. A new option
  `guide = "ask"` (`"ask"`, `"auto"` or `false`) controls this for every
  `:Purr <pr>`, not just the picker.

**Design notes.** The `gh` call and the row formatting go in `target.lua`
(`M.pr_list(top)` runs it, `M.pr_rows(json)` is pure). No custom picker UI:
`vim.ui.select` is snacks in LazyVim and fine elsewhere.

**Tests.** `pr_rows` on a fixture JSON (generated names, no real PR
content); headless with the `gh` stub: the select is offered the rows and
choosing one opens the review.

**Out of scope.** PRs of other repositories, filters, pagination beyond
`gh`'s default 30.

---

### T3 Keys: one prefix, which-key, `g?`

**Why.** `<localleader>` is `\` in LazyVim. The user can change
`vim.g.maplocalleader`, but purr should make its prefix one setting and
show what the keys are. (`<localleader>n` / `p` are already gone: `]]` /
`[[` replaced them.)

**Behaviour.**

- New option `prefix`, default `"<localleader>"`. `file_keys` defaults are
  written with the prefix left out: `viewed = "v"` means `prefix .. "v"`.
  A value that starts with `<`, `]`, `[` or is longer than one key is taken
  as a full key, so existing configs (`viewed = "<localleader>v"`,
  `next_hunk = "]]"`) keep working. Do the expansion in one pure function,
  `init.resolve_keys(config)`, and use it everywhere `config.file_keys` is
  read (`overlay.map_keys`, `unmap_keys`, `panel.chat_lines`,
  `panel.render_comments`, `overview.map_keys`, the docs spec).
- The panel toggle stays on `<Tab>` under the prefix: its default becomes
  `prefix .. "<Tab>"`, which is `<localleader><Tab>` as today. The bare
  `<Tab>` inside the panel and the chat keeps cycling views; it is not a
  prefixed key and must not change (the owner relies on it).
- which-key: when `require("which-key")` loads (`pcall`), register the
  prefix on changed-file buffers as the group "purr" (`wk.add` with
  `buffer =`). No hard dependency; nothing happens without it.
- `g?` on a changed file and in the panel opens a float with every purr
  key and what it does, built from the resolved keys and their `desc`
  (pure: `overlay.help_lines(keys)`), closed with `q` / `<Esc>`. The key is
  `file_keys.help`.
- README: add a line on changing the prefix and on
  `vim.g.maplocalleader = ","` for LazyVim (`lua/config/options.lua`).

**Tests.** `resolve_keys` (bare letter, full key, `""` turns one off, a
custom prefix); headless: with `prefix = ","` the buffer has `,v` and not
`\v`; `g?` opens a float listing every action; docs spec still passes with
the resolved defaults.

**Out of scope.** A modal "review mode" with bare letters (it would shadow
`v`, `c`, `a` in real files); changing `]]` / `[[` / `]n` / `[n`.

---

### T4 Chat: read-only transcript and an input box

**Why.** The chat is one buffer that is modifiable between answers
(`ask.draw` sets `modifiable = not run`), so a stray key edits history; the
question is typed under a `## You` heading and sent with `:w`; and
`cursor_end` pulls every window to the last line on each streamed chunk, so
you can't scroll back while an answer arrives.

**Behaviour.**

- The transcript buffer is never modifiable by the user and no longer ends
  with an empty `## You`.
- An **input window** sits at the bottom of the panel while the `chat` view
  shows a thread: a split below the panel window, 3 lines high, growing
  with its text to at most 10, with a winbar that says what is being asked
  (`Ask about app/authz.py:8-12 · sonnet`). Its buffer is a plain scratch
  buffer (`buftype=nofile`, markdown).
- Send: `<CR>` in normal mode and `<C-s>` in insert or normal mode. `<CR>`
  in insert mode is a newline. After sending, the input clears and focus
  stays in it. The placeholder on an empty input is the current hint
  ("Ask a follow-up · <CR> sends").
- `<localleader>a` on a line opens the thread and puts the cursor in the
  input in insert mode, as today.
- `<C-c>` (`keys.cancel`) works from both windows. `q`, `<Tab>` and `H`
  work from both in normal mode.
- Autoscroll: a chat window follows the answer only while its cursor is on
  the last line. Move up and it stays put; `G` picks it up again.
- Drafts per thread (`M.drafts`) now come from the input buffer.
- The input window closes when the panel leaves the `chat` view, shows the
  history, hides or closes, and is not left behind as the last window.
  `panel.win()` keeps meaning the main panel window; `overlay.code_win`
  and `eligible` must never pick the input window.
- `:w` in the transcript no longer sends; `:Purr ask <question>` from
  either window still does.

**Design notes.**

- `ask.render` drops the trailing `## You` + empty line; `ask.input`
  (reading the question out of the transcript) goes away, with its uses in
  `M.ask`, `M.show`, `decorations` and the `BufWriteCmd` autocmd. The
  transcript buffer becomes `buftype=nofile`.
- Keep the layout logic in `panel.lua` (it owns the windows): something
  like `panel.input_win(show)`; `ask.lua` owns the input buffer and keys.
- Update the "Chats" section of `architecture.md`: it describes the
  transcript-is-the-input design.

**Tests.** Rewrite the parts of `tests/ask_spec.lua` that type under
`## You`. Add: the transcript is not modifiable; sending from the input
appends the question and clears the input; a draft survives switching
threads; the input window is gone after `<Tab>` to another view, after
`H`, after `q`; while streaming, a window whose cursor is not on the last
line keeps its cursor; `overlay.code_win()` is never the input window.

**Out of scope.** A floating chat, multiple chats side by side, editing or
re-asking an earlier question.

---

### T5 Chat: message styling

Depends on T4.

- "You" messages get a tinted background across the window width
  (`line_hl_group`, a new `PurrChatYouBg` mixed from the `PurrChatYou`
  colour with `overlay`'s `tint`), so turns are visible at a glance.
- The thread title and its code snippet move from the first buffer lines
  to the transcript window's winbar (title) and stay as virtual lines
  under it (snippet).
- Consecutive tool lines of one answer (`_› Read …_`) fold into one dim
  line once the answer is done: `› read 3 files, grep 1`. While it
  streams, the status line already shows the current tool.
- A blank virtual line between turns instead of relying on text.

**Tests.** `ask.decorations` for the folded tool line and the "you"
background rows; `ask.tools_summary` (pure) on a few sequences.

**Out of scope.** Avatars, timestamps, bubbles drawn with borders.

---

### T6 Diff tints that show in any theme

**Why.** `overlay.set_highlights` mixes 30% of `DiffAdd`'s background into
`Normal`. Themes such as `github_dark` already set `DiffAdd` to a faint
tint, so the result is close to invisible (see `docs/screenshot.png`) and
the user had to override six groups by hand.

**Behaviour.**

- Mix the tints from **foreground** colours that every theme defines
  strongly: `Added` / `Removed` / `Changed` (Neovim 0.10+), falling back to
  `DiffAdd` / `DiffDelete` foreground or background, then the diagnostic
  colours. Target strengths over `Normal`'s background: line about 18%,
  changed words about 35%. Tune on `github_dark` and one light theme, and
  on the default colorscheme.
- Bring back number-column tints: `PurrAddedNr` / `PurrRemovedNr`
  (`number_hl_group` on tinted lines; a slightly stronger mix than the
  line). The user's theme still sets these; today nothing reads them.
- All still `default = true`, so existing overrides win.
- README: a short "Colours" section listing the groups worth overriding.
  Note that `PurrHunkHeader` no longer exists (it belonged to the removed
  diff tab).

**Tests.** `overlay.blend` is tested; add a pure `overlay.tint_spec(colors)`
that returns the mixed values for a table of input colours and test it
with a faint-`DiffAdd` theme, a theme without `Added`, and no
`termguicolors`. Headless: an added line's extmark has `number_hl_group`.

**Out of scope.** Inline word diff (already a follow-up).

---

### T7 Boxes: a severity bar and a tinted background

**Why.** Finding boxes draw a heavy `┏━┓` border in `PurrFindingBorder`
(blue, the same as section boxes), so a `required` finding and a section
note look alike, and the borders add a lot of ink. The design the user
likes is a coloured bar on the left and a faint background.

**Behaviour.**

- Comment, finding and section boxes lose their full border. Each row is
  `▎` in the box's colour, then the text on a tinted background padded to
  the box width; the head row keeps the label (`AI F1 · required`,
  `you · question`, `§ 3 · read`).
- The colour comes from what the box is: finding by severity
  (`PurrFinding_required` / `_optional` / `_nit`), comment by type
  (`PurrCommentType_*`), section `PurrSectionBorder`. The background is
  that colour mixed into `Normal` (about 10%), in new groups
  (`PurrFindingBg_required`, …) set with `default = true` and re-mixed on
  `ColorScheme`.
- Resolved comments and agent replies stay dimmer than open ones.
- Collapsed boxes (one line) keep their shape, with the bar in the same
  colour.
- Box height must not change in a way that breaks side-by-side padding
  (`overlay.pad` counts virtual lines): dropping the top and bottom border
  rows changes the count on both sides alike, so check `pad`'s tests.

**Design notes.** The box builders are pure functions in `comments.lua`
that return virtual-line chunks (`section_box`, the finding and comment
builders above it). Keep them pure; the mixing helper is
`overlay`'s `tint`, which should move somewhere both modules can use
without a cycle (a small `lua/purr/hl.lua` is fine).

**Tests.** `tests/comments_spec.lua` and `tests/sections_spec.lua` assert
on box chunks: update them, and add one assertion per kind that the bar
group follows severity / type. Golden files if any hold box text.

**Out of scope.** Rendering markdown inside boxes; changing the floats.

---

### T8 Panel: a header and a sidebar background

- The `files` view starts with a header: the target on one line
  (`branch feature/x`, `PR #7 title`, `uncommitted changes`), then
  `2 of 6 sections viewed` (or `3 of 8 files viewed`), then
  `findings 1 · comments 1 open`. It replaces the `0/8 viewed` footer.
  Build it in the pure part of `tree.lua` (`tree.header(ctx)`), so rows
  below shift by a known offset (`file_line`, `section_line`, `part_line`
  must include it).
- Viewed rows show `✓` in `PurrTreeViewed`; the current one `▸`.
- The panel windows get `winhighlight=Normal:PurrPanelNormal`, linked by
  default to `NormalFloat`, so the panel reads as a sidebar next to the
  code.
- While T1's guide run is going, the header's third line is where its
  progress could also show; leave a hook, don't depend on T1.

**Tests.** `tree.header` for the three target kinds, with and without
sections; `tests/tree_spec.lua` row offsets; headless: `panel.follow`
still puts the cursor on the current file's row.

**Out of scope.** Icons from devicons, a tree of directories in section
mode.

---

### T9 Small things: one-step reviews picker, `purr open`

- `:Purr reviews` opens the chosen review straight away. Removing moves to
  `:Purr reviews!` (pick one to remove, with the existing confirm). One
  picker each instead of two in a row.
- `bin/purr open [target]`: `exec nvim -c "Purr <target>"` from the shell,
  so a review is one command away. Document it in README and
  `doc/purr.txt` (the docs spec checks CLI commands by
  `function commands.<name>` in `cli.lua`; add it there even if the bash
  wrapper handles the exec, or adapt the spec).
- `agents.md` lists the CLI: add `purr open`.

**Tests.** Headless: `:Purr reviews` with one select opens; `reviews!`
removes after confirm. CLI: `purr open --print` (or an env override for
the editor) prints the command it would run, so the test needn't start a
UI.

---

### T10 Docs: screenshots and the GIF

After the others: regenerate `docs/screenshot.png`, `docs/chat.png`,
`docs/overview.png`, `docs/side-by-side.png` and `docs/demo.gif` on the
demo repo (LazyVim, `github_dark`, **no theme overrides**, to show the
defaults from T6), update the README's captions and quick start for
`:Purr prs` and `:Purr guide`, and delete this file.

## Not planned here

Already under "Follow-ups" in `architecture.md` and still worth doing, but
separate: comments that follow the code when lines move (matters more once
`purr-address` agents edit files during a review), commit ranges, other
chat CLIs, inline word diff.
