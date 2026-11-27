# Contributing to purr

Thanks for your interest! Bug reports, fixes and small focused features are
all welcome.

## Before you start

- Read [docs/architecture.md](docs/architecture.md) for how the code fits
  together, and [docs/agents.md](docs/agents.md) if you're touching a file
  format or the CLI.
- For anything bigger than a bug fix, open an issue first, so we can agree
  it fits. purr deliberately stays small: no dependencies, no config
  layers, no servers. A feature that needs more than a small module probably
  belongs in a separate plugin or tool that uses purr's files.

## Development setup

You need Neovim 0.10 or newer, git and bash. Nothing else; the tests don't
need `gh` or `claude` (they use stubs).

```sh
git clone https://github.com/hqazi/purr && cd purr
make check                        # run the test suite (headless Neovim)
nvim -l tests/run.lua comments    # only spec files whose name matches a Lua pattern
make demo DIR=/tmp/purr-demo      # build the demo repo
```

To try your checkout by hand:

```sh
cd /tmp/purr-demo
git checkout feature/notebook-members
nvim --cmd 'set rtp^=/path/to/purr' -c 'Purr feature/notebook-members'
```

`fixtures/demo-guide.json` is a guide for that branch. Copy it to the path
`bin/purr dir feature/notebook-members` prints, as `guide.json`, to see
guide sections and findings.

## Tests

- Every change to behaviour comes with a test. Pure logic gets a unit test;
  UI behaviour is tested headless on the demo repo, with assertions on
  buffer lines, extmarks, folds, floats and files written. Copy the pattern
  from a nearby `*_spec.lua`.
- Golden files live in `tests/golden/`. Regenerate them on purpose with
  `PURR_GOLDEN=1 nvim -l tests/run.lua <spec>` and check the diff.
- `tests/docs_spec.lua` fails when a key, subcommand or CLI command is
  missing from the README or `doc/purr.txt`. Document new ones in both.
- Never put real company code or real PR content in fixtures, tests or
  docs. Extend the generated demo repo (`fixtures/make-demo-repo.sh`)
  instead.

## Style

- Lua, two-space indent, lines up to about 120 columns. Neovim API only, no
  external Lua modules.
- Each module starts with a short comment that says what it does. Public
  functions get a `---` comment. Explain *why*, not what.
- Keep pure logic separate from UI code, so it can be tested without a UI.
- Highlight groups are named `Purr…` and set with `default = true` (linked
  to standard groups, or tints mixed from `Normal`), so colour schemes can
  override them.
- Don't handle credentials. GitHub goes through `gh` and chats through
  `claude`, each with the user's own login.

## Pull requests

- Keep each PR to one thing. Run `make check` before you push; CI runs it
  on Neovim 0.10, stable and nightly.
- Update the README, `doc/purr.txt` and `CHANGELOG.md` (under
  "Unreleased") when users would notice the change.
- Describe what changed and how you checked it.

## Reporting bugs

Please include your Neovim version, the output of `:checkhealth purr`, the
target you opened (changes, branch or PR) and the steps to reproduce. If you
can, reproduce it on the demo repo.
