# Changelog

All notable changes to purr are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions
follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added

- `:Purr home`: the dashboard, a float with two tabs. Reviews lists what
  `:Purr` would open here and every review in `.purr/` (files viewed, open
  comments, guide, worktree, merged or closed, `⚠ edited` / `⚠ unsaved`,
  age); Pull requests lists `gh pr list` in the background. `<CR>` opens a
  row, `dd` removes a review, `D` removes every review of a merged or closed
  PR, `r` refreshes, `g?` lists the keys. New highlight groups
  `PurrDashTab`, `PurrDashTabActive`, `PurrDashTitle`, `PurrDashDim`,
  `PurrDashWarn`.
- An API for agents in `bin/purr`. `purr context` prints the review in a few
  lines: the target, where the code and the whole diff are, the state of the
  guide and the comments, and every file changed with its hunks numbered
  (`path#n`). `purr guide < guide.json` submits a whole guide: purr fills in
  version, target, head and ids, expands hunk ids into line ranges, checks it
  and writes `guide.json` only when it has no errors (`--merge` adds to the
  guide there, `--check` writes nothing). `purr reply <id> <note>` answers a
  comment and leaves it open. The `purr-guide` and `purr-address` skills and
  `:Purr guide` use them; `:Purr guide`'s answers may use the same shorthand.
- A PR shows its discussion on GitHub, read-only: other reviewers' threads
  as boxes on their lines (a resolved one as a dim line; `<CR>` shows the
  whole thread, `o` opens it on GitHub), in the panel's comments view, and
  with the conversation under ON GITHUB in the overview. One `gh api
  graphql` call on open and `:Purr refresh`, in the background; the last
  copy is kept in `github.json`. `purr comments --github` gives agents the
  unresolved threads. `setup({ github = false })` turns it off.
- An open review watches `.purr/<key>/`: a guide, resolve or reply an agent
  writes shows up in Neovim without `:Purr refresh`.

- `purr open [target]` opens Neovim with that review from the shell
  (`--print` shows the command it would run).
- One `prefix` option (default `<localleader>`) for the file keys: bare keys
  in `file_keys` (`viewed = "v"`) go after it, full keys keep working as
  written. With which-key installed the prefix is the group "purr". `g?`
  lists every key in a float, on changed files and in the panel.
- `:Purr prs` picks a PR from `gh pr list` (review requested first, then your
  own), with the open comments of those you already reviewed. A PR opened
  without a guide offers to write one, with a choice of model (`guide_model`
  first); the new `guide` option (`"ask"`, `"auto"` or `false`) controls that.
- `:Purr guide [model]` writes the guide from Neovim: a background, read-only
  `claude -p` run (`guide_model`, default `opus`) given the target, the files
  changed and the whole diff, so it needs no `gh`, `git` or shell
  permissions. The answer is validated, sent back once with its errors, and
  written to `guide.json` (a rejected one to `guide.rejected.json`). The
  progress shows in a window on the right (`q` hides it, `:Purr guide` shows
  it again): the time so far and a log of each file read, each search, what
  Claude says between steps and the outcome. The panel's status line and
  `require("purr.guidegen").status()` show the current step.

- A PR or branch that isn't checked out opens in a throwaway git worktree
  (`.purr/<key>/wt`), in a tab page of its own whose directory is the
  worktree; no more `gh pr checkout`. `setup({ worktree = false })` keeps
  the read-only buffers. `target.json` records it as `worktree`.
- `:Purr reviews`: the reviews in `.purr/`, one picker to open again;
  `:Purr reviews!` removes one instead (worktree, comments and chats
  together).
- The chat history: `H` in the chat lists every chat of the review in the
  panel; `<CR>` on one opens its lines in the code window and its chat.
  The key is `keys.history`.
- `<CR>` on a file reference in the chat (`path:line`, `path#L<line>` or a
  path) opens it at that line in the code window.

### Changed

- The dashboard opens at once: "Here", each review's files viewed and its
  `⚠ edited` mark fill in as git answers in the background, instead of
  blocking on a `git status` in every worktree (seconds in a monorepo).
  `dd`, `D` and `:Purr clean` move the review to `.purr/.trash/` and delete
  its files in the background, and the dashboard no longer reloads
  everything, the PR list included, after a removal.
- The README is shorter: features, install and a five-step quick start from
  `:Purr home` come first; the details live in `:help purr`. The lazy.nvim
  spec maps `<leader>pr` to `:Purr home` and links the `purr` CLI into
  `~/.local/bin` in its `build` step.
- The overview is a large centred float over the review (about 80% of the
  editor, like the dashboard) instead of a tab page of its own.
  `<localleader>o` / `:Purr overview` opens and closes it; `<CR>` closes it
  and jumps, `q` closes it, and it closes when the cursor leaves it. A PR
  still opens on it.
- The panel's views (`files comments chat`) are on its winbar, not its
  statusline; in the chat view the thread's title follows them, cut to fit.
  The statusline only shows a guide being written. The files view shows a
  row's open comments and findings as `●2`, not a bare `2`.

- `:Purr <pr>` and `:Purr prs` no longer freeze Neovim while `gh` and
  `git fetch` run: they run in the background ("fetching PR #n…") and the
  review opens when they are done. A second `:Purr <pr>` meanwhile is
  ignored.
- The panel's files view starts with a header (the target, files or
  sections viewed, open findings and comments) instead of a `0/8 viewed`
  footer; the current file or section is marked `▸`. The panel windows use
  `PurrPanelNormal` (linked to `NormalFloat`) as their background.
- Comment, finding and section boxes are a coloured bar on the left over a
  faint background instead of a drawn border: the bar follows the finding's
  severity or the comment's type, the background is that colour mixed 10%
  into `Normal` (`PurrFindingBg_*`, `PurrCommentBg_*`, `PurrSectionBg`).
  `PurrCommentBorder` and `PurrFindingBorder` are gone.

- Diff tints are mixed from the theme's `Added` / `Removed` / `Changed`
  colours (18% over `Normal`, words 35%), so they show in themes whose
  `DiffAdd` is faint. Tinted lines tint their number too (`PurrAddedNr`,
  `PurrRemovedNr`, `PurrChangedNr`). README lists the groups to override.
- The `purr-guide` skill's guide-writing instructions moved to
  `skills/purr-guide/guide.md`, which `:Purr guide` sends as well.

- `:Purr clean` and `purr clean` also remove the review's worktree.
- The chat is a read-only transcript with an input window under it: type
  the question there and send it with `<CR>` (normal mode) or `<C-s>`;
  `<CR>` in insert mode is a newline. `:w` no longer sends. The input's
  winbar names the lines and the model. The transcript follows a streaming
  answer only while its cursor is on the last line, so you can scroll back
  while Claude answers.
- Chat styling: your questions have a tinted background
  (`PurrChatYouBg`), the thread's title is on the chat window's winbar,
  turns are separated by a blank virtual line, and a finished answer's
  tool calls fold into one dim line (`› read 3 files, grep 1`).

- Shorter keys on changed files: `<localleader>` and a letter instead of
  `<leader>r` and a letter (`<localleader>c`, `<localleader>v`, …).
- `]]` / `[[` step through the changes, on into the next / previous file
  in review order; with guide sections, through the sections' hunks in
  reading order. `:Purr next` / `:Purr prev` do the same.
- The collapse key (`<localleader>h`) folds only the box nearest the cursor.
- With the diff off, changed lines stay tinted: green added, orange changed,
  a red sign where lines were removed.
- A chat follow-up in a thread started before purr wrote `diff.patch` tells
  the agent where the whole diff is.

- In guide order, a section's title, why and check show in a box above its
  hunk, like comment and finding boxes, and `<localleader>h` / `<localleader>H`
  collapse it.
- Long lines in the Purr panel wrap.
- `:Purr` opened from a start screen (LazyVim's dashboard, alpha,
  mini.starter) shows the code in its window instead of a split beside it.
- The chat reads like a chat: coloured `You` / `Claude` headers instead of
  raw `##`, the code under discussion under the title, a spinner with the
  current tool while Claude answers, a hint on the empty input line, and
  markdown markup concealed (code spans and sketches highlighted). Each
  answer's usage is a short `8.5k tokens · $0.012` on its header; the full
  breakdown is still in the notification.

### Removed

- `:Purr reviews!` and the two `vim.ui.select` pickers: `:Purr reviews` and
  `:Purr prs` open the dashboard on their tab, and `dd` there removes a
  review.
- `<localleader>n` / `<localleader>p` (`file_keys.next` / `.prev`): `]]` /
  `[[` follow the review order now.

### Fixed

- Removing a review no longer loses work without a word. `:Purr reviews!`
  and `:Purr clean` say in the confirm when unsaved buffers or uncommitted
  edits in its worktree would be lost; `purr clean` refuses then (exit 1)
  unless given `--force`.
- Comment, finding and section boxes fill the full window width, so their
  background no longer stops midway inside a tinted diff; a chat's
  "T1 chat: …" note keeps the line's tint behind it.
- The overview's headings, diagram and dim text have their colours again.
- `]]` / `[[` no longer jump to the next function after `:e`, a reload or
  `:set ft`: a filetype plugin's own mapping (Python, Lua, Rust, …) no longer
  replaces purr's.

## [0.1.0] - 2026-11-27

First public release.

### Added

- `:Purr [target]`: review uncommitted changes, a local branch or a GitHub
  PR in the current checkout.
- Review in the real files: diff overlay on every buffer of a changed file,
  next / previous / viewed in review order, the Purr panel (files, overview,
  chat).
- The diff tab: file tree, unified and side-by-side layouts, treesitter
  syntax, word diff, code keys that jump to the real file.
- Inline comments with types, floats, quickfix, `comments.md` for agents.
- Chats with Claude about a line or selection (`claude` CLI, read-only).
- Posting a review to GitHub through `gh`, with a check that the PR head
  hasn't moved.
- AI guides (`guide.json`): overview, decisions, flows, sections in reading
  order, findings; `purr validate`.
- The `purr` CLI: `dir`, `validate`, `comments`, `resolve`, `clean`.
- Claude Code skills `purr-guide` and `purr-address`, installable as a
  plugin.
- `:checkhealth purr` and `:help purr`.

[Unreleased]: https://github.com/hqazi/purr/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/hqazi/purr/releases/tag/v0.1.0
