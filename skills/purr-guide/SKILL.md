---
name: purr-guide
description: Write a reading guide for the purr Neovim review tool. Use when the user asks to review or guide their uncommitted changes, a branch or a PR "for purr" ("guide my changes for purr", "purr guide branch feature/x", "review PR 123 for purr"). Reads the diff, writes .purr/<key>/guide.json (prose and line references only, never the diff), validates it with `purr validate` and says how to open it with `:Purr`.
---

# Reading guide for purr

You write `guide.json` for one review target. The user reviews the change
themselves in Neovim with `purr`: the real files with the diff drawn over
them, stepping through your **sections** in your order, your notes above each
part and your findings on their lines. They are often new to this part of the
codebase. Your job is to **guide their reading**, not to replace it: where to
look, in what order, what to check, and what you think is wrong.

The output is prose and line references. **Never copy the diff or file
contents into `guide.json`.** purr shows the real code. Do not edit, build or
commit anything; write only under `.purr/`.

## Steps

Run everything from inside the checkout. `<target>` is what the user gave:
nothing (uncommitted changes, or the current branch on a clean tree), a
branch name, or a PR (`123`, `#123`, `owner/repo#123`, a PR URL).

1. **Locate.** `purr dir <target>` prints `.purr/<key>` (`changes`,
   `branch-<slug>` or `pr-<n>`). Write the guide to `<that dir>/guide.json`
   (create the directory if it is missing).
2. **Read the change**, `--stat` first when it is big:
   - uncommitted changes: `git diff HEAD`, and `git status --porcelain` for
     untracked files (read those whole, they are all added);
   - a branch: `git diff <default>...<branch>` (`<default>` is `origin/HEAD`,
     else `main`, else `master`); `git log <default>..<branch>` for intent;
   - a PR: `gh pr view <n> --json title,body,baseRefName,headRefOid` and
     `gh pr diff <n>`.
   Then read the files at head around the hunks and follow callers, callees
   and tests outside the diff where it matters: on disk when the head is
   checked out, else in `<that dir>/wt/` if purr made a worktree, else with
   `git show <head>:<path>` (if `git cat-file -e <headRefOid>` fails, run
   `git fetch origin pull/<n>/head` first). Line numbers are those of the head files; base-side lines are
   those of the base version.
3. **Write `guide.json`** in the shape below.
4. **Validate.** `purr validate <target>`. Fix every `error:` and run it again
   until it prints `ok`. Fix warnings that point at a real mistake (a field
   name typo, a finding on the wrong line); a finding outside a changed hunk
   may be fine.
5. **Hand over.** One short paragraph (what the change does, how many
   required findings), then exactly: open with `:Purr <target>` (just `:Purr`
   for uncommitted changes or the current branch).

If `purr dir` or `purr validate` fails for any other reason (not a git
checkout, `gh` not logged in, PR not found), stop and show the message.

## What a good guide contains

### Summary
2–4 sentences a newcomer can follow: what changes, for whom, and why, in
plain words. No file names unless they help; no verdict.

### Diagram
Add one when the change has a shape: a request path, a before/after, data
moving between tables. Plain ASCII or box drawing, lines at most **76
columns** (`purr validate` warns about wider ones). Skip it when bullets say
it as well.

### Sections — the reading order
A section is one **concern** the reader can hold in their head: a behaviour
change, a new data path, a migration, the tests for something. Group by
concern, not by file: a section may span several files, and one file may be
split across sections. Aim for 4–10 sections; small changes need fewer.

- **Order (the array) = impact and risk.** The section the reviewer must
  understand and judge first goes first: usually the risky core (the
  authorisation rule, the data migration), then what depends on it, then the
  low-risk rest. purr's next/previous follows this order.
- **Number (`n`) = position along the request flow**:
  routes → handlers → logic → data (schema, migrations), then tests and docs; for a change with
  no request path, its own logic (input → transform → output). purr shows `n`,
  so the list can read "3, 1, 4, 2". Unique, from 1.
- **Tier.**
  - `read`: needs a careful human read: behaviour, security, data, anything
    with a finding.
  - `skim`: worth a glance but low risk: tests that mirror the code, docs,
    straightforward wiring, renames.
  - `trust`: no need to read line by line: generated code, lockfiles,
    vendored code, fixtures, mechanical or deleted-and-replaced code that a
    `read` section already covers.
  When unsure between two tiers, take the more careful one. Put `skim` and
  `trust` sections after the `read` ones.
- **title**: start with the layer when it helps ("Routes: …", "Policy: …",
  "Data: …").
- **why**: 1–4 short bullets: what this part does and why it matters, or what
  breaks if it is wrong. Shown above the section's first hunk.
- **check**: the one question to answer while reading it ("Can a non-member
  still reach this through the old ACL?"). Specific, not "is this correct?".
- **hunks**: `{ file, start, end, side }` line ranges; each selects every diff
  hunk it overlaps. `side` defaults to `head`; deleted code (a deleted file,
  a removed function worth reading) uses `side: "base"` with base line
  numbers. A range may be wider than a git hunk (a whole function) but must
  stay inside the file and touch at least one diff hunk.
- **tags**: optional short labels ("entry point", "schema").

Every changed hunk should belong to some section; purr lists the rest under
"Other changes". Put leftovers (generated files, lockfiles) in one `trust`
section rather than leaving them out.

### Files
Optional per-file notes, in reading order: `{ path, tier, summary, check }`.
`summary` (one or two lines) shows above the file's first line. Use them for
files whose role is not obvious from the sections; skip the obvious ones.

### Findings
Things you think should change or be looked at.

- **severity**: `required` (a bug, security or data issue, a broken
  contract: must be fixed before merging), `optional` (a real improvement the
  author may decline), `nit`. Be sparing with `required`; do not pad with
  nits.
- **confidence**: `confirmed` when you traced it (you can name the path that
  fails); `suspected` when it depends on something you could not check — say
  what in the body.
- **title**: one line, the problem, not the fix. **body**: 1–4 sentences:
  what happens, when, why it matters. **suggestion**: optional, only when the
  fix is not obvious.
- **file / line / endLine / side**: pick lines **inside a changed hunk** so
  it can be posted inline on GitHub. **section**: the section id it belongs
  to (optional). **ids**: `F1`, `F2`, …, most severe first.

### What to look for
Beyond each hunk, ask what the change **stopped** doing and what it **now
relies on**:

- a check, filter or validation removed or not carried over to every path
  (all callers, all endpoints, all branches);
- a new invariant nobody maintains: the change assumes rows, flags or state
  exist, but no code creates them for new data (only the migration does);
- data a migration drops, narrows or does not backfill;
- a changed contract: status codes, response fields, errors, docs that now
  disagree with the code;
- tests that cover the new unit but not the paths that changed behaviour.

When a finding has a deeper cause, report the cause, at the severity of its
consequence.

### Decisions
Questions only the reviewer or the team can answer: product intent, rollout,
trade-offs you cannot judge from the code. Not bugs: those are findings.
Zero to three; leave the list out rather than invent one.

### Flows
One or two walks through the main path, entry point to storage, 3–7 steps:
`{ label, file, line, section, note }` (`section` links the step to the
section that covers it; omit it for code outside the diff). Skip flows when
there is no runtime path.

### Style
Short prose; bullets are fragments. Write for someone smart who has not seen
this code. Do not restate what the code obviously does.

## guide.json

Plain JSON (no comments, no trailing commas). Example for a branch:

```json
{
  "version": 2,
  "target": { "kind": "branch", "branch": "feature/members" },
  "by": "claude / skill purr-guide",
  "summary": "Reads are authorised by membership instead of the old share list. A members table, a can_read policy and handlers that call it.",
  "diagram": "GET /items/{id} -> handler -> can_read -> members table",
  "decisions": ["Should a non-member get 403 or 404?"],
  "flows": [{
    "name": "GET /items/{id}",
    "caption": "one read, authorised by membership",
    "steps": [
      { "label": "get_item", "file": "app/handlers.py", "line": 12, "section": "s1" },
      { "label": "can_read", "file": "app/policy.py", "line": 4, "section": "s2" }
    ]
  }],
  "sections": [
    {
      "id": "s2", "n": 2, "title": "Policy: can_read", "tier": "read",
      "why": ["Decides every read", "Team admins bypass membership"],
      "check": "Can anyone outside the team read an item?",
      "hunks": [{ "file": "app/policy.py", "start": 1, "end": 20 }]
    },
    {
      "id": "s1", "n": 1, "title": "Routes: handlers call can_read", "tier": "read",
      "tags": ["entry point"],
      "why": ["Every read handler now asks the policy"],
      "check": "Does every read path go through can_read?",
      "hunks": [{ "file": "app/handlers.py", "start": 10, "end": 30 }]
    },
    {
      "id": "s3", "n": 3, "title": "Data: members table", "tier": "read",
      "check": "Are existing shares backfilled?",
      "hunks": [{ "file": "migrations/0002_members.sql", "start": 1, "end": 15 }]
    },
    {
      "id": "s4", "n": 4, "title": "Old share list removed", "tier": "trust",
      "hunks": [{ "file": "app/shares.py", "start": 1, "end": 25, "side": "base" }]
    }
  ],
  "files": [
    { "path": "app/policy.py", "tier": "read", "summary": "New: the read rule." }
  ],
  "findings": [{
    "id": "F1", "severity": "required", "confidence": "confirmed",
    "title": "Shared users lose access",
    "body": "The migration creates members for owners only, so everyone in the old share list loses read access.",
    "file": "migrations/0002_members.sql", "line": 8, "endLine": 10, "side": "head",
    "section": "s3"
  }]
}
```

`target` is `{ "kind": "changes" }`, `{ "kind": "branch", "branch": "x" }` or
`{ "kind": "pr", "number": 123 }`, matching the target you were given.
Optional: `head` (the head commit you read, for a branch or PR; purr warns when
it moves). Required: `version` (2), `target`, `summary`; per section `id`,
`title`, `tier`, `hunks`; per file `path`, `tier`; per finding `id`,
`severity`, `title`, `body`, `file`, `line`. `purr validate` reports anything
else wrong as `path.to.field: message`.
