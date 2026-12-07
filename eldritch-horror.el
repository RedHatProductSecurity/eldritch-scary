;;; eldritch-horror.el --- Agent terminals with scoped editor access -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
;; Keywords: tools, terminals
;;; Commentary:
;; Run an agent CLI in vterm with scoped native editor requests.
;; Existing codex-* editing commands keep their names for keymap compatibility.
;;; Code:
(require 'codex-emacs-view)
(require 'codex-code)

(defvar-local eldritch-horror--root nil "Fixed launch directory.")
(defvar-local eldritch-horror--roots nil "Directories this session may request.")
(defvar-local eldritch-horror--generation nil "Identity of this attachment.")

(dolist (variable '(eldritch-horror--root eldritch-horror--roots
                    eldritch-horror--generation))
  (put variable 'risky-local-variable t))

(defun eldritch-horror--session ()
  "Choose a managed session for an interactive user command."
  (if eldritch-horror--generation (current-buffer)
    (let ((buffers (cl-remove-if-not
                    (lambda (b) (buffer-local-value 'eldritch-horror--generation b))
                    (buffer-list))))
      (unless buffers (user-error "No attached agent sessions"))
      (if (= (length buffers) 1) (car buffers)
        (get-buffer (completing-read "Agent session: " (mapcar #'buffer-name buffers) nil t))))))

(defun eldritch-horror-scope ()
  "Show, add, remove or replace the selected session's allowed directories.
Only an interactive user command changes scope; removing every root denies all
requests.  Existing visible buffers are not closed when permission is removed."
  (interactive)
  (let* ((session (eldritch-horror--session))
         (action (read-char-choice "Session scope: [s]how [a]dd [r]emove [R]eplace: " '(?s ?a ?r ?R)))
         (roots (buffer-local-value 'eldritch-horror--roots session))
         (directory (pcase action
                      ((or ?a ?R) (codex-emacs-path--directory
                                   (read-directory-name "Allow directory: " nil nil t)))
                      (?r (unless roots (user-error "Scope is already empty"))
                          (completing-read "Remove directory: " roots nil t)))))
    (with-current-buffer session
      (setq eldritch-horror--roots
            (pcase action
              (?a (delete-dups (cons directory roots)))
              (?r (delete directory (copy-sequence roots)))
              (?R (list directory))
              (_ roots)))
      (message "%s scope: %s" (buffer-name) (or eldritch-horror--roots "none (deny all)")))))

(require 'eldritch-horror-commands)

(defun eldritch-horror--perform (origin operation path &optional start end staged options)
  "Perform validated operation data for ORIGIN."
  (eldritch-horror-command-run origin operation path start end staged options))

(require 'eldritch-horror-vterm)

;;;###autoload
(defun eldritch-horror-reload ()
  "Reload the saved launcher, vterm adapter, and shared integration code.
Preserve running sessions and their scope.  Refuse unsaved integration buffers;
reloading cannot change the environment of an already-running CLI."
  (interactive)
  (let* ((directory (file-name-directory
                     (or (symbol-file 'eldritch-horror-reload 'defun)
                         (locate-library "eldritch-horror"))))
         (files (mapcar (lambda (name) (expand-file-name name directory))
                        '("codex-emacs-request.el" "codex-emacs-path.el"
                          "codex-emacs-highlight.el" "codex-emacs-panes.el"
                          "codex-safe-navigation.el" "codex-emacs-git-diff.el"
                          "codex-emacs-review.el" "codex-emacs-view.el"
                          "codex-git-review.el" "codex-code.el"
                          "eldritch-horror-commands.el" "eldritch-horror-vterm.el"
                          "eldritch-horror.el" "eldritch-scary.el"))))
    (dolist (file files)
      (unless (file-readable-p file)
        (user-error "Cannot reload missing or unreadable integration source: %s" file))
      (when-let* ((buffer (find-buffer-visiting file)))
        (when (buffer-modified-p buffer)
          (user-error "Unsaved integration edits preserved; save %s before reloading" file))))
    (save-current-buffer
      (save-selected-window
        (dolist (file files) (load file nil t t))))
    (message "Eldritch integration reloaded; running CLI environments are unchanged")))

(defun eldritch-horror-attach (root)
  "Attach the current vterm to ROOT, without restarting its process.
Called by the launch workflow; interactive attachment uses a user-chosen root."
  (interactive "DAgent session root: ")
  (unless (derived-mode-p 'vterm-mode) (user-error "Select a vterm buffer"))
  (when eldritch-horror-vterm-mode (user-error "Session already attached; use C-c a p"))
  (let ((directory (codex-emacs-path--directory root)))
    (setq eldritch-horror--root directory
          eldritch-horror--roots (list directory))
    (eldritch-horror-vterm-mode 1)))

(provide 'eldritch-horror)
;;; eldritch-horror.el ends here
