#!/usr/bin/env bash
# Focused regression tests for trailing-newline handling in
# ethersync.el's ethersync--apply-text-edits.
#
# No daemon: each case builds a buffer, applies one delta, and judges
# the result against FILE SEMANTICS. The six cases mirror
# nvim/tests/test_apply_edits.lua case-for-case.
#
# Run: ./emacs/tests/test_apply_edits.sh   (exit 1 on any failure)
set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

exec emacs -Q --batch -l "$SCRIPT_DIR/../ethersync.el" -l "$SCRIPT_DIR/test_apply_edits.el"
