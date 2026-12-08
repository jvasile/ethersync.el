# Cross-editor test: Emacs plugin vs Nvim plugin

Runs one Teamtype daemon on a temp dir, opens the same file in
terminal Emacs (`emacs/ethersync.el`) and terminal Nvim
(`nvim/` plugin) inside tmux, drives edits from both sides,
and checks convergence.

## Run

```sh
./emacs/tests/emacs_nvim.sh
./emacs/tests/emacs_nvim.sh --keep   # leave tmux session and temp dir for inspection
```

Requires: `teamtype`, `emacs`, `nvim`, `tmux`.

## Known failures (plugin bugs, not harness bugs)

As of 2026-12-08 the run ends 6 passed / 7 failed. All propagation
failures trace to one root cause, visible in the daemon log:

    Error for JSON-RPC request: ... "Invalid request: data did not match
    any variant of untagged enum IncomingMessage" ...
    Editor #1 disconnected.

The Emacs plugin's `open` notification (`emacs/ethersync.el`,
`ethersync--signal-open`) sends only `(:uri ...)` while the daemon
expects `content` as well (compare `nvim/lua/teamtype.lua:242`,
`{uri, content}`). The daemon rejects the message and drops the Emacs
client, so no edit flows in either direction afterwards.

Secondary defect in the same file: `ethersync--signal-edit` calls
`(jsonrpc--call-deferred server)` with `server` unbound, so Emacs
edits raise void-variable instead of being sent.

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

- `emacs/tests/emacs_nvim.sh` - the harness (executable).
- `emacs/tests/emacs_init.el` - minimal Emacs init: loads `ethersync.el`,
  auto-connects files under `$TESTDIR`, suppresses on-disk-change
  prompts the way the Nvim plugin does.
- `emacs/tests/nvim_init.lua` - minimal Nvim init: adds `nvim/` to runtime path.
