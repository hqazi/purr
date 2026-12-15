# Changelog

All notable changes to purr are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions
follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added

- A PR or branch that isn't checked out opens in a throwaway git worktree
  (`.purr/<key>/wt`), in a tab page of its own whose directory is the
  worktree; no more `gh pr checkout`. `setup({ worktree = false })` keeps
  the read-only buffers. `target.json` records it as `worktree`.
- `:Purr reviews`: the reviews in `.purr/`, to open again or remove
  (worktree, comments and chats together).
- The chat history: `H` in the chat lists every chat of the review in the
  panel; `<CR>` on one opens its lines in the code window and its chat.
  The key is `keys.history`.
- `<CR>` on a file reference in the chat (`path:line`, `path#L<line>` or a
  path) opens it at that line in the code window.

### Changed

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

- `:Purr clean` and `purr clean` also remove the review's worktree.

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

- `<localleader>n` / `<localleader>p` (`file_keys.next` / `.prev`): `]]` /
  `[[` follow the review order now.

### Fixed

- The overview's headings, diagram and dim text have their colours again.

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
