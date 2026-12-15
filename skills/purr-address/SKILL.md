---
name: purr-address
description: Address the review comments the user left with the purr Neovim review tool. Use when the user asks to "address my review", "fix the purr comments" or "go through my review comments". Reads the open comments with `purr comments`, fixes each one in the code, and marks it done with `purr resolve <id> "<note>"` (or answers it with `purr reply`).
---

# Address a purr review

The user reviewed a change in Neovim with `purr` and left comments. They live
in `.purr/<key>/` in the checkout; purr owns those files. Never edit
`review.json` or `comments.md` yourself: use the `purr` CLI.

## Steps

Run from inside the checkout.

1. **Read the comments.** `purr comments` prints the open ones as markdown:

   ```
   1. [c1] **issue** `app/handlers.py:14-16`
      This skips the audit log.
   2. [c3] **question** `app/policy.py` (file)
      Why a new cache here?
   ```

   With several reviews in `.purr/` it picks the most recently opened; pass
   the target (`purr comments feature/x`, `purr comments 123`) to choose.
   `purr comments --json` gives `{ id, file, line, endLine, side, type, body }`
   objects. `side: "base"` means the line number is in the old version (a
   removed line).
2. **Work through them in order.** For each, read the code at the location
   and act on its type:
   - `issue`, `suggestion`: change the code. Keep the change to what the
     comment asks.
   - `question`: answer it with `purr reply <id> "<answer>"`; change code
     only if the answer shows a problem.
   - `note`, `praise`: nothing to change unless the note asks for something.
   If you disagree with a comment or it needs the user's decision, do not
   resolve it: `purr reply <id> "<why>"` leaves it open with your answer
   under it in Neovim.
3. **Resolve each one you handled**: `purr resolve <id> "<what you did>"`, one
   sentence ("Added the audit call before the early return"). The note shows
   under the comment in Neovim. Use `--target <t>` with the same target as in
   step 1 if you passed one.
4. **Run the tests** the project has for what you changed.
5. **Report**: which comments you resolved, which you left open and why. An
   open review in Neovim shows your notes and replies as they land.

Needs `Bash(purr *)` and the usual read and edit tools.
