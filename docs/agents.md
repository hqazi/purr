# purr for agents and tools

This page is for anyone who wants an LLM, a script or a CI job to work
with purr. purr and agents never call each other. They share a directory of
files and a small CLI:

- a **guide producer** writes `guide.json` and purr reads it (`:Purr guide`
  makes purr one more producer, through the same validation);
- **purr** writes the reviewer's comments, and an agent reads them and marks
  them resolved through `purr resolve`.

Apart from that, neither side writes the other's files.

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
time it runs, so the directory never shows in `git status`.

| File | Owner | Contents |
|---|---|---|
| `target.json` | purr | the resolved target: `kind`, `key`, `base`, `baseRef`, `head`, and for PRs `number`, `title`, `body`, `url`, `author`, `headOid`, `state`; `worktree` (absolute path) when the code is in a review worktree |
| `review.json` | purr | viewed marks, comments, section marks, dismissed findings |
| `comments.md` | purr | the open comments as markdown, rewritten on every change |
| `threads/T<n>.json` | purr | chat threads |
| `diff.patch` | purr | the whole diff (`git diff` base → head), rewritten when a chat question is sent or a guide run starts, for the agent to read |
| `guide.json` | guide producer | the guide; purr writes it only on `:Purr guide`, after validating it, and asks before replacing one |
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
purr dir [target]                      print .purr/<key> (creates nothing)
purr validate [target]                 validate guide.json; errors exit 1
purr comments [target] [--json]        print the open comments
purr resolve <id> [note] [--target t]  mark a comment resolved, with a note
purr clean [target]                    remove .purr/<key> and its worktree
purr open [target]                     open Neovim with that review (for people, not agents)
```

`[target]` is a target as in the table above. If it is omitted, purr picks
what `:Purr` with no argument would pick. The exception is
`comments`/`resolve`: they use the only key in `.purr/`, or the one opened
most recently.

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

`purr comments --json` gives the same comments as objects. To address a
comment, change the code and then run `purr resolve <id> "<one sentence>"`.
Don't edit `review.json` or `comments.md` directly. The plugin shows the note
dimmed under the comment the next time it reads the review.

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
head), the files changed, the path of `diff.patch` and the instructions in
[`skills/purr-guide/guide.md`](../skills/purr-guide/guide.md), the same ones
the `purr-guide` skill follows. The agent answers with the guide JSON only.
purr validates it as `purr validate` would; with errors it resumes the
session once with the error list, and a second failure is kept in
`guide.rejected.json`.

## Chats

`:Purr ask` starts a fresh `claude -p` session for each thread and follows
up with `--resume`. It runs from the checkout top, with read and search tools
only, `--max-turns 8`, the user's own settings only (never the checkout's
`.claude/`), and the cheap model unless you ask for the stronger one. The
first prompt holds only the guide summary and the file's guide entry (or the
target title), the findings and comments on the anchored lines, the anchor
with its lines, and the question. The agent reads anything else it needs
itself.
