;;; codex-safe-navigation.el --- Shared diff source safeguards -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Code:
(require 'diff-mode)
(require 'cl-lib)
(require 'codex-emacs-path)

(defun codex-safe-call (function &rest arguments)
  "Call FUNCTION with ARGUMENTS without applying file or directory locals."
  (let ((enable-local-variables nil) (enable-local-eval nil)
        (enable-dir-local-variables nil) (permanently-enabled-local-variables nil))
    (apply function arguments)))

(defun codex-safe-diff-goto-source ()
  "Visit a diff source without evaluating file or directory local settings.
Normal major mode hooks still run.  Existing buffers are not reverted."
  (interactive)
  (let ((find-name (symbol-function 'diff-find-file-name)))
    (cl-letf (((symbol-function 'diff-find-file-name)
               (lambda (&rest arguments)
                 ;; Inspect literal local candidates; never invoke a remote
                 ;; handler while diff-mode searches for a source filename.
                 (let* ((file-name-handler-alist nil)
                        (file (apply find-name arguments)))
                   (when file (codex-emacs-path-check file nil "diff source"))))))
      (codex-safe-call #'diff-goto-source))))

(provide 'codex-safe-navigation)
;;; codex-safe-navigation.el ends here
