#!/usr/bin/env bash
# One-off setup for shoot.sh in WORK (default /tmp/purr-shots): an isolated LazyVim
# with github_dark_default and this checkout of purr, the Python tree-sitter parser,
# JetBrainsMono Nerd Font, and stub `gh` / `claude` commands. Needs git, curl, cc, nvim.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
WORK=${WORK:-/tmp/purr-shots}
mkdir -p "$WORK"/{config,data,state,cache,font,bin}
export XDG_CONFIG_HOME=$WORK/config XDG_DATA_HOME=$WORK/data XDG_STATE_HOME=$WORK/state XDG_CACHE_HOME=$WORK/cache

[ -d "$WORK/config/nvim" ] || git clone -q --depth 1 https://github.com/LazyVim/starter "$WORK/config/nvim"
sed -i 's/enabled = true, -- check/enabled = false, -- check/' "$WORK/config/nvim/lua/config/lazy.lua"
grep -q relativenumber "$WORK/config/nvim/lua/config/options.lua" ||
  echo 'vim.opt.relativenumber = false' >> "$WORK/config/nvim/lua/config/options.lua"
cat > "$WORK/config/nvim/lua/plugins/shots.lua" <<LUA
return {
  { "projekt0n/github-nvim-theme", name = "github-theme", lazy = false, priority = 1000 },
  { "LazyVim/LazyVim", opts = { colorscheme = "github_dark_default" } },
  { "akinsho/bufferline.nvim", enabled = false },
  { "nvim-treesitter/nvim-treesitter", opts = function(_, o) o.ensure_installed = {} end },
  { dir = "$ROOT", name = "purr", lazy = false, opts = {} },
}
LUA
nvim --headless "+Lazy! sync" +qa

# nvim-treesitter's own download may be blocked; build the one parser the demo needs.
site=$WORK/data/nvim/site
if [ ! -f "$site/parser/python.so" ]; then
  rm -rf "$WORK/ts-python"
  git clone -q --depth 1 --branch v0.25.0 https://github.com/tree-sitter/tree-sitter-python "$WORK/ts-python"
  mkdir -p "$site/parser" "$site/queries"
  cc -O2 -shared -fPIC -I"$WORK/ts-python/src" "$WORK/ts-python/src/parser.c" "$WORK/ts-python/src/scanner.c" \
    -o "$site/parser/python.so"
  cp -r "$WORK/data/nvim/lazy/nvim-treesitter/runtime/queries/python" "$site/queries/"
fi

if [ ! -f "$WORK/font/JetBrainsMonoNerdFontMono-Regular.ttf" ]; then
  curl -sSLo "$WORK/font/f.tar.xz" https://github.com/ryanoasis/nerd-fonts/releases/latest/download/JetBrainsMono.tar.xz
  tar -C "$WORK/font" -xf "$WORK/font/f.tar.xz" && rm "$WORK/font/f.tar.xz"
fi

# Stubs on PATH: gh answers from JSON files that shoot.sh writes, claude replays the fixture stream.
cat > "$WORK/bin/gh" <<'SH'
#!/usr/bin/env bash
case "$1 $2" in
  "pr view") cat "$PURR_STUB/pr.json" ;;
  "pr list") case "$*" in *review-requested*) cat "$PURR_STUB/requested.json" ;; *) cat "$PURR_STUB/mine.json" ;; esac ;;
  "api graphql") cat "$PURR_STUB/graphql.json" ;;
  *) echo "stub gh: $*" >&2; exit 1 ;;
esac
SH
cat > "$WORK/bin/claude" <<SH
#!/usr/bin/env bash
cat > /dev/null
while IFS= read -r l; do printf '%s\n' "\$l"; sleep 0.15; done < "$ROOT/fixtures/chat-stream.jsonl"
SH
chmod +x "$WORK/bin/gh" "$WORK/bin/claude"
echo "setup done in $WORK"
