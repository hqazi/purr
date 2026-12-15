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
3. **Write `guide.json`** following [guide.md](guide.md), next to this
   file: read it first. It says what a good guide contains and gives the
   JSON shape with an example.
4. **Validate.** `purr validate <target>`. Fix every `error:` and run it again
   until it prints `ok`. Fix warnings that point at a real mistake (a field
   name typo, a finding on the wrong line); a finding outside a changed hunk
   may be fine.
5. **Hand over.** One short paragraph (what the change does, how many
   required findings), then exactly: open with `:Purr <target>` (just `:Purr`
   for uncommitted changes or the current branch).

If `purr dir` or `purr validate` fails for any other reason (not a git
checkout, `gh` not logged in, PR not found), stop and show the message.
