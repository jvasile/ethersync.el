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

Requires: `teamtype`, `emacs`, `nvim`, `tmux`.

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

## What it checks

1. Daemon starts, `.teamtype/socket` appears.
2. Nvim connects (`Connected to Teamtype daemon!`).
3. Emacs connects (`Connected!` in `*Messages*` / mode line).
4. Initial `open` content matches on both sides.
5. Nvim edit propagates to Emacs.
6. Emacs edit propagates to Nvim.
7. Concurrent edits from both sides converge (race check).
8. Remote cursor is received (Nvim `:TeamtypeInfo` lists a cursor,
   or Emacs `*Messages*` shows `Received cursor`).
9. Buffers match byte-for-byte at the end (dump comparison).
10. Daemon accepts all messages; both editors stay connected.

Buffer contents are dumped without using `:w` (disabled by the Nvim
plugin) via `writefile()` in Nvim and `write-region` in Emacs,
plus the on-disk daemon state.

## Files

- `emacs/tests/emacs_nvim.sh` - the cross-editor harness (executable).
- `emacs/tests/emacs_emacs.sh` - the Emacs self-test harness (executable).
- `emacs/tests/emacs_init.el` - minimal Emacs init: loads `ethersync.el`,
  auto-connects files under `$TESTDIR`, suppresses on-disk-change
  prompts the way the Nvim plugin does.
- `emacs/tests/nvim_init.lua` - minimal Nvim init: adds `nvim/` to runtime path.
