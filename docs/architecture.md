# Architecture

How purr is put together, and the decisions behind it. Read this before
changing anything non-trivial. For the file formats, see
[agents.md](agents.md).

## Principles

- **Simple over complete.** One user, one checkout, no server, no config
  files; `setup()` takes a few options. If a feature needs more than a small
  module, leave it out and add it to [Follow-ups](#follow-ups).
- **No agent needed to review.** The user starts every review. An agent only
  reads or writes files under `.purr/` and may run `purr`. When purr runs an
  agent itself (a chat, a guide), it hands it everything that would need a
  shell (the diff, the target), so the agent gets read and search tools only.
- **Files are the contract, the CLI is the way in.** purr owns
  `review.json` and `comments.md`; `guide.json` is the guide producer's.
  Agents go through `bin/purr`: `purr context` to learn the review,
  `purr guide` to submit a guide (one JSON document, checked before it is
  written), `purr resolve` / `purr reply` to answer comments. Every guide goes
  through the same submit path (`guide.submit`: merge, expand, check),
  `:Purr guide` included; a guide written straight to the file is checked on
  load and by `purr validate`. There is no server: an open session watches
  `.purr/<key>/` and refreshes when a file changes there.
- **The real files are the only view.** You review in the buffers you
  already use, with your LSP, explorer and pickers: the diff is drawn over
  them inline, or side by side with the base version.
- **No dependencies, no credentials.** Pure Lua on the Neovim API, bash for
  `bin/purr`. GitHub goes through `gh` and chats through `claude`, each with
  the user's own login.
- **Token efficiency.** Chat prompts carry only what's needed to start; the
  agent reads the rest itself.

**Non-goals:** a web UI or standalone TUI, hosts other than GitHub,
checking out branches in the user's checkout, replying to existing GitHub
threads.

## History

purr began as `prr`, an agent-first PR reviewer. A skill fetched the PR,
made a worktree under `~/.local/share` and wrote a `review.json`, and only
then could Neovim open it. That needed many agent permissions, couldn't
review anything without a PR and an AI pass, and left worktrees that were
hard to find. The current design turns that around: the user reviews on
their own in the checkout they have open, and AI is an optional guide that
any tool can write. A target that isn't checked out does get a worktree
again, but purr makes it on `:Purr`, keeps it next to the review's files in
`.purr/<key>/wt`, lists it in the dashboard (`:Purr home`) and removes it
with the review.

A diff tab (one generated buffer with every file, a file tree, unified or
side-by-side layout, treesitter colours) survived from `prr` next to the
real files for a while. Two views meant two renderers and a second code
path through comments, the tree, the overview and chats; it was removed and
its side-by-side layout moved into the real files.

## Module map

```
bin/purr                 bash CLI → nvim -l lua/purr/cli.lua
plugin/purr.lua          :Purr command and completion
lua/purr/init.lua        setup(), defaults, session start/close, :Purr dispatch (one table, M.commands)
lua/purr/target.lua      parse targets (pure), resolve base/head, gh pr view
lua/purr/git.lua         diff parsing (pure) + git calls
lua/purr/store.lua       .purr paths, exclude entry, target/review/threads I/O, the review list
lua/purr/guide.lua       guide decode + validate (pure), submit (expand shorthand, merge), review order, sections, steps
lua/purr/context.lua     `purr context`: the review in a few lines for an agent (pure)
lua/purr/model.lua       viewed marks: file and section hashes, roll-up (pure)
lua/purr/hl.lua          every Purr* highlight group (hl.setup, one ColorScheme autocmd), colour helpers: blend, tint
lua/purr/util.lua        small UI helpers: apply_hls, plural, now
lua/purr/overlay/        the review view (`require("purr.overlay")` re-exports the parts):
  init.lua               state, start / stop, mark (boxes), code_win, open_file, comments
  marks.lua              tints, removed blocks, changes, line mapping (pure)
  split.lua              side by side: the base window, diff mode, padding
  nav.lua                ]] / [[, guide steps and the section box, viewed
  keys.lua               the file keys, the g? help, mapping and unmapping
lua/purr/panel.lua       the Purr panel: files / comments / chat views
lua/purr/tree.lua        file / section tree for the panel (build is pure)
lua/purr/overview.lua    the overview, a centred float over the review
lua/purr/dashboard.lua   :Purr home / reviews / prs: the reviews and PRs float (build is pure)
lua/purr/comments.lua    comment model (pure), boxes, floats, comments.md
lua/purr/ask.lua         chats: what callers require; reads each name from chat/*
lua/purr/chat/prompt.lua chats, pure: prompt, claude args, stream parser, transcript, decorations
lua/purr/chat/ui.lua     chats: threads, chat buffer, input, drawing, sending, :Purr threads
lua/purr/chat/history.lua the chat history in the panel
lua/purr/guidegen.lua    :Purr guide: prompt and JSON extraction (pure), the background claude run
lua/purr/submit.lua      GitHub review: payload (pure), submit buffer, gh api
lua/purr/github.lua      a PR's threads and conversation on GitHub: graphql query, parse (pure), the cache
lua/purr/cli.lua         bin/purr subcommands
lua/purr/health.lua      :checkhealth purr
skills/                  Claude Code skills (purr-guide, purr-address); purr-guide/guide.md is
                         also :Purr guide's instructions
fixtures/                demo repo builder, demo guide, recorded chat stream
tests/                   run.lua (tiny runner) + *_spec.lua, golden files
```

Highlight groups are all defined in `hl.setup()`, with `default` so themes
and the user win. It runs at session start (`overlay.start`), and a UI that
can show before one calls `hl.ensure()`; it creates the one `ColorScheme`
autocmd that defines them again. Add a new group there, not in a module.

Most modules start with a **pure part** (no Neovim UI, so it can be tested
directly), followed by the UI that uses it. Keep new logic in the pure part
where you can.

## How a session works

1. `init.prepare(cwd, words)` resolves the target (`target.resolve`), adds
   the exclude entry, adds or moves the review worktree when the target
   needs one ([Worktrees](#worktrees)), computes the diff (`git.diff`,
   untracked files included), writes `target.json`, then loads and
   validates the guide.
   `guide.order` puts `files` into review order, and `guide.sections` maps
   guide sections onto diff hunks. It has no UI; tests call it directly.
   `:Purr` uses `init.prepare_async`, the same steps with a PR's network
   part (`target.fetch_pr`: `gh pr view`, a fetch of a missing base or
   head) in the background; `target.resolve_pr` does the rest. The CLI and
   `:Purr refresh` stay synchronous.
2. `load` (in `init.lua`) adds `review` (from `review.json`),
   the viewed model, `from_disk` (whether head-side lines are the files on
   disk, i.e. the working tree or the checked-out commit) and the chat
   threads. The result is `require("purr").session`.
3. `overlay.start` attaches to every buffer of a changed file
   (`BufWinEnter`/`BufReadPost`) and opens the first file or guide step.
   `panel` opens on the right; for a PR, the overview's float on top.
4. Any change (a comment, a viewed mark, a dismissed finding) goes through
   `review.json`: re-read it, change it, write it, then
   `init.review_changed(review)` redraws the overlay and the panel. Re-reading first keeps
   a `purr resolve` that ran in between.
5. For a PR, `load` takes the last copy of its GitHub threads
   (`github.json`) and `init.fetch_github` fetches new ones in the
   background (on open and `:Purr refresh`), redrawing when they land. The
   overlay boxes threads like comments (`place_comments` in `overlay/init.lua`, kind `"github"`);
   outdated ones are only listed.
6. `init.watch` watches `.purr/<key>/` (`vim.uv` fs events) while the
   session is open. When `guide.json` or `review.json` changes and the new
   text is neither what the session last saw nor what this Neovim wrote
   (`store.written`), it came from an agent: `init.refresh` re-diffs and
   redraws, and a notification says which file changed.

**Viewed marks** store a hash of the file's diff (or, for a section, of its
hunks), so a file that changes after it was viewed shows as unviewed again.
Marking a section viewed rolls up: a file is viewed when every section
covering it is (`model.mark_section`).

**Review order.** `guide.order` produces the file order and
`guide.steps(sections)` the section-hunk order; `overlay.step_hunk` (`overlay/nav.lua`) walks
whichever applies.

## Worktrees

A session has two roots: `top`, where the code is, and `home`, the checkout
that holds `.purr/`. They are the same unless the target is a PR or branch
whose head isn't the commit checked out in `home` (`target.needs_worktree`).
Then `git.worktree` adds a detached worktree at `.purr/<key>/wt`, or moves
it to the new head when it is clean, and `top` is the worktree. Everything
under `.purr/` (review, threads, diff.patch, guide) goes through `home`, so
removing the worktree never loses comments and the CLI and agents find the
review in the main checkout. `store.home(top)` maps a worktree back to its
`home` and key, so `:Purr` and `bin/purr` run inside one act on its review.

`init.open` gives a worktree review a tab page with `:tcd` to the worktree
(`session.tab`); `:Purr close` closes it. The chat runs in the worktree with
`--add-dir` on `.purr/<key>/` for the diff. `store.clean` (`purr clean`)
runs `git worktree remove --force` and `prune` before deleting the
directory. In the editor (`:Purr clean`, the dashboard's `dd` and `D`) it
moves `.purr/<key>` to `.purr/.trash/`, runs `prune` and leaves the files to
a detached `rm -rf` of the trash: a monorepo's worktree takes seconds to
delete. A PR head that isn't local is
fetched as `refs/pull/<n>/head` from `origin`, without creating a branch.

## Real files

- `overlay.marks(f, side, n)` (pure, `overlay/marks.lua`) computes the tinted lines and the
  removed blocks. A removed run shows as virtual lines above its
  replacement, or below the preceding line for a pure deletion. Tints are
  `line_hl_group` at priority 10, under everything else.
- Comment and finding boxes are virtual lines under their last line (a
  coloured `▎` bar and a tinted background, colours from `lua/purr/hl.lua`), built
  by `comments.lua` and placed by `overlay.mark`. In guide order the current section's
  box (`comments.section_box`) sits above its hunk; collapsed boxes are
  keyed `c:`, `f:` or `s:` plus the id on the session.
- `<CR>` on changed files opens the float on a box line and otherwise runs
  `normal! <CR>`. It is not an expr mapping: those run under textlock and
  can't open windows.
- **Keys** are buffer-local on changed files (`map_keys` on `BufWinEnter`,
  and scheduled after `FileType`: a filetype plugin that runs again on `:e`
  or `:set ft` maps its own `]]` over ours), removed from every buffer on
  `:Purr close`. A buffer-local mapping they shadow (a filetype's `]]`) is
  saved and put back then. Tests run without filetype plugins, so a spec
  fakes one with a `FileType` autocmd.
  `init.resolve_keys` (pure) turns `file_keys` and `prefix` into the keys
  actually mapped; read keys only through it. `g?` (`overlay.help`) lists
  them from `overlay.key_desc`. The bare `<Tab>` in the panel and chat is
  not a file key and never moves with the prefix.
- **The diff off** (`:Purr overlay`) keeps `overlay.change_marks` (pure):
  added lines `PurrAdded`, lines in a run that also removes lines
  `PurrChanged`, a sign before a pure removal. `]]` / `[[` stop at the first
  line of each such run (`overlay.change_lines`), not at diff hunks, which
  can hold several.
- **Collapse** acts on one box, `overlay.box_near`: the first box under the
  cursor line, else the section box or the box right above it, else the last
  box under the line before (the cursor can't sit on a virtual line).
- Removed files, and every file of a branch that isn't checked out, open
  as read-only `git show` buffers (`b:purr_file`, `b:purr_side`).
- Next, previous and opening files from the panel always target the code
  window (`overlay.code_win`), never the panel, the user's explorer or the
  side-by-side base window. A start screen (snacks dashboard, alpha,
  mini.starter) is replaced rather than split beside.

## The panel and the overview

The panel (one split, right of the code) shows `files`, `comments` or
`chat`. Its windows use `PurrPanelNormal` (linked to `NormalFloat`) so it
reads as a sidebar. `files` starts with a header (`tree.header`: target,
files or sections viewed, open findings and comments) and a blank line, so
every row below is shifted by `layout.offset`; `▸` marks the current file or
section and `panel.follow` redraws the tree when it changes. `comments` is `comments.file_list` (pure) for the current file;
`panel.follow` redraws it when the current file changes.

The overview is a dashboard, so it gets a large float rather than the
narrow panel: centred, about 80% of the editor like the dashboard, at most
`overview.max_width` text columns wide. The panel still owns its buffer and
redraws it with the other views; `overview.lua` keeps `{ win, prev }` (the
float and the window it was opened from). The float closes on `q`, the
overview key, before `<CR>` jumps, and whenever the cursor leaves it
(`WinLeave`, scheduled), so code never opens under it. Prose wraps to the
window, at most `overview.max_width` columns.

## The dashboard

`:Purr home` (and `:Purr reviews`, `:Purr prs` for a tab) is one centred
float, like `:Mason`: about 80% of the editor, at most 120 columns,
resized on `VimResized`. `dashboard.build(data, opts)` is pure: it turns
the gathered data (`here`, `reviews`, `prs`, the open session's key) into
lines, highlights and `rows`, the line → row map `<CR>`, `dd` and the
other keys act on. The float opens at once with `store.reviews` (JSON
reads) and the unsaved buffers; the git calls run in the background
(`git.run_async`) and redraw as each lands, since in a monorepo they take
seconds: "Here" is `git diff --name-only` and the untracked files in the
checkout (`checking…` until then), and each review row one `git diff
--name-only` (the total that `review.json`'s viewed marks are counted
against) and, for a worktree, a `git status` there (`⚠ edited`, and what
the `dd` / `D` confirms reuse). `render` keeps the cursor on its row as rows
land above it. A removal drops the rows instead of gathering again. The
PR list is `target.pr_list_async`, started on open and on `r`, with a
spinner (a `vim.uv` timer) until it lands; an answer for a closed or
refreshed dashboard is dropped. `<CR>` closes the float and calls
`init.open` with the row's words in the checkout that holds `.purr/`.
Removing the open review closes its tab page, and with it a float opened
there; the dashboard then opens again.

## Side by side

`layout = "side_by_side"` (or `:Purr layout`) keeps the real file as the
code window and adds a window on its left with the base version (a
`git show` buffer). `overlay.sync_split(win)` (`overlay/split.lua`) runs on every `BufWinEnter`
in an eligible window: a modified or renamed file's head opens or updates
the base window, anything else (an added or removed file, a file outside
the review, the overlay off) closes it. `state.syncing` guards against the
`BufWinEnter` that setting the base window's buffer fires.

- **Neovim's diff mode does the alignment.** Two files of different lengths
  can't share a plain `scrollbind`; `:diffthis` on both windows gives filler
  lines, scroll and cursor binding and `DiffText` word marks for free, and
  `:diffoff` restores the code window's options. The colours come from
  `winhighlight` (`DiffAdd:PurrAdded` on the head, `DiffAdd:PurrRemoved` on
  the base, `DiffText` → `Purr*Text`); the code window's own
  `winhighlight` is saved and restored.
- **No tints or removed blocks** on either side (`file_marks`): diff mode
  shows the changes. Each side draws its own comment boxes; file comments
  and the guide's file summary go on the head side.
- **Padding.** Virtual lines (boxes, the section box) are not part of diff
  mode's alignment, so `overlay.pad` counts them on each side by head line
  (`map_line` maps base lines over) and adds empty virtual lines on the
  other side, at the matching line, in `pad_ns`. A box inside a hunk can
  sit a few rows off until the hunk ends; the rows after it line up.
- Closing either window by hand (`WinClosed`) goes back to one window.

## Chats

The chat code is in `lua/purr/chat/`: `prompt.lua` (pure), `ui.lua` and
`history.lua`. The rest of purr requires `purr.ask`, a module with no code
of its own: its `__index` reads each name from `ui`, `history` then
`prompt`, so `ask.shown`, `ask.runs` and `ask.hist` read the state as it is
now. Below, `ask.x` names that module's `x` wherever it lives.

purr builds a short first prompt (guide summary and findings, the
files changed, the selected lines and the diff hunks on them), runs `claude -p` with
`--output-format stream-json`, parses the stream as it arrives and renders
it into the panel's chat buffer. Follow-ups use `--resume <session id>`. The session has no shell, so
before every question `ask.write_diff` writes the whole diff to
`.purr/<key>/diff.patch` and the first prompt names it; the agent reads or
greps it for anything outside the selection. A thread whose first prompt
didn't name it (`diff` unset on the thread) gets a one-line note before its
next follow-up. The
session is locked down: read and search tools only, user setting sources
only, `--strict-mcp-config`, no slash commands, `--max-turns 8`. Threads are
saved as `.purr/<key>/threads/T<n>.json` and marked with a sign on their
lines. A half-typed question is kept when switching threads, and a running
answer keeps streaming. `H` in the chat swaps the panel window's buffer for
the history (`ask.history_lines`, one row per thread); the panel's view stays
`chat`, so `chat_win` checks the window's buffer, not just the view.
`<CR>` in the chat follows the file reference under the cursor
(`ask.ref_at`, pure; `ask.open_ref`): a changed file opens as the review
shows it, any other from the code on disk or, without a worktree, the head
commit, at the cited line in the code window.

The chat buffer's text is the transcript (`ask.render`): an empty first
line, then `## You` and `## Claude` headers, which `]]` jumps between, with
no blank lines between turns. It is never modifiable by the user
(`buftype=nofile`; purr lifts `modifiable` only while it writes). A
finished answer's tool calls are folded into one line
(`ask.tools_summary`, from the tool names saved on the answer as `tools`);
a running answer shows them one by one. Everything else is drawn: the
thread's title on the panel's winbar after the views (`panel.winbar`
asks `ask.title`, cut to the window's width), and extmarks from
`ask.decorations` (pure) and `decorate`: the anchored code as virtual
lines above the first turn, under the empty first line (virtual lines
*above* a buffer's first line only show once you scroll past it, and
virtual lines hanging *below* that empty line, together with the turns'
gaps, made Neovim 0.13 segfault in `decor_virt_lines` when a chat window's
cursor moved, so every block of virtual lines sits above a header), header
labels overlaid on the `##` lines with a blank virtual line above each
turn, the
questions' rows tinted (`PurrChatYouBg`, `PurrChatYou` mixed into `Normal`
with `hl.tint`), the usage at the end of each answer's header, and,
in its own namespace, the status line (spinner, last tool) of a running
answer. The chat window sets `conceallevel=2` and the buffer
starts treesitter markdown, so `code` and emphasis lose their markup and
code sketches are highlighted.

The question is typed in a separate **input window**: a split under the
panel window (`panel.input_win`, 3 to 10 rows, fitted to its text) with a
scratch buffer that `ask.lua` owns (`ask.input_buf`: its keys, the
placeholder, the winbar). The panel owns the layout: `panel.show` opens the
input when the `chat` view shows a thread and closes it for any other view,
the history, `hide` and a panel window closed by hand (`WinClosed`).
`panel.win()` is still the main panel window; `panel.is_panel` covers both,
so `overlay.code_win` never picks the input. The input buffer is shared by
the threads: switching threads moves its text into `ask.drafts` and back.
A redraw or streamed chunk moves only the windows whose cursor was on the
transcript's last line (`following`), so a reader who scrolled back keeps
their place; sending a question moves every chat window to the end.

## Writing the guide

`:Purr guide [model]` (`guidegen.lua`) runs `claude -p` in the background
with the same lock-down as a chat (`ask.args` with `max_turns =
guidegen.MAX_TURNS`, 40, and its own rules): read and search tools only,
user settings, no MCP, no slash commands, cwd `session.top`, `--add-dir` on
`.purr/<key>/` in a worktree review. `ask.write_diff` writes the whole diff
first, and the prompt (`guidegen.prompt`, pure) holds the target, the PR
title and body, base and head, the files changed, the diff's path and the
instructions from `skills/purr-guide/guide.md`, read from the runtimepath so
the skill and purr share one text.

The answer is the guide JSON: `guidegen.extract` takes the last
`` ```json `` block, or the whole answer when it is bare JSON.
`guide.check_text` (what `guide.load` uses) validates it against the
session's files. Valid: purr writes `guide.json` and calls `init.refresh()`,
which keeps every window on its buffer and line; only the panel and boxes
change. Errors: the same session is resumed once with the error list
(`guidegen.retry_prompt`); a second failure goes to `guide.rejected.json`.
One run at a time (`guidegen.run`); its progress (spinner, last tool) is on
the panel's statusline (`guidegen.status`). `:Purr close`, a new session and
`VimLeavePre` stop it, and an answer that arrives for a closed session is
dropped.

## Tests

`tests/run.lua` is a small `describe`/`it`/`assert` runner run by
`nvim -l`. UI tests drive Neovim headless on the demo repo built by
`fixtures/make-demo-repo.sh` (fixed authors and dates, so commit ids are
stable). They assert on buffer lines, extmarks, folds, floats and the files
written. `gh` and `claude` are stubbed on `PATH`: the `claude` stub replays
`fixtures/chat-stream.jsonl`; the guide tests build their stream around
`fixtures/demo-guide.json`. `tests/docs_spec.lua` checks that the README,
`:help purr` and the skills mention every key, subcommand and CLI command,
and that the skill's example guide validates.

Headless caveats: `feedkeys` doesn't fire `CursorMoved`, so tests fire it
by hand, and `redrawstatus` is skipped when there's no UI. Windows stay 80
columns wide whatever `columns` says, so `tests/run.lua` sets a 30-column
panel to leave the code window room.

## Follow-ups

Ideas that fit the design but aren't built yet:

- **Guide run vs. another producer.** `:Purr guide` asks before replacing
  a `guide.json` when it starts, not again when its answer lands; a guide
  another tool wrote in between is replaced. Small.

- **Comments that follow the code.** Anchors are line numbers. Storing the
  anchored lines' text and re-finding the nearest match on open would keep
  comments in place while an agent edits. Small to medium.
- **Commit ranges** (`:Purr a..b`) and stepping commit by commit. Small.
- **Other chat CLIs.** The chat runs `claude`; another agent CLI needs its
  own args and stream parser in `chat/prompt.lua`. Medium.
- **Word diff inline.** Side by side gets changed words from diff mode;
  inline could mark them on an added line that replaces a removed one.
  Small.
- **Side-by-side box alignment inside a hunk.** Padding lines up the rows
  after a hunk, not a box inside one; placing the pad after the other
  side's filler lines would fix it. Small.
