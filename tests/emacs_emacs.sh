#!/usr/bin/env bash
# Self-test: Emacs plugin <-> Emacs plugin via one Teamtype daemon.
# See emacs/tests/README.md. Requires: teamtype, emacs, tmux.
set -u
KEEP=0
[ "${1:-}" = "--keep" ] && KEEP=1

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(dirname "$(dirname "$SCRIPT_DIR")")"
EMACS_PLUGIN_DIR="$(dirname "$SCRIPT_DIR")"

for bin in teamtype emacs tmux; do
  command -v "$bin" >/dev/null || { echo "FAIL: missing $bin"; exit 1; }
done

# WORKDIR holds the two peer dirs plus logs/dumps (outside the shared
# dirs so the daemon watchers ignore them). The peers use separate
# on-disk dirs synced only via share/join, so they can only converge
# through the editor protocol.
WORKDIR="$(mktemp -d /tmp/teamtype-emacs-emacs-XXXXXX)"
DIRA="$WORKDIR/a"; DIRB="$WORKDIR/b"
mkdir -p "$DIRA" "$DIRB"
export DIRA DIRB EMACS_PLUGIN_DIR
SESSION="tt-ee-$(basename "$WORKDIR")"
SHARE_LOG="$WORKDIR/share.log"
JOIN_LOG="$WORKDIR/join.log"
DUMP_A="$WORKDIR/dump_a.txt"
DUMP_B="$WORKDIR/dump_b.txt"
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

# 3. tmux with two terminal peers, one per dir (emacs/emacs).
# NOTE: do not hardcode window indexes; tmux may set base-index 1.
EMACS_LOG_A="$WORKDIR/emacs_a.log"; EMACS_LOG_B="$WORKDIR/emacs_b.log"
PEER_A="$(tmux new-session -d -P -F '#{pane_id}' -s "$SESSION" -x 200 -y 50 \
  env TESTDIR="$DIRA" EMACS_PLUGIN_DIR="$EMACS_PLUGIN_DIR" EMACS_LOG="$EMACS_LOG_A" \
      emacs -nw -Q -l "$SCRIPT_DIR/emacs_init.el" "$DIRA/file.txt")"
PEER_B="$(tmux split-window -h -P -F '#{pane_id}' -t "$SESSION" \
  env TESTDIR="$DIRB" EMACS_PLUGIN_DIR="$EMACS_PLUGIN_DIR" EMACS_LOG="$EMACS_LOG_B" \
      emacs -nw -Q -l "$SCRIPT_DIR/emacs_init.el" "$DIRB/file.txt")"
if wait_for "peer A shows file" 30 pane_contains "$PEER_A" "line one"; then
  pass "peer A shows initial content"
else
  fail "peer A shows initial content"
fi
if wait_for "peer B shows file" 30 pane_contains "$PEER_B" "line one"; then
  pass "peer B shows initial content"
else
  fail "peer B shows initial content"
fi
# Managed buffers show an [ethersync...] mode-line tag.
if wait_for "peer A managed mode" 30 pane_contains "$PEER_A" "ethersync"; then
  pass "peer A enters managed mode"
else
  fail "peer A enters managed mode"
fi
if wait_for "peer B managed mode" 30 pane_contains "$PEER_B" "ethersync"; then
  pass "peer B enters managed mode"
else
  fail "peer B enters managed mode"
fi

# 4. Peer A -> peer B: M-< goes to beginning, then type the marker.
tmux send-keys -t "$PEER_A" Escape
sleep 0.5
tmux send-keys -t "$PEER_A" "<"
sleep 0.5
tmux send-keys -t "$PEER_A" "PEER-A-LINE" Enter
sleep 1
if wait_for "peer A -> peer B" 20 pane_contains "$PEER_B" "PEER-A-LINE"; then
  pass "peer A edit propagates to peer B"
else
  fail "peer A edit propagates to peer B"
fi

# 5. Peer B -> peer A: M-> goes to end of buffer, then type.
tmux send-keys -t "$PEER_B" Escape
sleep 0.5
tmux send-keys -t "$PEER_B" ">"
sleep 0.5
tmux send-keys -t "$PEER_B" "PEER-B-LINE" Enter
sleep 1
if wait_for "peer B -> peer A" 20 pane_contains "$PEER_A" "PEER-B-LINE"; then
  pass "peer B edit propagates to peer A"
else
  fail "peer B edit propagates to peer A"
fi

# 6. Race: both sides type at end of buffer at once, then buffers must
# converge byte-for-byte. Both sides append a trailing-newline line,
# the shape under investigation (see README).
tmux send-keys -t "$PEER_A" Escape; sleep 0.3
tmux send-keys -t "$PEER_A" ">"; sleep 0.3
tmux send-keys -t "$PEER_B" Escape; sleep 0.3
tmux send-keys -t "$PEER_B" ">"; sleep 0.3
# simultaneous inserts
tmux send-keys -t "$PEER_A" "RACE-A " Enter & SEND_A=$!
tmux send-keys -t "$PEER_B" "RACE-B " Enter & SEND_B=$!
wait "$SEND_A" "$SEND_B"
sleep 4
# dump buffers via write-region through eval-expression (ESC x).
dump_peer() { # <pane> <file>
  tmux send-keys -t "$1" Escape; sleep 0.5
  tmux send-keys -t "$1" x; sleep 0.5
  tmux send-keys -t "$1" "eval-expression" Enter; sleep 0.5
  tmux send-keys -t "$1" "(write-region (point-min) (point-max) \"$2\")" Enter
  sleep 2
}
dump_peer "$PEER_A" "$DUMP_A"; dump_peer "$PEER_B" "$DUMP_B"
if ! wait_for "buffer dumps" 15 test -f "$DUMP_A" -a -f "$DUMP_B"; then
  echo "RETRY: buffer dump"
  dump_peer "$PEER_A" "$DUMP_A"; dump_peer "$PEER_B" "$DUMP_B"
  wait_for "buffer dumps" 15 test -f "$DUMP_A" -a -f "$DUMP_B"
fi
# Convergence across daemons (share/join relay) takes longer than
# same-daemon sync: poll dumps until they agree or time runs out.
converged=0
for _ in 1 2 3 4 5 6; do
  if [ -f "$DUMP_A" ] && [ -f "$DUMP_B" ] \
    && diff -q "$DUMP_A" "$DUMP_B" >/dev/null; then
    converged=1; break
  fi
  sleep 5
  dump_peer "$PEER_A" "$DUMP_A"; dump_peer "$PEER_B" "$DUMP_B"
done
if [ -f "$DUMP_A" ] && [ -f "$DUMP_B" ]; then
  pass "both buffers dumped for comparison"
  if [ "$converged" = 1 ]; then
    pass "concurrent edits converge (dumps identical)"
  else
    fail "concurrent edits converge (dumps differ)"; diff "$DUMP_A" "$DUMP_B" | head -n 20
    echo "--- plugin logs: mismatches and race edits (peer A) ---"
    grep -aE "mismatch|applied edit|send edit" "$EMACS_LOG_A" 2>/dev/null | tail -n 12
    echo "--- plugin logs: mismatches and race edits (peer B) ---"
    grep -aE "mismatch|applied edit|send edit" "$EMACS_LOG_B" 2>/dev/null | tail -n 12
  fi
else
  fail "both buffers dumped for comparison"
fi

# 7. Cursor visibility: move peer A, peer B should observe it.
# C-n moves down one line, which fires the cursor notification.
tmux send-keys -t "$PEER_A" Escape
sleep 0.3
tmux send-keys -t "$PEER_A" C-n
sleep 3
# Show peer B's *Messages* buffer, which logs received cursors.
tmux send-keys -t "$PEER_B" C-x b
sleep 0.5
tmux send-keys -t "$PEER_B" "*Messages*" Enter
sleep 1
if tmux capture-pane -t "$PEER_B" -p | grep -qi "Received cursor"; then
  pass "peer B observes peer A's cursor"
else
  fail "peer B observes peer A's cursor"
fi

# 8. Both on-disk dirs agree and contain both sides' lines (sync reached disk).
if grep -q "PEER-A-LINE" "$DIRA/file.txt" && grep -q "PEER-A-LINE" "$DIRB/file.txt" \
  && grep -q "PEER-B-LINE" "$DIRA/file.txt" && grep -q "PEER-B-LINE" "$DIRB/file.txt" \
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
echo "emacs plugin log A: $EMACS_LOG_A"
echo "emacs plugin log B: $EMACS_LOG_B"
[ "$FAIL" -gt 0 ] && exit 1
exit 0
