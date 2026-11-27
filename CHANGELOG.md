# Changelog

All notable changes to purr are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions
follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Fixed

- Syntax highlighting in the diff tab on Neovim 0.10 (the parser check
  relied on a return value added in 0.11).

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
