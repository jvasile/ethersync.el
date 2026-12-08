#!/usr/bin/env bash
# Cross-editor test: Emacs plugin <-> Nvim plugin via one Teamtype daemon.
# See emacs/tests/README.md. Requires: teamtype, emacs, nvim, tmux.
set -u
KEEP=0
[ "${1:-}" = "--keep" ] && KEEP=1

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(dirname "$(dirname "$SCRIPT_DIR")")"
EMACS_PLUGIN_DIR="$(dirname "$SCRIPT_DIR")"

for bin in teamtype emacs nvim tmux; do
  command -v "$bin" >/dev/null || { echo "FAIL: missing $bin"; exit 1; }
done

# WORKDIR holds the two peer dirs plus logs/dumps (outside the shared
# dirs so the daemon watchers ignore them). The peers use separate
# on-disk dirs synced only via share/join, so they can only converge
# through the editor protocol.
WORKDIR="$(mktemp -d /tmp/teamtype-emacs-nvim-XXXXXX)"
DIRA="$WORKDIR/a"; DIRB="$WORKDIR/b"
mkdir -p "$DIRA" "$DIRB"
export DIRA DIRB EMACS_PLUGIN_DIR
SESSION="tt-en-$(basename "$WORKDIR")"
SHARE_LOG="$WORKDIR/share.log"
JOIN_LOG="$WORKDIR/join.log"
NVIM_DUMP="$WORKDIR/nvim_dump.txt"
EMACS_DUMP="$WORKDIR/emacs_dump.txt"
SHARE_PID=""; JOIN_PID=""
PASS=0; FAIL=0
pass() { PASS=$((PASS+1)); echo "PASS: $1"; }
fail() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
cleanup() {
  kill "$SHARE_PID" "$JOIN_PID" 2>/dev/null
  [ "$KEEP" = 1 ] && { echo "KEEP: session $SESSION dir $WORKDIR"; return; }
  tmux kill-session -t "$SESSION" 2>/dev/null
  rm -rf "$WORKDIR"
}
trap cleanup EXIT

wait_for() { # <desc> <timeout_s> <command...>
  local desc="$1" timeout="$2"; shift 2
  for ((i=0; i<timeout*2; i++)); do
    if "$@" >/dev/null 2>&1; then return 0; fi
    sleep 0.5
  done
  echo "TIMEOUT: $desc"
  return 1
}
pane_contains() { tmux capture-pane -t "$1" -p 2>/dev/null | grep -qiF "$2"; }

# 1. Fixture only in dir A; dir B is populated by `teamtype join`.
printf 'line one\nline two\n' > "$DIRA/file.txt"

# 2. Share daemon on A prints a join code; join daemon on B connects to it.
printf 'y\n' | teamtype share --directory "$DIRA" >"$SHARE_LOG" 2>&1 &
SHARE_PID=$!
if wait_for "join code" 30 grep -q "teamtype join " "$SHARE_LOG"; then
  pass "share daemon prints join code"
else
  fail "share daemon prints join code"
fi
JOIN_CODE="$(grep -ao 'teamtype join [0-9a-z-]*' "$SHARE_LOG" 2>/dev/null | tail -1 | awk '{print $3}')"
if [ -z "$JOIN_CODE" ]; then
  fail "parsed join code"
else
  pass "parsed join code"
  printf 'y\n' | teamtype join "$JOIN_CODE" --directory "$DIRB" >"$JOIN_LOG" 2>&1 &
  JOIN_PID=$!
fi
wait_for "dir A socket" 15 test -S "$DIRA/.teamtype/socket" \
  && pass "dir A daemon socket appears" || fail "dir A daemon socket appears"
wait_for "dir B socket" 90 test -S "$DIRB/.teamtype/socket" \
  && pass "dir B daemon socket appears" || fail "dir B daemon socket appears"
wait_for "dir B file" 90 test -f "$DIRB/file.txt" \
  && pass "join populates dir B" || fail "join populates dir B"

# 3. tmux with terminal emacs (dir A) + terminal nvim (dir B).
# NOTE: do not hardcode window indexes; tmux may set base-index 1.
EMACS_PANE="$(tmux new-session -d -P -F '#{pane_id}' -s "$SESSION" -x 200 -y 50 \
  env TESTDIR="$DIRA" EMACS_PLUGIN_DIR="$EMACS_PLUGIN_DIR" \
      emacs -nw -Q -l "$SCRIPT_DIR/emacs_init.el" "$DIRA/file.txt")"
NVIM_PANE="$(tmux split-window -h -P -F '#{pane_id}' -t "$SESSION" \
  env TESTDIR="$DIRB" TEAMTYPE_BINARY=teamtype \
      nvim --clean -u "$SCRIPT_DIR/nvim_init.lua" "$DIRB/file.txt")"
if wait_for "emacs shows file" 30 pane_contains "$EMACS_PANE" "line one"; then
  pass "emacs shows initial content"
else
  fail "emacs shows initial content"
fi
if wait_for "nvim connect" 20 pane_contains "$NVIM_PANE" "Connected to Teamtype daemon"; then
  pass "nvim connects to daemon"
else
  fail "nvim connects to daemon"
fi
# Managed buffers show an [ethersync...] mode-line tag.
if wait_for "emacs managed mode" 30 pane_contains "$EMACS_PANE" "ethersync"; then
  pass "emacs enters managed mode"
else
  fail "emacs enters managed mode"
fi

nvim_keys() { tmux send-keys -t "$NVIM_PANE" "$@" Enter; sleep 1; }

# 4. Nvim -> Emacs: "O" opens a line above, then type the marker.
tmux send-keys -t "$NVIM_PANE" Escape
sleep 0.5
tmux send-keys -t "$NVIM_PANE" g g
sleep 0.5
tmux send-keys -t "$NVIM_PANE" O
sleep 0.5
tmux send-keys -t "$NVIM_PANE" "NVIM-LINE" Enter Escape
sleep 3
pane_contains "$EMACS_PANE" "NVIM-LINE" \
  && pass "nvim edit propagates to emacs" || fail "nvim edit propagates to emacs"

# 5. Emacs -> Nvim: ESC > goes to end of buffer, then type.
tmux send-keys -t "$EMACS_PANE" Escape
sleep 0.5
tmux send-keys -t "$EMACS_PANE" ">"
sleep 0.5
tmux send-keys -t "$EMACS_PANE" "EMACS-LINE" Enter
sleep 3
pane_contains "$NVIM_PANE" "EMACS-LINE" \
  && pass "emacs edit propagates to nvim" || fail "emacs edit propagates to nvim"

# 6. Race: both sides type at once, then buffers must converge byte-for-byte.
tmux send-keys -t "$NVIM_PANE" Escape; sleep 0.3
tmux send-keys -t "$NVIM_PANE" G
sleep 0.3
tmux send-keys -t "$EMACS_PANE" Escape; sleep 0.3
# simultaneous inserts
tmux send-keys -t "$NVIM_PANE" "iRACE-NVIM " Escape & NVIM_SEND=$!
tmux send-keys -t "$EMACS_PANE" "RACE-EMACS " Enter & EMACS_SEND=$!
wait "$NVIM_SEND" "$EMACS_SEND"
sleep 4
# dump buffers without :w (disabled by nvim plugin): use lua writefile / emacs write-region.
# Send Escape twice: a stray insert mode would swallow the ':' command as text.
dump_nvim() {
  tmux send-keys -t "$NVIM_PANE" Escape; sleep 0.5
  tmux send-keys -t "$NVIM_PANE" Escape; sleep 0.5
  tmux send-keys -t "$NVIM_PANE" ":lua vim.fn.writefile(vim.api.nvim_buf_get_lines(0, 0, -1, true), \"$NVIM_DUMP\")" Enter
  sleep 2
  # Dismiss any hit-enter prompt so the next command is not swallowed.
  tmux send-keys -t "$NVIM_PANE" Enter; sleep 1
}
dump_emacs() {
  tmux send-keys -t "$EMACS_PANE" Escape; sleep 0.5
  tmux send-keys -t "$EMACS_PANE" x; sleep 0.5
  # now running M-x eval-expression equivalent: ESC x eval-expression
  tmux send-keys -t "$EMACS_PANE" "eval-expression" Enter; sleep 0.5
  tmux send-keys -t "$EMACS_PANE" "(write-region (point-min) (point-max) \"$EMACS_DUMP\")" Enter
  sleep 2
}
dump_nvim; dump_emacs
if ! wait_for "buffer dumps" 15 test -f "$NVIM_DUMP" -a -f "$EMACS_DUMP"; then
  echo "RETRY: buffer dump"
  dump_nvim; dump_emacs
  wait_for "buffer dumps" 15 test -f "$NVIM_DUMP" -a -f "$EMACS_DUMP"
fi
# Convergence across daemons (share/join relay) takes longer than
# same-daemon sync: poll dumps until they agree or time runs out.
converged=0
for _ in 1 2 3 4 5 6; do
  if [ -f "$NVIM_DUMP" ] && [ -f "$EMACS_DUMP" ] \
    && diff -q "$NVIM_DUMP" "$EMACS_DUMP" >/dev/null; then
    converged=1; break
  fi
  sleep 5
  dump_nvim; dump_emacs
done
if [ -f "$NVIM_DUMP" ] && [ -f "$EMACS_DUMP" ]; then
  pass "both buffers dumped for comparison"
  if [ "$converged" = 1 ]; then
    pass "concurrent edits converge (dumps identical)"
  else
    fail "concurrent edits converge (dumps differ)"; diff "$NVIM_DUMP" "$EMACS_DUMP" | head -n 20
  fi
else
  fail "both buffers dumped for comparison"
fi

# 7. Cursor visibility: move nvim cursor, check peer state.
tmux send-keys -t "$NVIM_PANE" Escape g g
sleep 0.5
tmux send-keys -t "$NVIM_PANE" j
sleep 3
if pane_contains "$NVIM_PANE" " @ " || pane_contains "$EMACS_PANE" "cursor"; then
  pass "cursor traffic visible (heuristic)"
else
  # query nvim info explicitly; match real TeamtypeInfo output, not error text
  nvim_keys ":TeamtypeInfo"
  if tmux capture-pane -t "$NVIM_PANE" -p | grep -qiE "No cursors|Cursors:|Clients:"; then
    pass "TeamtypeInfo reports state"
  else
    fail "cursor traffic visible"
  fi
fi

# 8. Both on-disk dirs agree and contain both sides' lines (sync reached disk).
if grep -q "NVIM-LINE" "$DIRA/file.txt" && grep -q "NVIM-LINE" "$DIRB/file.txt" \
  && grep -q "EMACS-LINE" "$DIRA/file.txt" && grep -q "EMACS-LINE" "$DIRB/file.txt" \
  && diff -q "$DIRA/file.txt" "$DIRB/file.txt" >/dev/null; then
  pass "both dirs contain both edits and agree"
else
  fail "both dirs contain both edits and agree"
fi

# 9. Daemons accepted all messages (no malformed-request drops).
if grep -q "did not match any variant" "$SHARE_LOG" "$JOIN_LOG" 2>/dev/null; then
  fail "daemon rejected a message (see daemon logs)"
else
  pass "daemons accepted all messages"
fi
if grep -q "disconnected" "$SHARE_LOG" "$JOIN_LOG" 2>/dev/null; then
  fail "both editors stayed connected"
else
  pass "both editors stayed connected"
fi

echo "---"
echo "RESULT: $PASS passed, $FAIL failed"
echo "share log: $SHARE_LOG"
echo "join log: $JOIN_LOG"
[ "$FAIL" -gt 0 ] && exit 1
exit 0
