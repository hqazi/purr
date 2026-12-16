# Screenshots

The README images (`docs/*.png`, `docs/demo.gif`) are generated on the demo
repo (`fixtures/make-demo-repo.sh`) with `fixtures/demo-guide.json` as the
guide, a stub `gh` (PR #7 is the demo branch) and a stub `claude` that replays
`fixtures/chat-stream.jsonl`. Neovim runs LazyVim with `github_dark_default`
and no theme overrides; the font is JetBrainsMono Nerd Font.

```sh
scripts/screenshots/setup.sh             # once: LazyVim, theme, parser, font, stubs in $WORK
scripts/screenshots/shoot.sh [stills|gif|all]
```

`WORK` (default `/tmp/purr-shots`) holds everything downloaded; `OUT`
(default `docs/`) gets the images. Needs git, curl, a C compiler, tmux,
python3, ffmpeg and Node with Playwright's Chromium.

`shoot.sh` drives Neovim in a detached tmux pane with `send-keys`, captures
it with `tmux capture-pane -e -p`, and `ansi2png.js` renders the ANSI to HTML
and screenshots it in Chromium (2x for stills, 1x for GIF frames). Frames
are deduplicated by `frames.py` and joined with ffmpeg's palettegen. Look at
every image before committing it: the key sequences depend on purr's and
LazyVim's current layout.
