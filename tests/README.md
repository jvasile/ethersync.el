# Cross-editor tests: Emacs plugin vs Nvim plugin, and self-tests

- `emacs_nvim.sh`: one `teamtype share` daemon on dir A plus one
  `teamtype join` daemon on dir B, terminal Emacs
  (`emacs/ethersync.el`) on A plus terminal Nvim (`nvim/` plugin) on B.
  The peers use separate on-disk dirs synced only via share/join, so
  they can only converge through the editor protocol. See below for
  what it checks.
- `emacs_emacs.sh`: same harness with two terminal Emacs peers
  (dir A and dir B).
  Passes 14/14, including the concurrent-edits race check
  (byte-identical dumps). Same-editor races converge in both plugins;
  the one remaining `emacs_nvim.sh` race diff only appears
  cross-editor.
- The Nvim<->Nvim counterpart lives in `nvim/tests/` and passes 15/15.

## Run

```sh
./emacs/tests/emacs_nvim.sh
./emacs/tests/emacs_nvim.sh --keep   # leave tmux session and temp dir for inspection
./emacs/tests/emacs_emacs.sh
```

Requires: `teamtype`, `emacs`, `nvim`, `tmux`. The `emacs_emacs.sh`
suite needs only `teamtype`, `emacs`, `tmux`.

## Unit tests (no daemon)

`test_apply_edits.sh` runs six headless cases against
`ethersync--apply-text-edits`, judging each result against file
semantics. The six cases mirror `nvim/tests/test_apply_edits.lua`
case-for-case so both plugins are held to the same expectations.
Currently 6/6 pass. (The first run of this test caught a real bug in
the echo-suppression fix: the synchronous flush/discard fetches
assert-failed on buffers with no registered tracker, silently
no-opping every apply. Fetches are now skipped when no tracker is
registered.)

## What it checks (same 17 checks in all three suites)

1. Share daemon prints join code.
2. Parsed join code.
3. Dir A daemon socket appears.
4. Dir B daemon socket appears.
5. Join populates dir B.
6. Peer A shows initial content.
7. Peer B shows initial content.
8. Peer A ready (managed mode / daemon connection).
9. Peer B ready (managed mode / daemon connection).
10. Peer A edit propagates to peer B (top insert `PEER-A-LINE`).
11. Peer B edit propagates to peer A (bottom append `PEER-B-LINE`).
12. Both buffers dumped for comparison.
13. Concurrent edits converge (dumps identical; quiescence polling).
14. Peer B observes peer A's cursor.
15. Both on-disk dirs contain both edits and agree.
16. Daemons accepted all messages.
17. Both editors stayed connected.

Buffer contents are dumped without using `:w` (disabled by the Nvim
plugin) via `writefile()` in Nvim and `write-region` in Emacs.

## Known failures (plugin bugs, not harness bugs)

As of 2026-12-08 the run ends 12 passed / 1 failed.

Fixed and verified by this harness:

- The Emacs plugin's `open` notification (`emacs/ethersync.el`,
  `ethersync--signal-open`) sent only `(:uri ...)` while the daemon
  expects `content` as well (compare `nvim/lua/teamtype.lua:242`,
  `{uri, content}`). The daemon rejected the message and dropped the
  Emacs client. Fixed: send buffer content in `open`.
- `ethersync--signal-edit` called `(jsonrpc--call-deferred server)`
  with `server` unbound, so Emacs edits raised void-variable instead
  of being sent. Fixed: bind the current server.
- Emacs sent its own edit counter as `revision` (first edit: 1) while
  the daemon expects the count of daemon edits seen (first edit: 0)
  and silently ignores mismatched edits (verified with a raw
  JSON-RPC probe). Fixed: new buffer-local `ethersync--daemon-revision`
  counter, reset on `open`, incremented when applying daemon edits,
  sent as `revision` -- mirroring the Nvim plugin's `daemon_revision`.

Remaining failure: the concurrent-edits race check. Root causes found
and fixed along the way:

- The Emacs plugin echoed every received daemon edit back to the
  daemon (duplicating content for all peers, e.g. `NVIM-LINENVIM-LINE`
  on disk). `ethersync--daemon-edit` never suppresses anything because
  `track-changes-fetch` runs after the change hooks, always outside the
  flag's extent. Fixed: flush pending local edits, then apply, then
  synchronously consume the applied records while the flag is set;
  count only sent edits in `ethersync--versioned-identifier`. (Binding
  `inhibit-modification-hooks` instead was tried and reverted: the
  unrecorded change trips track-changes' out-of-sync tripwire
  `before = 'error`, which permanently stops all sending.)
- With echo fixed, the Emacs side converges byte-for-byte with the
  daemon's on-disk state. The Nvim<->Nvim suite (`nvim/tests/`)
  converges including its own race check, and the Emacs<->Emacs race
  here also converges once the harness polls for quiescence (sync
  across the share/join relay takes longer than same-daemon sync).
  The one remaining `emacs_nvim.sh` race diff is stable across 30+s
  of polling: one spurious trailing blank line on the Nvim side when
  applying the peer-typed trailing newline at end-of-buffer. Same-
  editor races converge on both sides, so it involves the
  cross-editor op shape, not either plugin's same-side logic.

The Nvim plugin has a separate defect exposed by `:TeamtypeInfo` when a
peer cursor is known: `nvim/lua/teamtype/cursor.lua` `list_cursors`
signals `attempt to concatenate a userdata value`.

## Diagnostics

The plugin has built-in logging controlled by `ethersync-verbosity`
(0 errors only, 1 also connections and revision mismatches, 2 also
every edit and cursor message sent and received with revisions,
deltas, and buffer md5s before/after apply). `ethersync-log-file`,
when set, receives the same lines in a file the harness collects.
The test init sets verbosity 2 and points the log at a per-run,
per-peer file. On a race failure the harness prints the relevant
send/apply/mismatch lines from that log.

## Files

- `emacs/tests/emacs_nvim.sh` - the cross-editor harness (executable).
- `emacs/tests/emacs_emacs.sh` - the Emacs self-test harness (executable).
- `emacs/tests/emacs_init.el` - minimal Emacs init: loads `ethersync.el`,
  auto-connects files under `$TESTDIR`, suppresses on-disk-change
  prompts the way the Nvim plugin does.
- `emacs/tests/nvim_init.lua` - minimal Nvim init: adds `nvim/` to runtime path.
- `emacs/tests/test_apply_edits.sh` + `test_apply_edits.el` - headless
  trailing-newline unit tests for `ethersync--apply-text-edits` (exit 1
  on failure).
