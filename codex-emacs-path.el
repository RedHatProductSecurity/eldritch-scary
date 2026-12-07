;;; codex-emacs-path.el --- Local path acceptance and diagnostics -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Fixed input rules plus an optional directory allowlist for integration
;; requests.  This is not a sandbox for the full Emacs server or user hooks.

;;; Code:
(require 'cl-lib)

(defgroup codex-emacs-view nil
  "Local files shown through the Codex Emacs integration."
  :group 'tools)

(defcustom codex-emacs-view-allowed-roots 'auto
  "Directories allowed for launcher requests and guarded navigation.
Auto uses the first successfully displayed file's containing directory,
or the requested directory for a first standalone Git diff.  That root
stays fixed until changed, for this Emacs process.  A list permits only
its directories and descendants; nil permits none.  Use absolute directories
or ~/ paths.  Symlinks are resolved, and invalid entries fail closed.
Use `codex-emacs-roots-manage' to change roots for the current session,
or Customize to save a list for future sessions.
This option governs new launcher requests, guarded refresh, and diff navigation,
not existing buffers, ordinary Emacs commands, C-c a s
session launch, or arbitrary server Lisp."
  :type '(choice (const :tag "First file's directory, remembered for this session" auto)
                 (repeat :tag "Allowed directories (empty blocks access)" directory))
  :group 'codex-emacs-view)
(put 'codex-emacs-view-allowed-roots 'risky-local-variable t)

(defvar codex-emacs-path--initial-root nil
  "Canonical root established by the first successful display request.")
(defvar codex-emacs-path--pending-root nil
  "Root temporarily used while the first display request is validated.")

(defun codex-emacs-path--display (value)
  "Render VALUE as bounded ASCII with escaped quotes and control characters."
  (if (not (stringp value))
      (format "<%s>" (type-of value))
    (let ((index 0) (size 0) pieces truncated)
      (while (and (< index (length value)) (not truncated))
        (let* ((char (aref value index))
               (piece (cond ((= char ?\") "\\\"")
                            ((= char ?\\) "\\\\")
                            ((= char ?\n) "\\n")
                            ((= char ?\r) "\\r")
                            ((= char ?\t) "\\t")
                            ((<= 32 char 126) (char-to-string char))
                            ((<= char #xffff) (format "\\u%04x" char))
                            (t (format "\\U%08x" char)))))
          (if (> (+ size (length piece)) 160)
              (setq truncated t)
            (push piece pieces)
            (setq size (+ size (length piece)) index (1+ index)))))
      (concat "\"" (apply #'concat (nreverse pieces))
              (if truncated (format "...\" [truncated; %d chars]" (length value)) "\"")))))

(defun codex-emacs-path--reject (argument original reason &optional resolved)
  "Reject ARGUMENT's ORIGINAL value with REASON and optional RESOLVED context."
  ;; `user-error' displays our escaped text without quoting it a second time.
  (user-error "Path policy: %s=%s: %s%s" argument
              (codex-emacs-path--display original) reason
              (if (and resolved (not (equal resolved original)))
                  (concat "; resolved=" (codex-emacs-path--display resolved)) "")))

(defun codex-emacs-path--text (value argument original)
  "Validate VALUE against the fixed filename alphabet, reporting ORIGINAL."
  (unless (and (stringp value) (> (length value) 0))
    (codex-emacs-path--reject argument original "expected a nonempty path string"))
  (when (> (length value) 4096)
    (codex-emacs-path--reject argument original "path exceeds 4096 characters"))
  (let ((body (cond ((string-prefix-p "~/" value) (substring value 2))
                    ((equal value "~") "")
                    (t value))))
    (cl-loop for char across body do
             (unless (or (memq char (string-to-list " /._-+@()[]'\""))
                         (memq (get-char-code-property char 'general-category)
                               '(Lu Ll Lt Lm Lo Mn Mc Me Nd Nl No)))
               (codex-emacs-path--reject
                argument original
                (format "character %s is not allowed; use letters, numbers, spaces, or / . _ - + @ ( ) [ ] ' \"; home paths may start with ~/"
                        (codex-emacs-path--display (char-to-string char)))
                value))))
  value)

(defun codex-emacs-path--resolve (path directory argument original)
  "Resolve local PATH of the requested DIRECTORY kind, without filename handlers."
  (codex-emacs-path--text path argument original)
  ;; Only metadata resolution is literal.  Normal file handlers and user mode
  ;; hooks remain available when an accepted file is subsequently opened.
  (let ((file-name-handler-alist nil) resolved)
    (condition-case nil
        (setq resolved (file-truename (expand-file-name path)))
      (file-error (codex-emacs-path--reject argument original "could not resolve the filesystem path")))
    (codex-emacs-path--text resolved argument original)
    (unless (file-exists-p resolved)
      (codex-emacs-path--reject argument original "path does not exist or cannot be inspected" resolved))
    (unless (if directory (file-directory-p resolved) (file-regular-p resolved))
      (codex-emacs-path--reject argument original
                                (if directory "expected a directory" "expected a regular file") resolved))
    resolved))

(defun codex-emacs-path--directory (root)
  "Validate ROOT as an absolute allowed directory, independently of policy."
  (unless (and (stringp root)
               (or (string-prefix-p "/" root) (string-prefix-p "~/" root)
                   (equal root "~")))
    (codex-emacs-path--reject "codex-emacs-view-allowed-roots" root
                              "expected an absolute directory or ~/ path"))
  (let ((file-name-handler-alist nil))
    (file-name-as-directory
     (codex-emacs-path--resolve root t "codex-emacs-view-allowed-roots" root))))

(defvar codex-emacs-path--request-scope 'global
  "Trusted dynamic scope; a list, including nil, overrides global roots.
Only adapters bind this.  Never derive it from request arguments.")

(defun codex-emacs-path--roots ()
  "Return effective roots, ignoring buffer-local policy overrides."
  (let ((roots (if (eq codex-emacs-path--request-scope 'global)
                   (default-value 'codex-emacs-view-allowed-roots)
                 codex-emacs-path--request-scope)))
    (if (eq roots 'auto)
        (and-let* ((root (or (default-value 'codex-emacs-path--initial-root)
                             (default-value 'codex-emacs-path--pending-root))))
          (list root))
      (unless (proper-list-p roots)
        (codex-emacs-path--reject "codex-emacs-view-allowed-roots" roots
                                  "expected auto or a list of directories; use C-c a p to replace it"))
      roots)))

(defun codex-emacs-path--first-request (data function)
  "Call FUNCTION on DATA, establishing an automatic root only on success."
  (if (or (not (eq (default-value 'codex-emacs-view-allowed-roots) 'auto))
          (codex-emacs-path--roots))
      (funcall function data)
    (let* ((file (alist-get 'file data))
           ;; The launcher preserves the file's directory before resolving
           ;; the file itself, so a symlink cannot choose an outside root.
           (root (let ((file-name-handler-alist nil))
                   (or (alist-get 'initial-root data)
                       (and (stringp file) (file-name-directory file))
                       (alist-get 'root data))))
           (candidate (codex-emacs-path--directory root))
           (result (let ((codex-emacs-path--pending-root candidate))
                     (funcall function data))))
      (when (and (eq (default-value 'codex-emacs-view-allowed-roots) 'auto)
                 (not (default-value 'codex-emacs-path--initial-root)))
        (setq-default codex-emacs-path--initial-root candidate))
      result)))

(defun codex-emacs-path-check (path directory &optional argument original)
  "Validate local PATH and apply the configured directory allowlist.
DIRECTORY selects the required target kind.  ARGUMENT labels diagnostics;
ORIGINAL preserves a launcher's spelling when PATH is already canonical."
  (setq argument (or argument (if directory "directory" "file"))
        original (or original path))
  (let* ((resolved (codex-emacs-path--resolve path directory argument original))
         ;; Buffer-local values cannot relax this Emacs-wide policy.
         (roots (codex-emacs-path--roots))
         (allowed (mapcar #'codex-emacs-path--directory roots))
         (file-name-handler-alist nil))
    (unless (cl-some (lambda (root)
                      (or (equal (directory-file-name resolved) (directory-file-name root))
                          (file-in-directory-p resolved root)))
                    allowed)
      (codex-emacs-path--reject
       argument original
       (cond (allowed "outside codex-emacs-view-allowed-roots; use C-c a p to add or replace a directory")
             ((eq (default-value 'codex-emacs-view-allowed-roots) 'auto)
              "no allowed directory yet; open the first file or use C-c a p to choose a directory")
             (t "no allowed directories; use C-c a p to choose a directory"))
       resolved))
    resolved))

(defun codex-emacs-roots-show ()
  "Show the current allowed directories without changing them."
  (interactive)
  (let ((roots (codex-emacs-path--roots)))
    (message "Allowed roots: %s"
             (cond (roots (mapconcat #'codex-emacs-path--display roots ", "))
                   ((eq (default-value 'codex-emacs-view-allowed-roots) 'auto)
                    "waiting for the first file's directory")
                   (t "none; access is blocked")))))

(defun codex-emacs-roots-add (directory)
  "Allow DIRECTORY in addition to the current roots for this Emacs session."
  (interactive (list (read-directory-name "Add allowed directory: " nil nil t)))
  (let ((root (codex-emacs-path--directory directory))
        (roots (mapcar #'codex-emacs-path--directory (codex-emacs-path--roots))))
    (setq-default codex-emacs-view-allowed-roots (delete-dups (append roots (list root)))))
  (codex-emacs-roots-show))

(defun codex-emacs-roots-replace (directory)
  "Allow only DIRECTORY and its descendants for this Emacs session."
  (interactive (list (read-directory-name "Allow only this directory: " nil nil t)))
  (setq-default codex-emacs-view-allowed-roots (list (codex-emacs-path--directory directory)))
  (codex-emacs-roots-show))

(defun codex-emacs-roots-remove (directory)
  "Remove DIRECTORY from the allowed roots for this Emacs session.
Removing the last entry blocks access.  Existing buffers remain open."
  (interactive
   (list (let ((roots (codex-emacs-path--roots)))
           (unless roots (user-error "No allowed directories to remove"))
           (completing-read "Remove allowed directory: " roots nil t))))
  (let ((roots (codex-emacs-path--roots)))
    (unless (member directory roots)
      (user-error "Directory is not an allowed root: %s" (codex-emacs-path--display directory)))
    ;; No filesystem access: even a deleted root can be removed.
    (setq-default codex-emacs-view-allowed-roots (delete directory (copy-sequence roots))))
  (codex-emacs-roots-show))

(defun codex-emacs-roots-manage ()
  "Show or change allowed directories for the running Emacs session."
  (interactive)
  (pcase (read-char-choice
          "Allowed roots: [s]how [a]dd [r]emove [p]replace [q]uit: " '(?s ?a ?r ?p ?q))
    (?s (codex-emacs-roots-show))
    (?a (call-interactively #'codex-emacs-roots-add))
    (?r (call-interactively #'codex-emacs-roots-remove))
    (?p (call-interactively #'codex-emacs-roots-replace))
    (?q (message "Allowed roots unchanged"))))

(provide 'codex-emacs-path)
;;; codex-emacs-path.el ends here
