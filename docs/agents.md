# purr for agents and tools

This page is for anyone who wants an LLM, a script or a CI job to work
with purr. purr and agents never call each other. They share a directory of
files, and agents go through a small CLI:

- `purr context` tells an agent what it needs to start, in a few lines;
- a **guide producer** submits the guide with `purr guide`, which checks it
  and writes `guide.json` (`:Purr guide` makes purr one more producer,
  through the same path);
- **purr** writes the reviewer's comments, and an agent reads them
  (`purr comments`) and answers them (`purr resolve`, `purr reply`).

An open review in Neovim watches the directory, so what an agent writes
through the CLI shows up there by itself. Agents never write purr's files.

The two Claude Code skills in [`skills/`](../skills) are worked examples:
[`purr-guide`](../skills/purr-guide/SKILL.md) is a guide producer with
detailed advice on writing a good guide, and
[`purr-address`](../skills/purr-address/SKILL.md) addresses comments.

## Targets and the data directory

A review **target** is one of:

| Target | Meaning | Base → head |
|---|---|---|
| *(none)* | uncommitted changes: staged, unstaged and untracked | `HEAD` → working tree |
| *(none)*, clean tree | the current branch | merge base with the default branch → working tree |
| `<branch>` | a local branch | merge base with the default branch → `<branch>` |
| `123`, `#123`, `owner/repo#123`, PR URL | a GitHub PR | merge base of `origin/<baseRef>` and the PR head → PR head |

`--base <ref>` overrides the base for a branch or a no-argument review. The
default branch is `origin/HEAD`, else `main`, else `master`.

Each target has a directory `<top>/.purr/<key>/`, where `<top>` is the
checkout's top level and `<key>` is `changes`, `branch-<slug>` or `pr-<n>`.
The slug is the branch name with every character outside `[A-Za-z0-9._-]`
turned into `-`. purr adds `/.purr/` to the repo's `info/exclude` the first
time it runs, so the directory never shows in `git status`. `.purr/.trash/`
holds reviews the editor is deleting in the background; it is not a review.

| File | Owner | Contents |
|---|---|---|
| `target.json` | purr | the resolved target: `kind`, `key`, `base`, `baseRef`, `head`, and for PRs `number`, `title`, `body`, `url`, `author`, `headOid`, `state`; `worktree` (absolute path) when the code is in a review worktree |
| `review.json` | purr | viewed marks, comments, section marks, dismissed findings |
| `comments.md` | purr | the open comments as markdown, rewritten on every change |
| `threads/T<n>.json` | purr | chat threads |
| `diff.patch` | purr | the whole diff (`git diff` base → head), rewritten by `purr context`, a chat question or a guide run, for the agent to read |
| `guide.json` | guide producer | the guide; `purr guide` and `:Purr guide` write it after checking it (`:Purr guide` asks before replacing one) |
| `github.json` | purr | a PR's review threads and conversation on GitHub, the last copy fetched (`purr comments --github`) |
| `guide.rejected.json` | purr | the last answer of a `:Purr guide` run that failed validation twice, for debugging; removed when a later run succeeds |
| `wt/` | purr | the review worktree, when the target isn't checked out |

A PR or branch whose head isn't the commit checked out in the checkout is
reviewed in a detached git worktree at `.purr/<key>/wt`, at the target's
head. The review's files stay in the main checkout's `.purr/<key>/`, not
inside the worktree. Read the code there (or with `git show <headOid>:<path>`);
never edit it. The CLI works from inside a worktree too: it finds the main
checkout and the worktree's review.

`purr dir <target>` prints the directory without creating anything, so a
producer can find out where to write before purr has ever opened the target.

## The CLI

`bin/purr` is a bash entry point that runs `nvim -l` into the same Lua
modules the plugin uses. Run it inside the checkout. It works when
symlinked onto `PATH`.

```
purr context [target] [--json]         the review in a few lines: target, code, diff, guide, comments, hunks
purr guide [target] [--merge] [--check]  submit a guide on stdin; errors exit 1 and write nothing
purr validate [target]                 validate guide.json; errors exit 1
purr comments [target] [--json] [--github]  print the open comments, or a PR's unresolved GitHub threads
purr reply <id> <note> [--target t]    answer a comment, leaving it open
purr resolve <id> [note] [--target t]  mark a comment resolved, with a note
purr dir [target]                      print .purr/<key> (creates nothing)
purr clean [target] [--force]          remove .purr/<key> and its worktree; refuses (exit 1) with uncommitted edits in it unless --force
purr open [target]                     open Neovim with that review (for people, not agents)
```

`[target]` is a target as in the table above. If it is omitted, purr picks
what `:Purr` with no argument would pick. The exception is
`comments`/`reply`/`resolve`: they use the only key in `.purr/`, or the one
opened most recently.

### purr context

Everything an agent needs before it reads the change, and nothing it can
read itself. For the demo branch:

```
branch feature/notebook-members
base 37d25747aacc (main) → head 6731eacecf92
code: /work/demo
dir: /work/demo/.purr/branch-feature-notebook-members
diff: /work/demo/.purr/branch-feature-notebook-members/diff.patch
guide: none (write one and submit it with `purr guide`)
comments: 0 open
files (8; hunk n of a file is "path#n", head lines unless marked base):
A app/authz.py +11  #1 1-11
M app/generated/api_types.py -2  #1 9-14, #2 17-22
D app/legacy_acl.py -8  #1 base 1-8
R docs/notebooks.md ← docs/api.md +4 -4  #1 2-18
…
```

`code:` is where the head's files are: the checkout, the review worktree,
or, when neither has them, a hint to use `git show <head>:<path>`. `diff:`
is the whole diff (untracked files included), written on every call. Each
file line has its status (`A`dded, `M`odified, `D`eleted, `R`enamed), the
lines added and removed and its diff hunks (3 lines of context, as GitHub
shows them), numbered from 1. A hunk is given in head line numbers, or in
base line numbers (`base`) when it only removes lines. `--json` gives the
same as one object.

### purr guide

`purr guide [target] < guide.json` submits a guide: the whole document, on
stdin. purr checks it as `purr validate` would and writes
`.purr/<key>/guide.json` only when there are no errors; otherwise it prints
every `error:` and `warning:` line, exits 1 and writes nothing. On success
it prints `ok: <path> (N sections, M findings, K warnings)`.

What you submit may be shorter than the file format below. purr fills in:

- `version`, `target` (the target you named) and `head` (its head commit),
  when they are missing;
- an `id` for each section (`s1`, `s2`…) and finding (`F1`, `F2`…) without
  one; set ids yourself where flows or findings refer to a section;
- section hunks given as strings: `"app/authz.py#2"` is hunk 2 of the file
  as `purr context` numbers them, and `"app/authz.py"` is every hunk of it.
  They are written as `{ file, start, end, side }` ranges.

`--merge` merges what you submit into the current (valid) guide: sections
and findings with an id already there replace it and others are added
(`files[]` entries by `path`), `flows` and `decisions` are added, and any
other field replaces the old one. So `{"findings": [ … ]}` adds findings.
`--check` checks without writing.

## guide.json

A guide adds an AI overview, a reading order in **sections**, per-file
notes and inline **findings**. Everything except `version`, `target` and
`summary` is optional. The file is plain JSON:

```jsonc
{
  "version": 2,
  "target": { "kind": "pr", "number": 123 },  // or { "kind": "branch", "branch": "x" }
                                              // or { "kind": "changes" }
  "head": "<oid>",           // the head it was written for (PR / branch); purr warns when it moves
  "by": "my-model / my-script",               // shown in the overview
  "summary": "2–4 sentences: what changes, for whom, in plain words",
  "diagram": "optional ASCII, lines ≤ 76 columns",
  "decisions": ["a question only the reviewer or the team can answer"],
  "flows": [{
    "name": "GetEvent", "caption": "one read-only transaction",
    "steps": [{ "label": "EventAPI.GetEvent", "file": "src/api/events.go", "line": 30, "section": "s1" }]
  }],
  "sections": [{             // the reading order, most important first
    "id": "s1",
    "n": 1,                  // position along the request flow; shown, so the list can read 3, 1, 2…
    "title": "Routes: GET /events/:id",
    "tier": "read",          // read | skim | trust
    "tags": ["entry point"],
    "why": ["short bullets: what this part does and why it matters"],
    "check": "the question to answer while reading it",
    "hunks": [{ "file": "src/routes.go", "start": 10, "end": 24, "side": "head" }]
  }],
  "files": [{                // optional per-file notes, in reading order
    "path": "src/api/events.go",
    "tier": "read",
    "summary": "one or two lines, shown above the file's first line",
    "check": "optional"
  }],
  "findings": [{
    "id": "F1", "severity": "required",       // required | optional | nit
    "confidence": "confirmed",                // confirmed | suspected
    "title": "…", "body": "…", "suggestion": "optional",
    "file": "src/api/events.go", "line": 81, "endLine": 90, "side": "head",
    "section": "s1"
  }]
}
```

**Sections.** The order of the array is reading priority: what the reviewer
must understand and judge first (impact and risk) comes first. `n` is the
position along the change's own flow (routes → handlers → logic → data, then
tests and docs). Each hunk range is in head line numbers (or base line
numbers with `side: "base"`, for deleted code) and selects every diff hunk it
overlaps. A diff hunk in two sections is shown in both. Hunks that no section
covers are listed under "Other changes". Put generated code, lockfiles and
mechanical changes in `skim` or `trust` sections; they are listed under "Skim
or trust".

**Review order.** With sections, `]]` / `[[` step through the sections'
hunks. Without sections but with `files[]`, files follow that order and
unlisted files come after it. Without a guide, purr uses path order.

**Findings** show as boxes on their lines. The reviewer can promote one to
their own comment (`p`) or dismiss it (`x`). Put findings on lines inside a
changed hunk, so they can be posted inline on GitHub.

### Validation

`purr validate <target>` runs the same validator the plugin uses
(`lua/purr/guide.lua`, pure Lua). Messages look like
`findings[0].line: required`, with 0-based paths like `jq`.

- **Required:** `version`, `target` and `summary`; per section `id`, `title`,
  `tier` and `hunks`; per file `path` and `tier`; per finding `id`,
  `severity`, `title`, `body`, `file` and `line`.
- **Errors** (purr opens without the guide and says why): wrong types or
  enum values, duplicate ids or paths, the reserved section id `other`, a
  `target` that is not the open target, a file not in the diff, a line past
  the end of its file, a section hunk that misses every diff hunk, or a
  `section` reference to an unknown id.
- **Warnings:** a finding outside a changed hunk (it can't be posted
  inline), a `head` that differs from the current head, a diagram wider than
  76 columns, or a duplicate `n`.

## Comments

`review.json.comments[]`:

```
{ id: "c3", file, line, endLine?, side: "head"|"base", fileLevel?: true,
  type: "issue"|"suggestion"|"question"|"note"|"praise",
  body, status: "open"|"resolved", finding?: "F1",
  reply?: "the agent's note", posted?: "<review url>", at }
```

`file` is the head path (the old path only for a deleted file).
`side: "base"` means the line numbers are in the old version, because the
reviewer commented on a removed line. A comment without a `file` is a
review-level comment.

`comments.md` (and `purr comments`) lists only the open comments:

```markdown
# Review: PR #123 GetEvent read path (base 1a2b3c4)

Comments from the reviewer. Address each, then run `purr resolve <id> "<what you did>"`.

1. [c1] **issue** `src/api/events.go:14-16`
   This skips the audit log.
2. [c3] **question** `src/authz/pdp.go` (file)
   Why a new cache here?
```

For a PR, `purr comments --github` prints the unresolved review threads
from GitHub, which often hold context the reviewer's own comments assume.
It fetches them with `gh` and falls back to the last copy (saying so on
stderr) when that fails:

```markdown
# Unresolved review threads on GitHub (2)

1. [G1] `app/authz.py:2-4`
   @alice: Why a set here?
   ↳ @bob: Lookups are hot.

2. [G3] `app/repo/notebooks.py:12 (outdated)`
   @alice: Stale now.
```

With `--json`, each thread is `{ id, file, line, endLine?, side, resolved,
outdated, fileLevel?, comments: [{ author, body, at, url }] }`. They are
read-only: an agent never answers them through purr.

`purr comments --json` gives the same comments as objects. To address a
comment, change the code and then run `purr resolve <id> "<one sentence>"`.
To answer one without closing it (a question, or something the reviewer
should decide), run `purr reply <id> "<answer>"`: it sets `reply` and leaves
the comment open, and `comments.md` shows it under the comment as
`↳ your reply: …`. Don't edit `review.json` or `comments.md` directly. An
open review shows the note under the comment as soon as it is written.

## Posting to GitHub

`:Purr submit` (PR targets only) opens a buffer with the open comments, an
editable review body and a verdict. It then makes one
`gh api repos/<owner>/<repo>/pulls/<n>/reviews` call with
`commit_id = headRefOid`. Before posting, purr checks that the PR head on
GitHub still matches. Comments that can't be inline (file-level,
review-level or outside a changed hunk) go into the body as
`file:line — text`. Each comment's type becomes a prefix
(`**issue:** …`), except praise. Posted comments are marked resolved, with
`posted` set to the review URL.

## Writing the guide from Neovim

`:Purr guide [model]` runs `claude -p` in the background, locked down like a
chat (below) with `--max-turns 40`, and the model given or `guide_model`
(`opus`). The prompt holds the target (kind, PR title and body, base and
head), the files changed with their hunks as `purr context` lists them, the
path of `diff.patch` and the instructions in
[`skills/purr-guide/guide.md`](../skills/purr-guide/guide.md), the same ones
the `purr-guide` skill follows. The agent answers with the guide JSON only,
in the shorthand `purr guide` takes. purr submits it as `purr guide` would;
with errors it resumes the session once with the error list, and a second
failure is kept in `guide.rejected.json`.

## Chats

`:Purr ask` starts a fresh `claude -p` session for each thread and follows
up with `--resume`. It runs from the checkout top, with read and search tools
only, `--max-turns 8`, the user's own settings only (never the checkout's
`.claude/`), and the cheap model unless you ask for the stronger one. The
first prompt holds only the guide summary and the file's guide entry (or the
target title), the findings and comments on the anchored lines, the anchor
with its lines, and the question. The agent reads anything else it needs
itself.
