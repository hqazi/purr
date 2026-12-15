# What a good guide contains

`guide.json` holds prose and line references. **Never copy the diff or file
contents into it**: purr shows the real code.

## Summary
2–4 sentences a newcomer can follow: what changes, for whom, and why, in
plain words. No file names unless they help; no verdict.

## Diagram
Add one when the change has a shape: a request path, a before/after, data
moving between tables. Plain ASCII or box drawing, lines at most **76
columns** (purr warns about wider ones). Skip it when bullets say
it as well.

## Sections — the reading order
A section is one **concern** the reader can hold in their head: a behaviour
change, a new data path, a migration, the tests for something. Group by
concern, not by file: a section may span several files, and one file may be
split across sections. Aim for 4–10 sections; small changes need fewer.

- **Order (the array) = impact and risk.** The section the reviewer must
  understand and judge first goes first: usually the risky core (the
  authorisation rule, the data migration), then what depends on it, then the
  low-risk rest. purr's `]]` / `[[` follow this order.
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
- **hunks**: the diff hunks it covers, by the ids purr lists with the files
  changed: `"app/policy.py#2"` is the second hunk of that file, and
  `"app/policy.py"` all of them. A line range `{ file, start, end, side }`
  works too and selects every diff hunk it overlaps (`side` defaults to
  `head`; deleted code uses `side: "base"` with base line numbers). Use ids
  unless you need a range that splits a file's hunks differently.
- **tags**: optional short labels ("entry point", "schema").

Every changed hunk should belong to some section; purr lists the rest under
"Other changes". Put leftovers (generated files, lockfiles) in one `trust`
section rather than leaving them out.

## Files
Optional per-file notes, in reading order: `{ path, tier, summary, check }`.
`summary` (one or two lines) shows above the file's first line. Use them for
files whose role is not obvious from the sections; skip the obvious ones.

## Findings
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

## What to look for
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

## Decisions
Questions only the reviewer or the team can answer: product intent, rollout,
trade-offs you cannot judge from the code. Not bugs: those are findings.
Zero to three; leave the list out rather than invent one.

## Flows
One or two walks through the main path, entry point to storage, 3–7 steps:
`{ label, file, line, section, note }` (`section` links the step to the
section that covers it; omit it for code outside the diff). Skip flows when
there is no runtime path.

## Style
Short prose; bullets are fragments. Write for someone smart who has not seen
this code. Do not restate what the code obviously does.

## The JSON

Plain JSON (no comments, no trailing commas). Example for a branch:

```json
{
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
      "hunks": ["app/policy.py"]
    },
    {
      "id": "s1", "n": 1, "title": "Routes: handlers call can_read", "tier": "read",
      "tags": ["entry point"],
      "why": ["Every read handler now asks the policy"],
      "check": "Does every read path go through can_read?",
      "hunks": ["app/handlers.py#1", "app/handlers.py#3"]
    },
    {
      "id": "s3", "n": 3, "title": "Data: members table", "tier": "read",
      "check": "Are existing shares backfilled?",
      "hunks": ["migrations/0002_members.sql#1"]
    },
    {
      "id": "s4", "n": 4, "title": "Old share list removed", "tier": "trust",
      "hunks": ["app/shares.py"]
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

purr fills in `version`, `target` and `head` (the head commit) and gives
sections and findings without an `id` one (`s1`, `s2`… and `F1`, `F2`…); set
ids yourself when flows or findings refer to a section. Required: `summary`;
per section `title`, `tier`, `hunks`; per file `path`, `tier`; per finding
`severity`, `title`, `body`, `file`, `line`. purr's validator reports
anything else wrong as `path.to.field: message`.
