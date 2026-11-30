# Architecture

How purr is put together, and the decisions behind it. Read this before
changing anything non-trivial. For the file formats, see
[agents.md](agents.md).

## Principles

- **Simple over complete.** One user, one checkout, no server, no config
  files; `setup()` takes a few options. If a feature needs more than a small
  module, leave it out and add it to [Follow-ups](#follow-ups).
- **No agent needed to review.** The user starts every review. An agent only
  reads or writes files under `.purr/` and may run `purr`.
- **Files are the contract.** purr owns `review.json` and `comments.md`; a
  guide producer owns `guide.json`. Neither writes the other's files.
- **The real files come first.** You review in the buffers you already use,
  with your LSP, explorer and pickers. The diff tab is secondary.
- **No dependencies, no credentials.** Pure Lua on the Neovim API, bash for
  `bin/purr`. GitHub goes through `gh` and chats through `claude`, each with
  the user's own login.
- **Token efficiency.** Chat prompts carry only what's needed to start; the
  agent reads the rest itself.

**Non-goals:** a web UI or standalone TUI, hosts other than GitHub,
creating worktrees or checking out branches, replying to existing GitHub
threads.

## History

purr began as `prr`, an agent-first PR reviewer. A skill fetched the PR,
made a worktree under `~/.local/share` and wrote a `review.json`, and only
then could Neovim open it. That needed many agent permissions, couldn't
review anything without a PR and an AI pass, and left worktrees that were
hard to find. The current design turns that around: the user reviews on
their own in the checkout they have open, and AI is an optional guide that
any tool can write.

## Module map

```
bin/purr                 bash CLI → nvim -l lua/purr/cli.lua
plugin/purr.lua          :Purr command and completion
lua/purr/init.lua        setup(), defaults, session start/close, :Purr dispatch
lua/purr/target.lua      parse targets (pure), resolve base/head, gh pr view
lua/purr/git.lua         diff parsing (pure) + git calls
lua/purr/store.lua       .purr paths, exclude entry, target/review/threads I/O
lua/purr/guide.lua       guide decode + validate (pure), review order, sections, steps
lua/purr/model.lua       diff buffer model: lines ↔ file positions (pure), side-by-side split
lua/purr/overlay.lua     real-file mode: overlay, file keys, next/prev/viewed
lua/purr/panel.lua       the Purr panel: files / overview / chat views
lua/purr/diffview.lua    the diff tab: render, keys, folds, statuscolumn, code-key replay
lua/purr/syntax.lua      treesitter captures and word diff onto diff lines
lua/purr/tree.lua        file / section tree (build is pure)
lua/purr/overview.lua    the overview buffer
lua/purr/comments.lua    comment model (pure), boxes, floats, comments.md
lua/purr/ask.lua         chats: prompt, claude args, stream parser (pure), UI
lua/purr/submit.lua      GitHub review: payload (pure), submit buffer, gh api
lua/purr/cli.lua         bin/purr subcommands
lua/purr/health.lua      :checkhealth purr
skills/                  Claude Code skills (purr-guide, purr-address)
fixtures/                demo repo builder, demo guide, recorded chat stream
tests/                   run.lua (tiny runner) + *_spec.lua, golden files
```

Most modules start with a **pure part** (no Neovim UI, so it can be tested
directly), followed by the UI that uses it. Keep new logic in the pure part
where you can.

## How a session works

1. `init.prepare(cwd, words)` resolves the target (`target.resolve`), adds
   the exclude entry, computes the diff (`git.diff`, untracked files
   included), writes `target.json`, then loads and validates the guide.
   `guide.order` puts `files` into review order, and `guide.sections` maps
   guide sections onto diff hunks. It has no UI; tests call it directly.
2. `load` (in `init.lua`) adds what both views share: `review` (from `review.json`),
   the viewed model, `from_disk` (whether head-side lines are the files on
   disk, i.e. the working tree or the checked-out commit) and the chat
   threads. The result is `require("purr").session`.
3. `overlay.start` attaches to every buffer of a changed file
   (`BufWinEnter`/`BufReadPost`) and opens the first file or guide step.
   `panel` opens on the right.
4. Any change (a comment, a viewed mark, a dismissed finding) goes through
   `review.json`: re-read it, change it, write it, then
   `init.review_changed(review)` redraws both views. Re-reading first keeps
   a `purr resolve` that ran in between.

**Viewed marks** store a hash of the file's diff (or, for a section, of its
hunks), so a file that changes after it was viewed shows as unviewed again.
Marking a section viewed rolls up: a file is viewed when every section
covering it is (`model.mark_section`).

**Review order** is one function the two views share. `guide.order`
produces the file order and `guide.steps(sections)` the section-hunk order;
`overlay.step` walks whichever applies.

## The diff tab

- `model.build(files, opts)` turns parsed files into buffer lines plus
  `rows[l] = { kind, file, hunk, old, new, side, section }`. Use
  `model.find` to go from a file position to a buffer line and
  `model.position` to go back. Buffer lines keep the `+`/`-`/` ` prefix, so
  columns are offset by one. In guide order, files show once per section
  (`files[i].spans`), and `find` returns the first occurrence.
- **Side-by-side:** `model.split(m)` turns the unified model into two
  aligned models of equal length, with `fill` rows on the shorter side.
  `diffview.view(st, side)` is a proxy of the state for one side, so the
  keys and comments work on either window.
- **Tints** are `hl_group` ranges with `hl_eol` at priority 110, not
  `line_hl_group`, because a line highlight paints over any range
  background whatever its priority, which would hide the word diff. Anything
  that wants a background on diff lines must use a range above 110.
  Syntax captures sit at 100 and word diff at 4200.
- **Code keys** (`gd`, `K`, …) open the real file at the same position in
  the same window and replay the key there, so the user's LSP and pickers
  run on real code. `<C-o>` comes back.
- **Window options** are set with `scope = "local"` plus a `BufWinEnter`
  autocmd, so they don't leak into real files opened in the same window.
- **Keys** are mapped `nowait`, except `]`/`[`/`]n`/`[n`. Neovim 0.11's
  global `]d`, `[q`… would otherwise make `]` wait, and `]n` needs `]` to
  wait.
- Syntax highlighting is eager: a 2,000-line diff takes about 200–250 ms
  to open, including syntax and word diff. The test suite prints the
  timing. If large PRs feel slow, make it per-file-on-view.

## Real files

- `overlay.marks(f, side, n)` (pure) computes the tinted lines and the
  removed blocks. A removed run shows as virtual lines above its
  replacement, or below the preceding line for a pure deletion.
- Comment and finding boxes are virtual lines under their last line, drawn
  by `comments.lua` for both views. In guide order the current section's
  box (`comments.section_box`) sits above its hunk; collapsed boxes are
  keyed `c:`, `f:` or `s:` plus the id on the session.
- `<CR>` on changed files is an expr mapping: it opens the float on a box
  line and otherwise returns `<CR>` unchanged.
- Removed files, and every file of a branch that isn't checked out, open
  as read-only `git show` buffers (`b:purr_file`, `b:purr_side`).
- Next, previous and opening files from the panel always target the code
  window (`overlay.code_win`), never the panel or the user's explorer. A
  start screen (snacks dashboard, alpha, mini.starter) is replaced rather
  than split beside.

## Chats

`ask.lua` builds a short first prompt, runs `claude -p` with
`--output-format stream-json`, parses the stream as it arrives and renders
it into the panel's chat buffer. Follow-ups use `--resume <session id>`. The
session is locked down: read and search tools only, user setting sources
only, `--strict-mcp-config`, no slash commands, `--max-turns 8`. Threads are
saved as `.purr/<key>/threads/T<n>.json` and marked with a sign on their
lines. A half-typed question is kept when switching threads, and a running
answer keeps streaming.

The chat buffer's text is the transcript (`ask.render`): `## You` and
`## Claude` headers, which `ask.input` reads the question under and `]]`
jumps between. Everything else is extmarks drawn by `ask.decorations` (pure)
and `decorate`: header labels overlaid on the `##` lines, the anchored code
as virtual lines under the title, the usage at the end of each answer's
header, and, in their own namespace, the hint on an empty input line and
the status line (spinner, last tool) of a running answer. The chat window
sets `conceallevel=2` and the buffer starts treesitter markdown, so `code`
and emphasis lose their markup and code sketches are highlighted.

## Tests

`tests/run.lua` is a small `describe`/`it`/`assert` runner run by
`nvim -l`. UI tests drive Neovim headless on the demo repo built by
`fixtures/make-demo-repo.sh` (fixed authors and dates, so commit ids are
stable). They assert on buffer lines, extmarks, folds, floats and the files
written. `gh` and `claude` are stubbed on `PATH`: the `claude` stub replays
`fixtures/chat-stream.jsonl`. `tests/docs_spec.lua` checks that the README,
`:help purr` and the skills mention every key, subcommand and CLI command,
and that the skill's example guide validates.

Headless caveats: `feedkeys` doesn't fire `CursorMoved`, so tests fire it
by hand, and `redrawstatus` is skipped when there's no UI.

## Follow-ups

Ideas that fit the design but aren't built yet:

- **Comments that follow the code.** Anchors are line numbers. Storing the
  anchored lines' text and re-finding the nearest match on open would keep
  comments in place while an agent edits. Small to medium.
- **PRs that aren't checked out.** An opt-in throwaway worktree under
  `.purr/pr-<n>/wt` would remove the need for `gh pr checkout`. Small.
- **Commit ranges** (`:Purr a..b`) and stepping commit by commit. Small.
- **Other chat CLIs.** The chat runs `claude`; another agent CLI needs its
  own args and stream parser in `ask.lua`. Medium.
- **Lazy syntax highlighting** per file as it comes into view, if large
  diffs feel slow. Small.
- **Side-by-side `topfill`.** Virtual lines scrolled half off the top can
  differ by a few rows between the two sides until the next scroll.
