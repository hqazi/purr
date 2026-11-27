# Review: branch feature/notebook-members vs main (base 37d2574)

Comments from the reviewer. Address each, then run `purr resolve <id> "<what you did>"`.

1. [c1] **issue** `app/handlers/notebooks.py:3`
   Is authz imported anywhere else?
2. [c2] **note** `app/handlers/notebooks.py:21-22`
   Forbidden leaks that the notebook exists.
3. [c4] **praise** `app/handlers/notebooks.py` (file)
   Nice cleanup.
