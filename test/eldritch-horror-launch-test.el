;;; eldritch-horror-launch-test.el --- Actual CLI session launch -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'ert)
(require 'eldritch-horror)
(require 'vterm)

(ert-deftest eldritch-launch-creates-attached-live-session-with-routing ()
  (let ((codex-code-cli-command "/bin/sh")
        (codex-code-cli-arguments
         '("-c" "printf 'LAUNCH_%s:%s\\n' READY \"$ELDRITCH_VTERM_TTY\"; exec cat"))
        (vterm-shell "/bin/bash --noprofile --norc")
        (vterm-mode-hook nil)
        (vterm-exit-functions nil)
        (vterm-kill-buffer-on-exit nil)
        buffer)
    (unwind-protect
        (save-window-excursion
          (setq buffer (codex-code--create-session temporary-file-directory))
          (with-current-buffer buffer
            (set-process-query-on-exit-flag (get-buffer-process buffer) nil)
            (should eldritch-horror-vterm-mode)
            (should (equal eldritch-horror--roots
                           (list (file-name-as-directory (file-truename temporary-file-directory)))))
            (should (equal vterm-eval-cmds eldritch-horror-vterm--commands))
            (let ((deadline (+ (float-time) 5)))
              (while (and (< (float-time) deadline)
                          (not (string-match-p "LAUNCH_READY:/dev/pts/" (buffer-string))))
                (accept-process-output (get-buffer-process buffer) 0.05)))
            (should (string-match-p "LAUNCH_READY:/dev/pts/" (buffer-string)))
            (should (eq buffer (codex-code--find-session temporary-file-directory)))
            (delete-process (get-buffer-process buffer))
            (should-not (codex-code--find-session temporary-file-directory))))
      (when (buffer-live-p buffer)
        (with-current-buffer buffer
          (eldritch-horror-vterm-mode -1)
          (when (process-live-p (get-buffer-process buffer))
            (set-process-query-on-exit-flag (get-buffer-process buffer) nil)
            (delete-process (get-buffer-process buffer))))
        (kill-buffer buffer)))))
