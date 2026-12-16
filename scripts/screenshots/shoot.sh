#!/usr/bin/env bash
# Regenerate the README images in docs/ (see docs/screenshots.md). Run setup.sh once first.
# Drives Neovim in tmux on the demo repo, captures the pane as ANSI and renders it with
# Chromium (Playwright for Node). Needs tmux, node with playwright, python3, ffmpeg.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
HERE=$ROOT/scripts/screenshots
WORK=${WORK:-/tmp/purr-shots}
OUT=${OUT:-$ROOT/docs}
export XDG_CONFIG_HOME=$WORK/config XDG_DATA_HOME=$WORK/data XDG_STATE_HOME=$WORK/state XDG_CACHE_HOME=$WORK/cache
export PATH=$WORK/bin:$PATH PURR_STUB=$WORK/bin COLORTERM=truecolor FONT_DIR=$WORK/font
DEMO=$WORK/demo CAP=$WORK/cap
T=(tmux -L purr-shots)

k() { "${T[@]}" send-keys -t m "$@"; }
lit() { "${T[@]}" send-keys -t m -l "$1"; }
type() { local s=$1 i; for ((i = 0; i < ${#s}; i++)); do lit "${s:i:1}"; sleep 0.04; done; }
# noice keeps the last key in the statusline; drop it before a capture.
clr() { k ":lua require('noice.message.manager').remove(require('noice.ui.msg').get('msg_showcmd')); vim.cmd('redrawstatus!')" Enter; sleep 1.2; }
cap() { mkdir -p "$CAP"; "${T[@]}" capture-pane -e -p -t m > "$CAP/$1.ansi"; }
render() { COLS=$2 node "$HERE/ansi2png.js" "$OUT/$1.png" "$CAP/$1.ansi"; }
size() { "${T[@]}" resize-window -t m -x "$1" -y "$2"; sleep 0.5; }

# A fresh demo repo with the branch checked out, the fixture guide for the branch and PR #7,
# and the stub gh's answers.
demo() {
  rm -rf "$DEMO"; "$ROOT/fixtures/make-demo-repo.sh" "$DEMO" > /dev/null
  git -C "$DEMO" checkout -q feature/notebook-members
  git -C "$DEMO" remote add origin "$DEMO"; git -C "$DEMO" fetch -q origin
  local oid; oid=$(git -C "$DEMO" rev-parse HEAD)
  mkdir -p "$DEMO/.purr/branch-feature-notebook-members" "$DEMO/.purr/pr-7"
  cp "$ROOT/fixtures/demo-guide.json" "$DEMO/.purr/branch-feature-notebook-members/guide.json"
  sed 's/"kind": "branch"/"kind": "pr"/; s/"branch": "feature\/notebook-members"$/"number": 7/' \
    "$ROOT/fixtures/demo-guide.json" > "$DEMO/.purr/pr-7/guide.json"
  ago() { date -u -d "-$1" +%FT%TZ; }
  cat > "$WORK/bin/pr.json" <<J
{"number":7,"title":"Authorise notebook reads by membership","body":"Moves notebook reads to explicit membership.",
 "url":"https://github.com/demo/notebooks/pull/7","author":{"login":"demo"},"baseRefName":"main",
 "headRefName":"feature/notebook-members","headRefOid":"$oid","state":"OPEN"}
J
  cat > "$WORK/bin/requested.json" <<J
[{"number":7,"title":"Authorise notebook reads by membership","author":{"login":"demo"},"updatedAt":"$(ago '3 hours')"},
 {"number":9,"title":"Paginate notebook search","author":{"login":"ada"},"updatedAt":"$(ago '2 days')"}]
J
  echo "[{\"number\":11,\"title\":\"Docs: membership model\",\"author\":{\"login\":\"me\"},\"updatedAt\":\"$(ago '1 day')\"}]" \
    > "$WORK/bin/mine.json"
  echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"nodes":[]},"comments":{"nodes":[]},"reviews":{"nodes":[]}}}}}' \
    > "$WORK/bin/graphql.json"
}

# nvim in a fresh tmux server, COLS x ROWS, with the explorer open.
start() {
  "${T[@]}" kill-server 2> /dev/null || true
  "${T[@]}" -f "$HERE/tmux.conf" new-session -d -s m -x "$1" -y "$2" -c "$DEMO" \
    "env PATH='$PATH' XDG_CONFIG_HOME='$XDG_CONFIG_HOME' XDG_DATA_HOME='$XDG_DATA_HOME' XDG_STATE_HOME='$XDG_STATE_HOME' XDG_CACHE_HOME='$XDG_CACHE_HOME' PURR_STUB='$PURR_STUB' COLORTERM=truecolor nvim app/handlers/notebooks.py"
  sleep 5; k ' e'; sleep 1.5; k C-w l; sleep 0.3
}

stills() {
  demo; start 200 55
  k ':Purr' Enter; sleep 2
  k ':17' Enter; sleep 0.3; k '\c'; sleep 1
  lit "Should a missing notebook and a forbidden one look the same to the caller? A 403 tells them the id exists."
  for _ in 1 2 3 4; do k C-t; sleep 0.2; done; k C-s; sleep 1   # type: question
  k Escape gg; for _ in $(seq 10); do k C-y; done; k ':3' Enter; sleep 0.5; clr
  cap screenshot; render screenshot 200

  k ' e'; sleep 0.5; size 200 40                                  # explorer off
  k ':28' Enter; sleep 0.3; k V; sleep 0.2; k j; sleep 0.2; k '\a'; sleep 1.2
  lit "Does search still check access?"; sleep 0.3; k C-s; sleep 8
  k Escape; k C-w k; sleep 0.2; k gg; k C-w h; sleep 0.3
  k ':11' Enter; k zt; k ':28' Enter; sleep 0.5; clr
  cap chat; render chat 200

  size 250 40; k '\s'; sleep 3                                    # side by side
  k C-w l; sleep 0.3; k Tab; sleep 0.5; k Tab; sleep 0.5          # panel: comments
  k C-w h; sleep 0.3; k ':9' Enter; k zt; k ':syncbind' Enter; k ':12' Enter; sleep 0.5; clr
  cap side-by-side; render side-by-side 250

  k '\s'; sleep 1; size 200 56; k ' e'; sleep 1; k C-w l; sleep 0.3
  k ':3' Enter; sleep 0.3; k '\o'; sleep 1.5; clr
  cap overview; render overview 200

  k q; sleep 0.3; k ':Purr close' Enter; sleep 1                  # leave a PR #7 review too
  k ':Purr 7' Enter; sleep 4; k q; sleep 0.3; k ':Purr close' Enter; sleep 1; k ':qa!' Enter; sleep 1
  start 160 26
  k ':Purr home' Enter; sleep 2.5; k j; k j; k j; sleep 0.5; clr
  cap dashboard; render dashboard 160
}

gif() {
  demo; start 200 50; clr
  local F=$WORK/frames; rm -rf "$F"; mkdir -p "$F"; touch "$F/.on"
  (while [ -f "$F/.on" ]; do "${T[@]}" capture-pane -e -p -t m > "$F/$(date +%s%N).ansi"; sleep 0.08; done) &
  sleep 1.2
  k ':'; type 'Purr 7'; sleep 0.4; k Enter; sleep 4.5             # the overview
  k q; sleep 1.5                                                  # the code, diff over it
  k ']]'; sleep 1.6; k ']]'; sleep 1.6; k ']]'; sleep 1.6         # step through changes
  k ':17' Enter; sleep 1; k '\c'; sleep 0.8; type 'Should a missing notebook and a forbidden one look the same?'
  sleep 0.3; for _ in 1 2 3 4; do k C-t; sleep 0.25; done; sleep 0.5; k C-s; sleep 1.8
  k ':28' Enter; sleep 1.2                                        # ask Claude
  k V; sleep 0.2; k j; sleep 0.4; k '\a'; sleep 0.8; type 'Does search still check access?'; sleep 0.4; k C-s; sleep 4
  k Escape; k C-w h; sleep 0.3; clr; sleep 1
  k '\v'; sleep 2.5                                               # viewed: on to the next file
  k '\o'; sleep 4                                                 # the overview again
  rm -f "$F/.on"; wait
  python3 -I "$HERE/frames.py" "$F" > /dev/null
  SCALE=1 node "$HERE/ansi2png.js" "$F/u/%d.png" "$F"/u/*.ansi
  (cd "$F" && ffmpeg -v error -y -f concat -safe 0 -i list.txt \
    -vf "fps=25,split[a][b];[a]palettegen=max_colors=128:stats_mode=diff[p];[b][p]paletteuse=dither=none:diff_mode=rectangle" \
    -loop 0 "$OUT/demo.gif")
}

case "${1:-all}" in
  stills) stills ;;
  gif) gif ;;
  all) stills; gif ;;
  *) echo "usage: shoot.sh [stills|gif|all]" >&2; exit 2 ;;
esac
"${T[@]}" kill-server 2> /dev/null || true
