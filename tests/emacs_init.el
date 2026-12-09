;;; Minimal init for cross-editor test.  -*- lexical-binding: t -*-
;;; Loaded with: emacs -nw -Q -l test/emacs_init.el <file>
;;; TESTDIR and EMACS_PLUGIN_DIR come from the environment.
(defvar test-teamtype-dir (getenv "TESTDIR"))
(defvar test-plugin-dir (or (getenv "EMACS_PLUGIN_DIR")
                            (expand-file-name ".."
                                              (file-name-directory load-file-name))))
(add-to-list 'load-path test-plugin-dir)
(load (expand-file-name "ethersync.el" test-plugin-dir))
;; Built-in diagnostics for the test harness: maximum verbosity plus a
;; log file the harness can collect without touching live buffers.
(setq ethersync-verbosity 2
      ethersync-log-file (getenv "EMACS_LOG"))
;; Mirror what the Nvim plugin does (autoread off, FileChangedShell no-op):
;; the daemon writes converged state to disk, so on-disk change prompts
;; must not block editing.  (The plugin itself does not handle this yet.)
;; NOTE: `ask-user-about-supersession-threat' is a FUNCTION that must be
;; redefined (setting a variable of that name has no effect).  Returning
;; normally lets the edit proceed.  It lives in userlock.el, which loads
;; lazily on first use -- and loading it would clobber a plain top-level
;; defun (and with-eval-after-load does not reliably fire for it, since
;; userlock provides no feature).  So load it now and redefine after.
(load "userlock")
(defun ask-user-about-supersession-threat (filename) nil)
;; No lockfiles in the shared dir: they only add noise for the peer.
(setq create-lockfiles nil)
;; Auto-connect any file under TESTDIR to the test daemon.
;; Call the teamtype binary directly (system PATH); no shim needed.
(when test-teamtype-dir
  (setq test-teamtype-dir (file-truename test-teamtype-dir))
  (add-hook 'find-file-hook
            (lambda ()
              (when (and buffer-file-name
                         (string-prefix-p test-teamtype-dir
                                          (file-truename default-directory)))
                (unless ethersync--managed-mode
                  (condition-case err
                      (ethersync--connect `(transient . ,test-teamtype-dir)
                                          'ethersync-server
                                          `("teamtype" "client" "--directory"
                                            ,test-teamtype-dir))
                    (error (message "[test] ethersync connect failed: %s" err))))))))
