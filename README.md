# purr

**PUll Request Reviewer: GitHub-style code review inside Neovim, for your own
changes, a branch or a PR, with optional AI guides from any agent.**

[![CI](https://github.com/hqazi/purr/actions/workflows/ci.yml/badge.svg)](https://github.com/hqazi/purr/actions/workflows/ci.yml)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)
![Neovim](https://img.shields.io/badge/Neovim-0.10%2B-57A143?logo=neovim&logoColor=white)

purr brings GitHub's "Files changed" tab into the checkout you already have
open. You review in the **real files**, with the diff drawn over them, so
your LSP, explorer and pickers all keep working. Step through the change in
review order, mark files viewed, leave inline comments, ask Claude about a
line, and then post the comments to GitHub or hand them to a coding agent.

AI is optional. Any tool can write a **guide** to a known path: an overview,
a reading order in sections (ordered by risk, not by file name) and inline
findings. `:Purr guide` writes one from Neovim with your `claude` CLI, or any
other tool can. When a guide is there, purr shows it and follows its order.
When it isn't, purr works the same way.

![Reviewing PR #7: :Purr 7 opens the overview, then the code with the diff over it; stepping through changes, a comment, a question to Claude, marking the section viewed, and the overview again](docs/demo.gif)

<sub>A PR review in LazyVim: `:Purr 7` fetches the PR into a worktree and opens the overview, `<localleader>o` goes into the code, `]]` steps through the changes, `<localleader>c` comments, `<localleader>a` asks Claude, `<localleader>v` marks the section viewed and opens the next one. The PR is the generated demo repo.</sub>

## Features

- **Three kinds of target:** uncommitted changes (untracked files included),
  a local branch, or a GitHub PR (`123`, `#123`, `owner/repo#123` or a URL).
- **No checkout dance:** a PR or branch that isn't checked out opens in a
  throwaway worktree, in a tab page of its own; your branch stays put.
- **Review in the real files:** added lines are tinted, removed lines show
  as virtual lines, and every buffer of a changed file gets the overlay
  however you opened it.
- **Inline or side by side:** one setting (or `:Purr layout`) puts the base
  version in a window on the left, in Neovim's diff mode, with changed words
  marked.
- **Viewed marks** like GitHub's: a file that changes after you viewed it
  shows as unviewed again.
- **Inline comments** with types (`issue`, `suggestion`, `question`, `note`,
  `praise`) on a line, a range, a removed line or a whole file.
- **Ask Claude** about a line or selection in a side chat. It runs on your
  own `claude` CLI login, read-only, and starts with a short prompt so it
  uses few tokens.
- **Post to GitHub** as one review (Approve, Comment or Request changes),
  with a check that the PR head hasn't moved.
- **See the PR's discussion on GitHub:** other reviewers' threads show on
  their lines next to your comments (resolved ones as one dim line), and
  the overview lists the open threads and the conversation. Read-only.
- **Hand off to agents** through a small CLI: `purr context` to learn the
  review in a few lines, `purr guide` to submit a guide, `purr comments` to
  read your comments, and `purr resolve` to mark a comment done with a note you see in
  Neovim.
- **AI guides from any tool:** `:Purr guide` writes one in the background
  with your `claude` CLI (read-only, no `gh` or shell to approve); or use a
  documented `guide.json`, a validator and two ready-made Claude Code skills.
- **No dependencies:** pure Lua and a small bash CLI. purr never handles
  credentials.

## Requirements

- Neovim **0.10+** and git.
- Optional: [`gh`](https://cli.github.com), logged in, for PR targets and
  posting reviews.
- Optional: the [`claude`](https://docs.anthropic.com/en/docs/claude-code)
  CLI, logged in, for chats and `:Purr guide`.

Run `:checkhealth purr` to see what purr found.

## Installation

[lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "hqazi/purr",
  cmd = "Purr",
  opts = {},
}
```

[vim-plug](https://github.com/junegunn/vim-plug):

```vim
Plug 'hqazi/purr'
```

For built-in packages, clone into
`~/.local/share/nvim/site/pack/plugins/start/purr`.

`setup()` is optional; call it only to change the defaults
([Configuration](#configuration)).

**CLI for agents (optional).** Put `bin/purr` on your `PATH`, for example
with lazy.nvim's checkout:

```sh
ln -s ~/.local/share/nvim/lazy/purr/bin/purr ~/.local/bin/purr
```

## Quick start

```vim
:Purr                 " uncommitted changes (the current branch on a clean tree)
:Purr feature/x       " a local branch against the default branch
:Purr 123             " a PR
:Purr home            " the dashboard: what you can review here, your reviews, your PRs
:Purr --base main     " everything on this branch so far, committed or not
:Purr guide           " with a review open: Claude writes its guide in the background
```

`:Purr` opens the first changed file in review order with the overlay on,
and the **Purr panel** on the right. A PR opens on the **overview** first, a
dashboard in its own tab page; `<localleader>o` goes back and forth. Then:

1. `]]` / `[[` step through the changes, file after file in review order
   (with a guide's sections, section hunk after section hunk).
2. `<localleader>c` comments on the line or the selection; `<localleader>v`
   marks the file viewed and opens the next unviewed one.
3. `<localleader>a` asks Claude about the line; the answer streams into the
   panel.
4. `:Purr submit` posts the review to a PR, or an agent picks the comments
   up with `purr comments`.
5. `:Purr close` ends the session.

Review state lives in `.purr/<key>/` at the top of the checkout. purr adds
`.purr/` to the repo's `info/exclude` file, so it never shows in
`git status`. `:Purr clean` deletes it, after a confirm that says when
unsaved buffers or uncommitted edits in a review worktree would be lost.

### PRs and branches that aren't checked out

When the PR or branch you name isn't the commit checked out, purr adds a
detached git worktree at `.purr/<key>/wt` (fetching the PR head from
`origin` if it's missing) and opens the review in a new tab page whose
directory is the worktree. Pickers, `:grep` and your LSP in that tab see the
reviewed code; your own branch and uncommitted work are untouched. No local
branch is created.

- `:Purr close` closes the tab and keeps the worktree, so `:Purr 123` later
  opens straight away. If the PR moved on, the worktree moves to the new
  head (unless you edited files in it).
- The dashboard (`:Purr home`, below) lists every review in `.purr/`;
  `dd` there removes one after a confirm: the worktree and the review's
  comments and chats together.
- The worktree has only what git tracks: no `node_modules`, build output or
  `.env`. Install dependencies there if your LSP needs them.
- Some language servers index ignored directories; if yours picks up the
  copy under `.purr/`, add `.purr` to its excludes.
- `setup({ worktree = false })` turns this off: such targets then open as
  read-only buffers, without LSP.

### The dashboard

`:Purr home` opens a float with two tabs. **Reviews** (also `:Purr reviews`)
lists under "Here" what `:Purr` would open (uncommitted changes, the current
branch against the default one, with their file counts), then every review in
`.purr/`: files viewed, open comments, whether it has a guide, a worktree, a
merged or closed PR, `⚠ edited` / `⚠ unsaved` when removing it would lose
work, and when it was last opened; `▸` marks the open one. **Pull requests**
(also `:Purr prs`) lists the PRs that wait for your review, then your own,
from `gh pr list` in the background, marking those you already have a
review of.

```
╭──────────────────────────────── purr ────────────────────────────────╮
│  [R] Reviews (3)   [P] Pull requests (5)           g? help   q close │
│                                                                      │
│  Here                                                                │
│    uncommitted changes               4 files                         │
│    feature/notebook-members vs main  7 files                         │
│                                                                      │
│  Reviews                                                             │
│  ▸ PR #42  Authorise notebook reads  3/7 viewed · 2 open · guide     │
│      worktree · opened 2h ago                                        │
│    branch feature/x                  0/4 viewed                      │
│    PR #38  Old migration             merged · ⚠ edited               │
│                                                                      │
│  <CR> open   dd remove   D remove merged/closed   r refresh          │
╰──────────────────────────────────────────────────────────────────────╯
```

Keys in the dashboard: `R` / `P` (or `<Tab>`) switch tabs, `<CR>` opens the
row, `dd` removes a review (after a confirm that says what would be lost),
`D` removes every review of a merged or closed PR in one confirm, `r`
refreshes, `g?` lists the keys and `q` or `<Esc>` closes.

To try it without touching a real project, build the demo repo:
`make demo DIR=/tmp/purr-demo`, then `cd /tmp/purr-demo` and run `:Purr`.

## Reviewing in the real files

![purr reviewing a branch in LazyVim: the explorer on the left, the real file with a guide section box, an AI finding and a comment, and the Purr panel on the right](docs/screenshot.png)

The layout is your own explorer on the left, the code in the middle and the
Purr panel on the right. The panel shows one view at a time: `files` (the
review list, or the guide's sections), `comments` (the current file's
comments and AI findings, in line order) or `chat`, named on its winbar
(a file's open comments and findings show as `●2`). `<Tab>` cycles the
views, `q` hides the panel and `<CR>` opens the item under the cursor in the
code window: a file, or the line of a comment or finding.

The **overview** is a dashboard of the whole review in a tab page of its
own: the target, the guide's summary, decisions, findings, flows and
sections, the PR description or commits, your open comments and, for a PR,
the unresolved threads and the conversation on GitHub.
`<localleader>o` (or `:Purr overview`) switches between it and the review;
in the overview `<CR>` opens the item under the cursor in the review and `q`
goes back.

**GitHub threads.** A PR fetches its review threads and conversation with
one `gh api graphql` call when it opens and on `:Purr refresh`, in the
background, and keeps the last copy in `.purr/pr-<n>/github.json`, so the
next review shows them at once. An open thread is a box on its line
(`GitHub · @author · 2 replies`, the first comment and each reply's first
line); a resolved one is one dim line; `<localleader>h` collapses it like
any box. `<CR>` on it opens the whole thread in a float, and `o` there opens
it on GitHub. A thread whose code has changed since (outdated) is listed in
the panel and the overview but not drawn. purr only reads them: reply and
resolve on GitHub. `setup({ github = false })` turns this off.

![The overview: the target, the AI summary and diagram, decisions, findings, a flow, the sections in reading order and your open comments](docs/overview.png)

Keys on changed files, buffer-local while a session is open (they shadow
your own mappings of the same keys there until `:Purr close`). Most are
`<localleader>` and a letter (`\` by default, and in LazyVim). `g?` lists them
all. Many also have a `:Purr` subcommand that works from any window:

| Key | Does | Command |
|---|---|---|
| `]]` / `[[` | next / previous change, on into the next / previous file (or section hunk) in review order | `:Purr next` / `:Purr prev` |
| `]n` / `[n` | next / previous comment or finding | |
| `<localleader>v` | toggle viewed, open the next unviewed | `:Purr viewed` |
| `<localleader>d` | the diff on / off (off: only changed lines tinted) | `:Purr overlay` |
| `<localleader>s` | inline ↔ side by side | `:Purr layout [inline\|side_by_side]` |
| `<localleader>c` / `<localleader>C` | comment on the line or selection / on the file | `:[range]Purr comment[!]` |
| `<CR>` | on a comment or finding box: open its float | |
| `<localleader>h` / `<localleader>H` | collapse / expand the box nearest the cursor (comment, finding, guide section) / all boxes | `:Purr collapse[!]` |
| `<localleader>a` / `<localleader>A` | ask Claude (`A`: the stronger model) | `:[range]Purr ask[!]` |
| `<localleader>o` | the overview, in its own tab, or back to the review | `:Purr overview` |
| `<localleader><Tab>` | show / hide the panel | `:Purr panel [files\|comments\|chat]` |
| `g?` | a float with every purr key (also in the panel); `q` or `<Esc>` closes it | |

The bare `<Tab>` inside the panel and the chat cycles their views; only the
toggle above is on the prefix.

**Changing the prefix.** All the keys that start with `<localleader>` follow
one option: `setup({ prefix = "<leader>r" })` makes them `<leader>rv`,
`<leader>rc` and so on. In `file_keys` a bare key (`viewed = "v"`) goes after
the prefix, while one that starts with `<`, `]` or `[`, or is longer than one
key, is used as written, so `viewed = "<localleader>v"` and `next_hunk = "]]"`
still work. If `\` is out of reach, LazyVim's own way is
`vim.g.maplocalleader = ","` in `lua/config/options.lua`. With which-key
installed, the prefix shows up as the group "purr" on changed files.

More commands: `:Purr home`, `:Purr reviews` and `:Purr prs` (the dashboard, above; a PR opened without a guide
offers to write one, see `guide` under Configuration), `:Purr guide [model]` (write the guide, below), `:Purr chat` (show or hide the chat), `:Purr threads` (chats
in the quickfix list), `:Purr comments` (open comments in the quickfix list),
`:Purr submit` (PR targets), `:Purr refresh`, `:Purr clean` and `:Purr close`.

In the comment float, `<C-t>` cycles the type and `<C-s>` or `:w` saves. In
the list float (`<CR>` on a box), `e` edits, `d` deletes and `x` resolves.
On an AI finding, `p` turns it into your own comment and `x` dismisses it.
The chat is a read-only transcript with an input box under it. Type the
question in the input and send it with `<CR>` (normal mode) or `<C-s>`
(insert or normal mode); `<CR>` in insert mode adds a line. The transcript
follows the answer while its cursor is on the last line; scroll up to read
and it stays put, `G` picks it up again. In the transcript, `<CR>` on a
file reference such as `app/authz.py:8` opens that file at that line in the
code window. In both, `<C-c>` stops a running answer and `H` switches to
the chat history (every chat in the review, newest last): `<CR>` on one
opens its lines in the code window and its chat in the panel; `H` goes
back.

![A chat about two selected lines in the Purr panel, next to the file with its AI finding](docs/chat.png)

### Inline or side by side

Inline (the default) draws the diff over the file: added lines tinted,
removed lines as virtual lines above where they were. With the diff off
(`<localleader>d`) only the changed lines stay tinted: green where lines
were added, orange where they replace removed ones, and a red sign where
lines were removed. Side by side opens a
modified file's base version, read-only, in a window on the left. Both
windows use Neovim's diff mode, so they scroll together and changed words
are marked, and each side shows its own comment boxes, padded to stay
aligned. Comment in the left window to comment on the base side. Added and
removed files show in one window, and closing either window goes back to
one.

Pick it with `setup({ layout = "side_by_side" })`, or switch during a
session with `<localleader>s` or `:Purr layout`.

![Side by side: the base version on the left, the real file with its boxes on the right, and the panel's comments view](docs/side-by-side.png)

## Agents: guides and comments

purr and agents only share files in `.purr/<key>/`, plus a small CLI:

```
purr context [target] [--json]    the target, guide and comments state, files and hunks (path#n)
purr guide [target] [--merge]     submit a guide on stdin: checked, then written; errors exit 1
purr validate [target]            check guide.json; errors exit 1
purr comments [target] [--json]   the open comments (--github: a PR's unresolved GitHub threads)
purr reply <id> <note>            answer a comment, leaving it open
purr resolve <id> [note]          mark one addressed, with a note
purr dir [target]                 print .purr/<key>
purr clean [target] [--force]     remove .purr/<key> (and its worktree); --force when it has uncommitted edits
purr open [target]                open Neovim with that review (`--print` shows the command)
```

- **A guide** (`guide.json`) comes from any tool. It adds a summary,
  decisions for the reviewer, flows, a reading order in sections and
  findings. An agent runs `purr context`, which prints in a few lines
  everything it needs to start: the target, where the code and the whole diff
  are, and each file changed with its hunks numbered (`app/policy.py#2`).
  It then writes the whole guide as one JSON document and pipes it to
  `purr guide`. purr fills in what it can (version, target, head, ids),
  expands hunk ids into line ranges, checks it and writes it only when it
  has no errors, so a broken guide never lands. `--merge` adds findings or
  sections to the guide that is there; `--check` checks without writing.
  A guide written straight to the file is checked by `purr validate`.
- **GitHub threads.** For a PR, `purr comments --github` prints the
  unresolved review threads from GitHub (fetched afresh, or the last copy
  when `gh` fails), and `purr context` counts them.
- **An open review follows along.** purr watches `.purr/<key>/`: a guide
  or reply an agent writes through the CLI shows up in Neovim right away,
  with no `:Purr refresh`.
- **`:Purr guide [model]`** writes the guide for the open review from
  Neovim: a background `claude -p` run (`guide_model`, `opus` by default;
  `:Purr guide sonnet` for another) with read and search tools only. purr
  gives it the target, the files changed and the whole diff, so it needs no
  `git`, `gh` or shell. You keep reviewing meanwhile. A **progress window**
  opens on the right (under the panel when it shows): a spinner, the model and
  the time so far, then a timestamped log of each file it reads, each search,
  what it says between steps, and the outcome. `q` hides it (the guide keeps
  going) and `:Purr guide` shows it again. The panel's status line shows the
  current step too. purr validates the answer, asks once for a fix if it
  has errors, then writes `guide.json` and redraws the panel and the boxes
  without moving your cursor. An answer that still fails is kept in
  `guide.rejected.json`. `:Purr guide` while one runs shows the progress
  window; with the window already showing, it offers to stop the guide; `:Purr close`
  stops it. For progress in your own statusline (the overview tab has no
  panel), `require("purr.guidegen").status()` returns the same text, or nil
  when no guide is being written. A PR opened without a guide offers one
  item per model, `guide_model` first.
- **Comments** are written by purr. An agent reads `comments.md` (or
  `purr comments --json`), fixes the code and runs
  `purr resolve <id> "<what it did>"`, or answers with
  `purr reply <id> "<answer>"`, which leaves the comment open for you to
  decide. The note shows under the comment in Neovim.

The formats are documented in [docs/agents.md](docs/agents.md), so you can
use any LLM or script.

### Claude Code skills

Two optional skills come with purr:

- **`purr-guide`**: "guide my changes / branch x / PR 123 for purr". Runs
  `purr context`, reads the diff and submits the guide with `purr guide`. It
  follows the same instructions as `:Purr guide`
  (`skills/purr-guide/guide.md`). Permissions: `Bash(purr *)`,
  `Bash(git show*)` and `Bash(gh pr view*)`, plus read access.
- **`purr-address`**: "address my review". Reads `purr comments`, fixes
  each one and runs `purr resolve <id> "<note>"` (or `purr reply` to
  answer a question). Permissions:
  `Bash(purr *)` and the usual edit tools.

Install them as a Claude Code plugin:

```
/plugin marketplace add hqazi/purr
/plugin install purr@purr
```

Or symlink them yourself:

```sh
ln -s "$PWD/skills/purr-guide" "$PWD/skills/purr-address" ~/.claude/skills/
```

Both skills need the `purr` CLI on your `PATH` ([Installation](#installation)).

## Configuration

These are the defaults:

```lua
require("purr").setup({
  layout = "inline",     -- or "side_by_side"
  prefix = "<localleader>", -- the start of the keys below that are bare
  -- keys on changed files while a session is open ("" turns one off)
  file_keys = {
    next_hunk = "]]", prev_hunk = "[[", next_comment = "]n", prev_comment = "[n",
    viewed = "v", overlay = "d", layout = "s", comment = "c", comment_file = "C",
    ask = "a", ask_strong = "A", overview = "o", panel = "<Tab>", collapse = "h", collapse_all = "H",
    help = "g?",         -- bare keys go after `prefix`: viewed is <localleader>v
  },
  keys = { cancel = "<C-c>", history = "H" }, -- in the chat: stop the answer, the chat history
  panel_width = 70,      -- the Purr panel
  model = "sonnet",      -- chat model
  strong_model = "opus", -- chat model for <localleader>A / :Purr ask!
  claude = "claude",     -- the claude CLI
  guide_model = "opus",  -- :Purr guide
  guide = "ask",         -- a PR opened without a guide: "ask" offers to write one, "auto" does, false doesn't
  github = true,         -- a PR's review threads and conversation on GitHub (gh), fetched on open and :Purr refresh
  worktree = true,       -- a PR or branch that isn't checked out: review it in .purr/<key>/wt
})
```

See `:help purr` for everything.

### Colours

The diff tints are mixed from your theme's `Added`, `Removed` and `Changed`
colours into `Normal`'s background, so they show in any theme. Override a
group (in a `ColorScheme` autocmd, or after it) to change one; purr only
sets them with `default`.

| Group | Used for |
|---|---|
| `PurrAdded`, `PurrRemoved`, `PurrChanged` | added, removed and changed lines |
| `PurrAddedText`, `PurrRemovedText` | changed words in side by side |
| `PurrAddedNr`, `PurrRemovedNr`, `PurrChangedNr` | the number column of those lines |
| `PurrFiller` | the empty rows that line up side by side |
| `PurrDeletedSign` | the sign before removed lines (diff hidden) |
| `PurrPanelNormal` | the panel's background (default `NormalFloat`) |
| `PurrFindingBg_*`, `PurrCommentBg_*`, `PurrSectionBg` | the background of comment, finding and section boxes |
| `PurrDashTab`, `PurrDashTabActive` | the dashboard's tabs |
| `PurrDashTitle`, `PurrDashDim`, `PurrDashWarn` | the dashboard's headings, dim text and warnings (`⚠ edited`, merged, a `gh` error) |

## Limitations

- GitHub is the only host for PRs, through `gh`.
- Comments are anchored to line numbers, so they don't move when the code
  under them changes.
- Chats use the `claude` CLI only.

## Contributing

Issues and pull requests are welcome. Start with
[CONTRIBUTING.md](CONTRIBUTING.md), and see
[docs/architecture.md](docs/architecture.md) for how the code fits together.

## License

[Apache-2.0](LICENSE)
