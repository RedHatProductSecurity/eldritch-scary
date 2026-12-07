;;; eldritch-scary.el --- Agent terminals with scoped editor access -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (vterm "0.0.1"))
;; Keywords: tools, terminals

;;; Commentary:
;; Public entry point for Eldritch Scary.  Implementation and legacy command
;; names remain available for existing configurations and extension authors.

;;; Code:
(require 'eldritch-horror)

(defvaralias 'eldritch-scary-cli-command 'codex-code-cli-command)
(defvaralias 'eldritch-scary-cli-arguments 'codex-code-cli-arguments)
(defvaralias 'eldritch-scary-auto-show 'codex-code-auto-show)
(defvaralias 'eldritch-scary-use-project-context 'codex-code-use-project-context)

(defalias 'eldritch-scary-attach #'eldritch-horror-attach)
(defalias 'eldritch-scary-reload #'eldritch-horror-reload)
(defalias 'eldritch-scary-pane-id-mode #'codex-emacs-pane-id-mode)
(defalias 'eldritch-scary-roots-manage #'codex-emacs-roots-manage)
(defalias 'eldritch-scary-link-thread #'codex-code-link-thread)

(defvar eldritch-scary-command-map (make-sparse-keymap)
  "Prefix keymap for Eldritch Scary commands.")

;; Keep the implementation's keymap intact for existing users.  Publish the
;; same operations under the package name for help and command discovery.
(dolist (entry codex-code--commands)
  (let* ((implementation (nth 2 entry))
         (suffix
          (or (cdr (assq implementation
                         '((codex-git-review . "git-review")
                           (eldritch-horror-scope . "scope")
                           (eldritch-horror-vterm-copy-handoff . "copy-handoff")
                           (codex-emacs-refresh-buffer . "refresh-buffer")
                           (codex-emacs-highlight-visit . "highlight-visit")
                           (codex-emacs-highlight-clear-buffer . "highlight-clear")
                           (codex-emacs-panes-balance-vertical . "balance-vertical")
                           (codex-emacs-panes-balance-horizontal . "balance-horizontal"))))
              (string-remove-prefix "codex-code-" (symbol-name implementation))))
         (public (intern (concat "eldritch-scary-" suffix))))
    (defalias public implementation)
    (define-key eldritch-scary-command-map (vector (car entry)) public)))

(defalias 'eldritch-scary-menu #'codex-code-menu)
(define-key eldritch-scary-command-map (kbd "?") #'eldritch-scary-menu)

(defvar eldritch-scary-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c a") eldritch-scary-command-map)
    map)
  "Keymap for `eldritch-scary-mode'.")

;;;###autoload
(define-minor-mode eldritch-scary-mode
  "Use Eldritch Scary commands in the current buffer.
\{eldritch-scary-mode-map}"
  :lighter " Scary"
  :keymap eldritch-scary-mode-map
  :group 'codex-code)

(provide 'eldritch-scary)
;;; eldritch-scary.el ends here
