# purr

**PUll Request Reviewer: GitHub-style code review inside Neovim, for your own
changes, a branch or a PR, with optional AI guides from any agent.**

[![CI](https://github.com/hqazi/purr/actions/workflows/ci.yml/badge.svg)](https://github.com/hqazi/purr/actions/workflows/ci.yml)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)
![Neovim](https://img.shields.io/badge/Neovim-0.10%2B-57A143?logo=neovim&logoColor=white)

purr brings GitHub's "Files changed" tab into the checkout you already have
open. You review in the **real files**, with the diff drawn over them, so
your LSP, explorer and pickers keep working. AI is optional: any tool can
write a **guide** (an overview, a reading order and inline findings), and
purr follows it when it's there.

## Features

- **Uncommitted changes, a branch or a GitHub PR.** A PR or branch that
  isn't checked out opens in a throwaway worktree, in its own tab page.
- **The real files**, with added lines tinted and removed lines as virtual
  lines; or **side by side** with the base version in diff mode.
- **Viewed marks** and **inline comments** (`issue`, `suggestion`,
  `question`, `note`, `praise`) on a line, a range, a removed line or a file.
- **Ask Claude** about a line in a side chat, on your own `claude` CLI login.
- **Post to GitHub** as one review, and see the PR's own threads on their
  lines.
- **Hand off to agents** through a small CLI and two Claude Code skills.
- **No dependencies:** pure Lua and a bash CLI; purr handles no credentials.

## Install

Neovim **0.10+** and git. Optional: [`gh`](https://cli.github.com), logged
in, for PRs and posting; the
[`claude`](https://docs.anthropic.com/en/docs/claude-code) CLI, logged in,
for chats and guides. `:checkhealth purr` shows what purr found.

[lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "hqazi/purr",
  cmd = "Purr",
  keys = { { "<leader>pr", "<cmd>Purr home<cr>", desc = "purr" } },
  build = 'mkdir -p ~/.local/bin && ln -sf "$PWD/bin/purr" ~/.local/bin/purr',
  opts = {},
}
```

The `build` step links the CLI for agents (`bin/purr`) into
`~/.local/bin`; drop it if you don't want the CLI. With
[vim-plug](https://github.com/junegunn/vim-plug) (`Plug 'hqazi/purr'`), or a
clone in `~/.local/share/nvim/site/pack/plugins/start/purr`, link it
yourself:

```sh
ln -sf /path/to/purr/bin/purr ~/.local/bin/purr
```

`setup()` is optional ([Configuration](#configuration)).

## Quick start

1. `:Purr home` (or `<leader>pr`): pick your changes, a branch or a PR and press `<CR>`.
2. `]]` / `[[` step through the changes in review order; `<localleader>o` shows the overview.
3. `<localleader>c` comments, `<localleader>a` asks Claude, `<localleader>v` marks the file viewed.
4. `:Purr submit` posts the review to a PR, or an agent reads it with `purr comments`.
5. `:Purr close` ends the session; `g?` lists every key on the way.

![Reviewing PR #7: :Purr 7 opens the overview, then the code with the diff over it; stepping through changes, a comment, a question to Claude, marking the file viewed, which opens the next one, and the overview again](docs/demo.gif)

<sub>A PR review on the generated demo repo: `:Purr 7` opens the overview, `]]` steps through the changes, `<localleader>c` comments, `<localleader>a` asks Claude, `<localleader>v` marks the file viewed and opens the next.</sub>

To try it without touching a real project, build the demo repo:
`make demo DIR=/tmp/purr-demo`, then `cd /tmp/purr-demo` and run `:Purr`.

## Usage

```vim
:Purr                 " uncommitted changes (the current branch on a clean tree)
:Purr feature/x       " a local branch against the default branch
:Purr 123             " a PR: 123, #123, owner/repo#123 or a URL
:Purr --base main     " everything on this branch so far, committed or not
:Purr home            " the dashboard
:Purr guide           " with a review open: Claude writes its guide in the background
```

Review state lives in `.purr/<key>/` at the top of the checkout, which purr
adds to the repo's `info/exclude`. A PR or branch that isn't checked out is
reviewed in a detached worktree at `.purr/<key>/wt`, in a tab page of its
own; `:Purr close` keeps it for next time, and `:Purr clean` or `dd` in the
dashboard removes the review after a confirm that says what would be lost.
`setup({ worktree = false })` opens such targets read-only instead. See
`:help purr-worktree`.

### The dashboard

`:Purr home` opens a float with two tabs. **Reviews** (`:Purr reviews`)
lists what `:Purr` would open here, then every review in `.purr/` with its
progress, open comments, guide and worktree. **Pull requests**
(`:Purr prs`) lists the PRs waiting for your review, then your own.
`R` / `P` switch tabs, `<CR>` opens the row, `dd` removes a review, `D`
removes every review of a merged or closed PR, `r` refreshes and `q` closes.

![The dashboard over the editor: the Reviews tab with the branch checked out here, then two reviews, a PR and a branch, each with its progress, open comments and guide](docs/dashboard.png)

## Reviewing in the real files

![purr reviewing a branch in LazyVim: the explorer on the left, the real file with a guide section box, an AI finding and a comment, and the Purr panel on the right](docs/screenshot.png)

Your explorer stays on the left, the code is in the middle and the **Purr
panel** is on the right. The panel shows one view at a time, named on its
winbar: `files` (the review list, or the guide's sections), `comments` (the
current file's comments and findings) or `chat`. `<Tab>` cycles the views,
`<CR>` opens the item under the cursor and `q` hides the panel.

The **overview** (`<localleader>o` or `:Purr overview`) is a float over the
review with the whole picture: the guide's summary, decisions, findings and
sections, the PR description or commits, your open comments and the PR's
open threads on GitHub. `<CR>` on an item closes it and goes there.

![The overview, a float over the review: the target, the AI summary and diagram, decisions, findings, a flow and the sections in reading order](docs/overview.png)

Keys on changed files, buffer-local while a session is open. Most are
`<localleader>` and a letter (`\` by default); `setup({ prefix = "<leader>r" })`
moves them all. `g?` lists them.

| Key | Does | Command |
|---|---|---|
| `]]` / `[[` | next / previous change, on into the next / previous file in review order | `:Purr next` / `:Purr prev` |
| `]n` / `[n` | next / previous comment or finding | |
| `<localleader>v` | toggle viewed, open the next unviewed | `:Purr viewed` |
| `<localleader>d` | the diff on / off | `:Purr overlay` |
| `<localleader>s` | inline ↔ side by side | `:Purr layout` |
| `<localleader>c` / `<localleader>C` | comment on the line or selection / the file | `:[range]Purr comment[!]` |
| `<localleader>h` / `<localleader>H` | collapse / expand the nearest box / all boxes | `:Purr collapse[!]` |
| `<localleader>a` / `<localleader>A` | ask Claude (`A`: the stronger model) | `:[range]Purr ask[!]` |
| `<localleader>o` | the overview | `:Purr overview` |
| `<localleader><Tab>` | show / hide the panel | `:Purr panel` |
| `g?` | every purr key, in a float | |

In the chat, `<C-c>` stops an answer and `H` shows the chat history. More
commands: `:Purr chat`, `:Purr threads` (chats in the quickfix list),
`:Purr comments` (open comments in the quickfix list), `:Purr refresh`. The
floats, the chat and the prefix rules are in `:help purr`.

![A chat about two selected lines in the Purr panel, next to the file with its AI finding](docs/chat.png)

**Side by side.** `setup({ layout = "side_by_side" })`, `<localleader>s` or
`:Purr layout` opens a modified file's base version, read-only, on the left,
both windows in Neovim's diff mode with comment boxes on each side
(`:help purr-layout`).

![Side by side: the base version on the left, the real file with its boxes on the right, and the panel's comments view](docs/side-by-side.png)

**GitHub threads.** A PR fetches its review threads and conversation with
`gh` in the background. Other reviewers' threads show on their lines next to
your comments, read-only: reply and resolve on GitHub
(`:help purr-github`). `setup({ github = false })` turns this off.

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

- **A guide** (`guide.json`) adds a summary, decisions, flows, a reading
  order in sections and findings. An agent runs `purr context`, writes the
  guide as one JSON document and pipes it to `purr guide`, which fills in
  what it can, checks it and writes it only when it has no errors.
- **`:Purr guide [model]`** writes one from Neovim: a background
  `claude -p` run (`guide_model`, `opus` by default) with read and search
  tools only, and a progress window you can hide with `q`. A PR opened
  without a guide offers to write one.
- **Comments** are written by purr to `comments.md`. An agent fixes the code
  and runs `purr resolve <id> "<what it did>"`, or answers with
  `purr reply <id> "<answer>"`; the note shows under the comment in Neovim.
- An open review watches `.purr/<key>/`, so what an agent writes shows up
  right away.

The formats are in [docs/agents.md](docs/agents.md), so any LLM or script
can take part; the details are in `:help purr-comments` and
`:help purr-guide`.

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

Both skills need the `purr` CLI on your `PATH` ([Install](#install)).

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
