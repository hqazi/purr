---
name: purr-guide
description: Write a reading guide for the purr Neovim review tool. Use when the user asks to review or guide their uncommitted changes, a branch or a PR "for purr" ("guide my changes for purr", "purr guide branch feature/x", "review PR 123 for purr"). Reads the change with `purr context` and the diff, submits the guide (prose and line references only, never the diff) with `purr guide`, and says how to open it with `:Purr`.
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
commit anything, and do not write under `.purr/` yourself: `purr guide`
writes the guide.

## Steps

Run everything from inside the checkout. `<target>` is what the user gave:
nothing (uncommitted changes, or the current branch on a clean tree), a
branch name, or a PR (`123`, `#123`, `owner/repo#123`, a PR URL).

1. **Get the context.** `purr context <target>` prints, in a few lines: the
   target, where the head's code is, the path of the whole diff
   (`diff.patch`), whether a guide exists, and every file changed with its
   diff hunks numbered (`app/policy.py  #1 10-24, #2 base 40-41`). For a PR,
   `gh pr view <n> --json title,body` gives the intent.
2. **Read the change**: the diff file (grep it when it is big), then the
   files at head around the hunks, following callers, callees and tests
   outside the diff where it matters. The `code:` line says where the head's
   files are; when it says they are not on disk, use `git show <head>:<path>`.
   Line numbers are those of the head files; base-side lines are those of the
   base version.
3. **Write the guide** following [guide.md](guide.md), next to this file:
   read it first. It says what a good guide contains and gives the JSON
   shape with an example. Name section hunks by the ids from step 1.
4. **Submit it** on stdin: `purr guide <target> <<'EOF'` … `EOF`, or from a
   file you wrote outside the repo, `purr guide <target> < /tmp/guide.json`.
   purr checks it and writes `.purr/<key>/guide.json` only when there are no
   errors. Fix every `error:` and submit again. Fix warnings that point at a
   real mistake (a finding on the wrong line); a finding outside a changed
   hunk may be fine. To add findings to a guide that is already there, submit
   only them with `--merge`: `{"findings": [...]}`.
5. **Hand over.** One short paragraph (what the change does, how many
   required findings), then exactly: open with `:Purr <target>` (just `:Purr`
   for uncommitted changes or the current branch). If it is already open,
   it picks the guide up by itself.

If `purr context` or `purr guide` fails for any other reason (not a git
checkout, `gh` not logged in, PR not found), stop and show the message.
