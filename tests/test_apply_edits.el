;;; Trailing-newline regression tests for `ethersync--apply-text-edits'. -*- lexical-binding: t -*-
;;; No daemon: each case builds a buffer, applies one delta, and judges
;;; the result against FILE SEMANTICS (the edit applied to the file
;;; text). The six cases mirror nvim/tests/test_apply_edits.lua
;;; case-for-case so both plugins are held to the same expectations.
;;; Run via test_apply_edits.sh (batch mode).

(defvar test-ae-failures 0)
(defvar test-ae-total 0)

(defun test-ae-delta (sline schar eline echar replacement)
  "One-element delta list inserting REPLACEMENT over the given range."
  (list (list :range (list :start (list :line sline :character schar)
                           :end (list :line eline :character echar))
              :replacement replacement)))

(defun test-ae-run (name initial delta expected)
  "Apply DELTA to INITIAL text, compare resulting buffer to EXPECTED."
  (setq test-ae-total (1+ test-ae-total))
  (with-temp-buffer
    (insert initial)
    (condition-case err
        (progn
          (ethersync--apply-text-edits delta nil t)
          (let ((got (buffer-string)))
            (if (equal got expected)
                (message "PASS: %s" name)
              (setq test-ae-failures (1+ test-ae-failures))
              (message "FAIL: %s\n  expected: %S\n  got:      %S"
                       name expected got))))
      (error
       (setq test-ae-failures (1+ test-ae-failures))
       (message "FAIL: %s\n  error: %s" name err)))))

(defun test-ae-run-seq (name initial deltas expected)
  "Apply each delta in DELTAS in order, compare to EXPECTED.
Mirrors the multi-op Nvim test: the same op stream must produce the
same buffer in both plugins."
  (setq test-ae-total (1+ test-ae-total))
  (with-temp-buffer
    (insert initial)
    (condition-case err
        (progn
          (dolist (delta deltas)
            (ethersync--apply-text-edits delta nil t))
          (let ((got (buffer-string)))
            (if (equal got expected)
                (message "PASS: %s" name)
              (setq test-ae-failures (1+ test-ae-failures))
              (message "FAIL: %s\n  expected: %S\n  got:      %s"
                       name expected got))))
      (error
       (setq test-ae-failures (1+ test-ae-failures))
       (message "FAIL: %s\n  error: %s" name err)))))

;; 1. Past-end insert with trailing newline.
;; File "a\n" + insert "B\n" after EOF = "a\nB\n".
(test-ae-run "past-end insert with trailing newline"
             "a\n" (test-ae-delta 1 0 1 0 "B\n") "a\nB\n")

;; 2. In-bounds end-of-content insert with trailing newline.
;; File "a\n" + insert "B\n" at end of "a" = "aB\n\n".
(test-ae-run "in-bounds insert with trailing newline"
             "a\n" (test-ae-delta 0 1 0 1 "B\n") "aB\n\n")

;; 3. Multi-line insert ending with newline at past-end.
;; File "a\n" + insert "B\nC\n" after EOF = "a\nB\nC\n".
(test-ae-run "past-end multi-line insert with trailing newline"
             "a\n" (test-ae-delta 1 0 1 0 "B\nC\n") "a\nB\nC\n")

;; 4. Past-end insert without trailing newline (control).
;; File "a\n" + insert "B" after EOF = "a\nB".
(test-ae-run "past-end insert without trailing newline"
             "a\n" (test-ae-delta 1 0 1 0 "B") "a\nB")

;; 5. Peer-typed line plus Enter at EOF (cross-editor race shape).
;; File "line two\n" + insert "RACE-EMACS \n" after EOF.
(test-ae-run "past-end line plus newline at EOF"
             "line two\n" (test-ae-delta 1 0 1 0 "RACE-EMACS \n")
             "line two\nRACE-EMACS \n")

;; 6. Same text inserted at end of content instead of past-end.
;; File "line two\n" + insert at end of "line two".
(test-ae-run "in-bounds line plus newline at end of content"
             "line two\n" (test-ae-delta 0 8 0 8 "RACE-EMACS \n")
             "line twoRACE-EMACS \n\n")

;; 7. Exact op stream the daemon broadcast to Nvim during a failed
;; cross-editor race (logged 2026-12-08), applied to Nvim's pre-receive
;; buffer. File semantics says the result keeps a trailing empty
;; line -- which is what Nvim produced, and which the daemon's own
;; persisted truth does NOT contain. So apply is faithful here; the
;; non-convergence is in the daemon's broadcast content, not in either
;; plugin's apply path. Mirrors the Nvim test of the same name.
(test-ae-run-seq "logged cross-editor race stream applies faithfully"
                 "PEER-A-LINE\nline one\nline two\nPEER-B-LINE\nRACE-B \n\n"
                 (list (test-ae-delta 6 0 6 0 "R")
                       (test-ae-delta 6 1 6 1 "AC")
                       (test-ae-delta 6 3 6 3 "E")
                       (test-ae-delta 6 4 6 4 "-A")
                       (test-ae-delta 6 6 6 6 " ")
                       (test-ae-delta 6 6 6 6 "\n")
                       (list (list :range (list :start (list :line 7 :character 0)
                                                :end (list :line 7 :character 1))
                                   :replacement "")))
                 "PEER-A-LINE\nline one\nline two\nPEER-B-LINE\nRACE-B \n\nRACE-A\n")

(message "---\nRESULT: %d failed of %d" test-ae-failures test-ae-total)
(kill-emacs (if (zerop test-ae-failures) 0 1))
