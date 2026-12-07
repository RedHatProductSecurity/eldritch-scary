;;; codex-terminal-test-helper.el --- Shared live vterm fixtures -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'ert)
(require 'codex-code)
(require 'vterm)

(defmacro codex-terminal-test--with-vterm (&rest body)
  "Run BODY with a real libvterm and an isolated cat process."
  (declare (indent 0))
  `(save-window-excursion
     (let ((buffer (generate-new-buffer " *codex redraw test*"))
           (vterm-shell "/bin/sh -c 'printf \"redraw-fixture-ready\\n\"; exec cat'")
           (vterm-timer-delay nil)
           (vterm-max-scrollback 200)
           ;; Allow batch Emacs's small frame to exercise genuine resizes.
           (vterm-min-window-width 10)
           (vterm-mode-hook nil)
           (vterm-exit-functions nil)
           (vterm-kill-buffer-on-exit nil)
           (enable-local-variables nil)
           (enable-dir-local-variables nil)
           (window-adjust-process-window-size-function
            #'window-adjust-process-window-size-smallest))
       (unwind-protect
           (progn
             (delete-other-windows)
             (switch-to-buffer buffer)
             (vterm-mode)
             (set-process-query-on-exit-flag vterm--process nil)
             ;; Wait until vterm's startup stty has finished before checking
             ;; dimensions.  Its subprocess supplies this readiness marker.
             (let ((deadline (+ (float-time) 2)))
               (while (and (< (float-time) deadline)
                           (not (string-match-p "redraw-fixture-ready" (buffer-string))))
                 (accept-process-output vterm--process 0.05))
               (should (string-match-p "redraw-fixture-ready" (buffer-string))))
             ,@body)
         (when (buffer-live-p buffer)
           (with-current-buffer buffer
             (when (timerp vterm--redraw-timer)
               (cancel-timer vterm--redraw-timer))
             (when (process-live-p (get-buffer-process buffer))
               (delete-process (get-buffer-process buffer))))
           (kill-buffer buffer))))))

(defun codex-terminal-test--output (text)
  "Queue fixture TEXT as received output in the real terminal emulator."
  (vterm--write-input vterm--term text))

(defun codex-terminal-test--process-size (process)
  "Read PROCESS's actual PTY dimensions as (ROWS COLUMNS)."
  (with-temp-buffer
    (should (zerop (call-process "stty" nil t nil "-F"
                                (process-tty-name process) "size")))
    (mapcar #'string-to-number (split-string (buffer-string)))))

(provide 'codex-terminal-test-helper)
;;; codex-terminal-test-helper.el ends here
