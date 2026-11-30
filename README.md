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
findings. When a guide is there, purr shows it and follows its order. When it
isn't, purr works the same way.

![purr reviewing a branch: a guide section header, an AI finding and a comment over the real file, with the Purr panel on the right](docs/screenshot.png)

<sub>Reviewing the demo branch with a guide: the section header and why/check above the hunk, an AI finding, your own comment, and the panel listing the sections in reading order.</sub>

## Features

- **Three kinds of target:** uncommitted changes (untracked files included),
  a local branch, or a GitHub PR (`123`, `#123`, `owner/repo#123` or a URL).
- **Review in the real files:** added lines are tinted, removed lines show
  as virtual lines, and every buffer of a changed file gets the overlay
  however you opened it.
- **A diff tab** for the whole change at once: a file tree, unified or
  side-by-side layout, treesitter syntax colours and word-level diff.
- **Viewed marks** like GitHub's: a file that changes after you viewed it
  shows as unviewed again.
- **Inline comments** with types (`issue`, `suggestion`, `question`, `note`,
  `praise`) on a line, a range, a removed line or a whole file.
- **Ask Claude** about a line or selection in a side chat. It runs on your
  own `claude` CLI login, read-only, and starts with a short prompt so it
  uses few tokens.
- **Post to GitHub** as one review (Approve, Comment or Request changes),
  with a check that the PR head hasn't moved.
- **Hand off to agents** through plain files: `comments.md` for the agent to
  read, and `purr resolve` to mark a comment done with a note you see in
  Neovim.
- **AI guides from any tool:** a documented `guide.json`, a validator, and
  two ready-made Claude Code skills.
- **No dependencies:** pure Lua and a small bash CLI. purr never handles
  credentials.

## Requirements

- Neovim **0.10+** and git.
- Optional: [`gh`](https://cli.github.com), logged in, for PR targets and
  posting reviews.
- Optional: the [`claude`](https://docs.anthropic.com/en/docs/claude-code)
  CLI, logged in, for chats.
- Optional: treesitter parsers, for syntax colours in the diff tab.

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
:Purr 123             " a PR (check it out first: gh pr checkout 123)
:Purr --base main     " everything on this branch so far, committed or not
```

`:Purr` opens the first changed file in review order with the overlay on,
and the **Purr panel** on the right. Then:

1. `<leader>rn` / `<leader>rp` step through the files (or through the
   guide's sections).
2. `<leader>rc` comments on the line or the selection; `<leader>rv` marks the
   file viewed and opens the next unviewed one.
3. `<leader>ra` asks Claude about the line; the answer streams into the
   panel.
4. `:Purr submit` posts the review to a PR, or an agent picks the comments
   up with `purr comments`.
5. `:Purr close` ends the session.

Review state lives in `.purr/<key>/` at the top of the checkout. purr adds
`.purr/` to the repo's `info/exclude` file, so it never shows in
`git status`. `:Purr clean` deletes it.

To try it without touching a real project, build the demo repo:
`make demo DIR=/tmp/purr-demo`, then `cd /tmp/purr-demo` and run `:Purr`.

## Reviewing in the real files

The layout is your own explorer on the left, the code in the middle and the
Purr panel on the right. The panel shows one view at a time: `files` (the
review list, or the guide's sections), `overview` (the summary, findings,
PR description and your comments) or `chat`. `<Tab>` cycles the views, `q`
hides the panel and `<CR>` opens the item under the cursor in the code
window.

Keys on changed files, buffer-local while a session is open. Each one also
has a `:Purr` subcommand that works from any window:

| Key | Does | Command |
|---|---|---|
| `<leader>rn` / `<leader>rp` | next / previous file (or section hunk) in review order | `:Purr next` / `:Purr prev` |
| `<leader>rv` | toggle viewed, open the next unviewed | `:Purr viewed` |
| `<leader>rd` | overlay on / off | `:Purr overlay` |
| `<leader>rc` / `<leader>rC` | comment on the line or selection / on the file | `:[range]Purr comment[!]` |
| `<CR>` | on a comment or finding box: open its float | |
| `<leader>rh` / `<leader>rH` | collapse / expand the boxes (comments, findings, guide sections) on the line / all boxes | `:Purr collapse[!]` |
| `<leader>ra` / `<leader>rA` | ask Claude (`A`: the stronger model) | `:[range]Purr ask[!]` |
| `]n` / `[n` | next / previous comment or finding | |
| `<leader>ro` | the Overview in the panel | `:Purr overview` |
| `<leader>rD` | the diff tab at this line | `:Purr diff` |
| `<leader>r<Tab>` | show / hide the panel | `:Purr panel [files\|overview\|chat]` |

More commands: `:Purr chat` (show or hide the chat), `:Purr threads` (chats
in the quickfix list), `:Purr comments` (open comments in the quickfix list),
`:Purr submit` (PR targets), `:Purr refresh`, `:Purr clean` and
`:Purr close`.

In the comment float, `<C-t>` cycles the type and `<C-s>` or `:w` saves. In
the list float (`<CR>` on a box), `e` edits, `d` deletes and `x` resolves.
On an AI finding, `p` turns it into your own comment and `x` dismisses it.

## The diff tab

`:Purr diff` opens a tab with purr's file tree and one diff of every file,
for the whole change at once, removed files and renames.

| Key | Does |
|---|---|
| `]` / `[` | next / previous hunk |
| `}` / `{` | next / previous file |
| `]n` / `[n` | next / previous comment or finding |
| `r` | toggle viewed, jump to the next unviewed |
| `c` / `C` | comment on the line or selection / on the file |
| `<CR>` | open the comments float; on a header, fold |
| `a` / `A` | ask Claude (`A`: stronger model) |
| `<Tab>` / `<C-c>` | show / hide the chat; cancel an answer |
| `gd` `gD` `gI` `gr` `gy` `K` | jump to the real file here and run the key there (LSP works) |
| `gf` | open the real file at this line (`<C-o>` comes back) |
| `O` | file order ↔ guide order |
| `o` | the Overview |
| `s` | unified ↔ side-by-side |
| `x` / `X` | collapse / expand the boxes on the line / all boxes |
| `y` | copy the open comments as markdown |
| `S` | submit the review to GitHub |
| `R` | refresh |
| `?` | help |
| `q` | close the tab and return to the real file |

## Agents: guides and comments

purr and agents only share files in `.purr/<key>/`, plus a small CLI:

```
purr dir [target]                 print .purr/<key>
purr validate [target]            check guide.json; errors exit 1
purr comments [target] [--json]   the open comments
purr resolve <id> [note]          mark one addressed, with a note
purr clean [target]               remove .purr/<key>
```

- **A guide** (`guide.json`) is written by any tool and only read by purr.
  It adds a summary, decisions for the reviewer, flows, a reading order in
  sections and findings. Check it with `purr validate`.
- **Comments** are written by purr. An agent reads `comments.md` (or
  `purr comments --json`), fixes the code and runs
  `purr resolve <id> "<what it did>"`. The note shows under the comment in
  Neovim.

The formats are documented in [docs/agents.md](docs/agents.md), so you can
use any LLM or script.

### Claude Code skills

Two optional skills come with purr:

- **`purr-guide`**: "guide my changes / branch x / PR 123 for purr". Reads
  the diff, writes `guide.json` and validates it. Permissions:
  `Bash(purr *)`, `Bash(git diff*)`, `Bash(git log*)`, `Bash(git status*)`,
  `Bash(gh pr view*)`, `Bash(gh pr diff*)`, plus read access and write access
  to `.purr/`.
- **`purr-address`**: "address my review". Reads `purr comments`, fixes
  each one and runs `purr resolve <id> "<note>"`. Permissions:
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
  -- keys on changed files while a session is open
  file_keys = {
    next = "<leader>rn", prev = "<leader>rp", viewed = "<leader>rv", overlay = "<leader>rd",
    comment = "<leader>rc", comment_file = "<leader>rC", ask = "<leader>ra", ask_strong = "<leader>rA",
    overview = "<leader>ro", diff = "<leader>rD", panel = "<leader>r<Tab>",
    collapse = "<leader>rh", collapse_all = "<leader>rH",
    next_comment = "]n", prev_comment = "[n",
  },
  -- keys in the diff tab
  keys = {
    next_hunk = "]", prev_hunk = "[", next_file = "}", prev_file = "{", viewed = "r",
    toggle = "<CR>", open_file = "gf", overview = "o", refresh = "R", help = "?", close = "q",
    comment = "c", comment_file = "C", next_comment = "]n", prev_comment = "[n", copy = "y", submit = "S",
    order = "O", layout = "s", collapse = "x", collapse_all = "X",
    ask = "a", ask_strong = "A", chat = "<Tab>", cancel = "<C-c>",
  },
  -- diff-tab keys that jump to the real file and run there (LSP, pickers…)
  code_keys = { "gd", "gD", "gI", "gr", "gy", "K" },
  tree_width = 32,       -- file tree in the diff tab
  panel_width = 70,      -- the Purr panel
  model = "sonnet",      -- chat model
  strong_model = "opus", -- chat model for A / :Purr ask!
  claude = "claude",     -- the claude CLI
})
```

See `:help purr` for everything.

## Limitations

- GitHub is the only host for PRs, through `gh`.
- A PR has to be checked out (`gh pr checkout <n>`) to review it in the real
  files. purr never checks out branches or creates worktrees.
- Comments are anchored to line numbers, so they don't move when the code
  under them changes.
- Chats use the `claude` CLI only.

## Contributing

Issues and pull requests are welcome. Start with
[CONTRIBUTING.md](CONTRIBUTING.md), and see
[docs/architecture.md](docs/architecture.md) for how the code fits together.

## License

[Apache-2.0](LICENSE)
