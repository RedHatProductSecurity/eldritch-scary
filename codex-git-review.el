;;; codex-git-review.el --- VC Directory and Git review panes -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; C-c a d opens an explicit, reusable review frame.  VC Directory owns the
;; file list, fed by the shared bounded Git reader; Ediff compares
;; disposable snapshots of the same saved versions.  No watcher is started.
;;
;; State lives on the VC Directory buffer, keyed by canonical repository root.
;; Preview buffers point back to that owner and do not reuse standalone Git
;; diff buffers.  The list includes both scopes and untracked files; only the
;; preview changes scope.  Its header shows scope, its bottom mode line help.
;;
;; Ediff uses HEAD/index/disk snapshots, never unsaved source buffers.  Its
;; quit hook restores the review layout, reacquires recreated windows and
;; discards only unmodified snapshots.  The region-picker cancellation fix is
;; local to each review control panel, not global advice on Ediff.
;; See README.md for keys and limitations;
;; test/codex-git-review-test.el exercises the Git and Ediff lifecycle.

;;; Code:
(require 'cl-lib)
(require 'vc-dir)
(require 'vc-git)
(require 'ediff)
(require 'codex-emacs-view)

(defvar use-vc-backend) ; Dynamically passed to vc-dir-mode by Emacs itself.
(defvar codex-git-review--sessions (make-hash-table :test #'equal)
  "Map canonical Git roots to review VC Directory buffers, for this Emacs process.")
(defvar-local codex-git-review--root nil
  "Canonical Git worktree root owned by this review file-list buffer.")
(defvar-local codex-git-review--staged nil
  "Non-nil compares HEAD to the index; nil compares the index to saved disk.")
(defvar-local codex-git-review--frame nil
  "Dedicated graphical review frame; may become stale after manual closure.")
(defvar-local codex-git-review--list-window nil
  "File-list window, reacquired after Ediff restores the layout.")
(defvar-local codex-git-review--diff-window nil
  "Reusable preview window, which can also display a source buffer.")
(defvar-local codex-git-review--selected-file nil
  "Repository-relative file most recently previewed successfully.")
(defvar-local codex-git-review--owner nil
  "In a preview buffer, the VC Directory buffer owning its review state.")

(defun codex-git-review--owner ()
  "Return the live VC Directory buffer for this review."
  (let ((owner (or codex-git-review--owner
                   (and codex-git-review--root (current-buffer)))))
    (unless (buffer-live-p owner) (user-error "Open a review with C-c a d first"))
    owner))

(defun codex-git-review--file ()
  "Return the current VC file, or the preview's selected file."
  (if codex-git-review--owner
      (buffer-local-value 'codex-git-review--selected-file (codex-git-review--owner))
    (let ((node (ewoc-locate vc-ewoc)))
      (unless (and node (not (vc-dir-fileinfo->directory (ewoc-data node))))
        (user-error "Select a file entry first"))
      (vc-dir-fileinfo->name (ewoc-data node)))))

(defun codex-git-review--path (root file)
  "Validate FILE relative to ROOT, allowing a deleted file."
  (codex-emacs-path-check root t "review repository")
  (unless (and (stringp file) (not (file-name-absolute-p file))
               (not (member ".." (split-string file "/"))))
    (user-error "Expected a repository-relative file"))
  (let* ((path (expand-file-name file root))
         (file-name-handler-alist nil))
    (codex-emacs-path--text path "review file" file)
    (unless (file-in-directory-p (file-truename path) root)
      (user-error "Review file resolves outside the repository"))
    path))

(defun codex-git-review--goto-file (file)
  "Select FILE in the current VC list; otherwise select its first file."
  (let ((node (ewoc-nth vc-ewoc 0)) first found)
    (while node
      (let ((info (ewoc-data node)))
        (unless (vc-dir-fileinfo->directory info)
          (unless first (setq first node))
          (when (equal file (vc-dir-fileinfo->name info)) (setq found node))))
      (setq node (ewoc-next vc-ewoc node)))
    (when (or found first)
      (ewoc-goto-node vc-ewoc (or found first))
      (vc-dir-move-to-goal-column)
      t)))

(defvar codex-git-review--initializing nil)

(defun codex-git-review--status (root files update)
  "Supply VC entries from bounded, non-writing porcelain status at ROOT.
Show submodule commit changes; inspect dirty contents by reviewing the submodule
itself, so this command never runs Git helpers in nested repositories."
  (let ((records (split-string
                  (codex-emacs-git-diff--run
                   root (append (codex-emacs-git-diff--filter-options root)
                                '("--literal-pathspecs" "status" "--porcelain=v2" "-z"
                                  "--untracked-files=all" "--ignore-submodules=dirty")
                                (when files (append '("--ignored" "--") files)))) "\0" t))
        entries)
    (while records
      (let* ((record (pop records)) (fields (split-string record " "))
             (kind (car fields)) (xy (nth 1 fields))
             (offset (pcase kind ("1" 8) ("2" 9) ("u" 10) (_ 1)))
             (name (mapconcat #'identity (nthcdr offset fields) " "))
             (state (cond ((equal kind "?") 'unregistered)
                          ((equal kind "!") 'ignored)
                          ((equal kind "u") 'conflict)
                          ((equal kind "2") (if (string-suffix-p "D" xy) 'removed 'added))
                          (t (vc-git--git-status-to-vc-state
                              (list (subst-char-in-string ?. ?\s xy))))))
             (extra (when (member kind '("1" "2" "u"))
                      (vc-git-create-extra-fileinfo
                       (string-to-number (nth 3 fields) 8)
                       (string-to-number (nth (if (equal kind "u") 6 5) fields) 8)))))
        (when (equal kind "2")
          (let ((old (pop records)))
            (setq extra (vc-git-create-extra-fileinfo
                         (string-to-number (nth 3 fields) 8)
                         (string-to-number (nth 5 fields) 8)
                         (if (string-prefix-p "R" (nth 8 fields)) 'rename 'copy) old))
            (when (string-prefix-p "R" (nth 8 fields))
              (push (list old 'removed (vc-git-create-extra-fileinfo 0 0 'rename name)) entries))))
        (push (list name state extra) entries)))
    ;; A staged deletion followed by an untracked recreation has two records.
    ;; Keep the later working-tree state, as VC's Git backend does.
    (setq entries (cl-delete-duplicates entries :key #'car :test #'equal :from-end t))
    ;; VC asks about previously listed files again to retire stale entries.
    (dolist (file files)
      (unless (assoc file entries)
        (push (list file (when (file-exists-p (expand-file-name file root)) 'up-to-date) nil) entries)))
    (funcall update entries)))

(defun codex-git-review--safe-refresh (original &rest args)
  "Use the shared Git reader only for review-panel VC refreshes.
Ordinary VC buffers and explicitly invoked VC editing commands retain their
normal behavior.  Status and header reads complete within the reader's bounds;
there is no asynchronous callback left running outside this scope."
  (if (not (or codex-git-review--initializing
               (bound-and-true-p codex-git-review-mode)))
      (apply original args)
    (let ((root default-directory)
          (call (symbol-function 'vc-git--call))
          ;; Newer Emacs adds an INFILE argument before BUFFER.
          (input-file-argument (= (car (func-arity #'vc-git--call)) 3))
          (status (symbol-function 'vc-git-dir-status-files)))
      (cl-letf (((symbol-function 'vc-git-dir-status-files)
                 (lambda (directory files update)
                   (funcall (if (equal directory root) #'codex-git-review--status status)
                            directory files update)))
                ((symbol-function 'vc-git--call)
                 (lambda (&rest arguments)
                   (if (not (equal default-directory root))
                       (apply call arguments)
                     (when input-file-argument
                       (when (pop arguments)
                         (error "Git review header reads cannot use input files")))
                     (let* ((buffer (pop arguments))
                            (result (codex-emacs-git-diff--run
                                     root arguments 'status)))
                       (when (and (zerop (car result)) buffer)
                         (with-current-buffer (if (eq buffer t) (current-buffer)
                                                (if (listp buffer) (current-buffer) buffer))
                           (insert (cdr result))))
                       (car result))))))
        (apply original args)))))

(advice-add 'vc-dir-refresh :around #'codex-git-review--safe-refresh)
(advice-add 'vc-dir-refresh-files :around #'codex-git-review--safe-refresh)

(defun codex-git-review--header ()
  "Show scope above the file list and shortcuts in its bottom mode line."
  (setq-local header-line-format
              (concat " " (if codex-git-review--staged
                               "STAGED: HEAD → index" "UNSTAGED: index → disk")))
  (setq-local mode-line-format
              '(" = preview  N/P files  t scope  E Ediff  g refresh  q close")))

(defun codex-git-review--display (buffer)
  "Display BUFFER only in this review's existing preview pane."
  (unless (and (window-live-p codex-git-review--diff-window)
               (eq (window-parameter codex-git-review--diff-window 'codex-git-review-owner)
                   (current-buffer)))
    (user-error "Review pane was closed; reopen with C-c a d"))
  (set-window-buffer codex-git-review--diff-window buffer))

(defun codex-git-review--notice (text)
  "Show an explanatory TEXT instead of an empty or stale patch."
  (let ((owner (current-buffer))
        (buffer (get-buffer-create (format "*Git review: %s*" codex-git-review--root))))
    (with-current-buffer buffer
      (special-mode)
      (let ((inhibit-read-only t)) (erase-buffer) (insert text))
      (setq-local codex-git-review--owner owner)
      (codex-git-review-preview-mode 1))
    (codex-git-review--display buffer)))

(defun codex-git-review-preview ()
  "Preview the selected file, retaining focus and ignoring VC marks.
C-x v = remains the built-in VC diff command for marked files."
  (interactive)
  (let ((file (codex-git-review--file)))
    (with-current-buffer (codex-git-review--owner)
      (let* ((owner (current-buffer))
             (path (codex-git-review--path codex-git-review--root file))
             (root codex-git-review--root)
             (staged codex-git-review--staged)
             (contents (codex-emacs-git-diff--contents root staged file))
             (buffer (get-buffer-create (format "*Git review diff: %s*" root))))
        (with-current-buffer buffer
          (unless (derived-mode-p 'codex-emacs-git-diff-mode)
            (codex-safe-call #'codex-emacs-git-diff-mode))
          (let ((position (if (equal file codex-emacs-git-diff--file) (point) 1))
                (inhibit-read-only t))
            (erase-buffer)
            (insert (if (string-empty-p contents) "No changes in this Git diff.\n" contents))
            (goto-char (min position (point-max)))
            (set-buffer-modified-p nil))
          (setq default-directory root
                codex-emacs-git-diff--file (file-relative-name path root)
                codex-emacs-git-diff--staged staged)
          (setq-local header-line-format
                      (format " %s | %s | saved text | n/p hunks | N/P files | t scope | E Ediff"
                              file (if staged "HEAD → index" "index → disk")))
          (setq-local codex-git-review--owner owner)
          (codex-git-review-preview-mode 1)
          (when (equal (buffer-string) "No changes in this Git diff.\n")
            (let ((inhibit-read-only t))
              (erase-buffer)
              (insert "No tracked changes for this file in the selected scope.\n"
                      "The file list includes both scopes and untracked files.\n"
                      "Press t to switch staged/unstaged; untracked files have no Git diff.\n"))))
        (codex-git-review--display buffer)
        (setq codex-git-review--selected-file file)
        (codex-git-review--header)))))

(defun codex-git-review-next (&optional previous)
  "Move to the next file and preview it; PREVIOUS reverses direction."
  (interactive)
  (let ((owner (codex-git-review--owner)))
    (with-current-buffer owner
      (let ((node (ewoc-locate vc-ewoc)) target)
        (while (and node (not target))
          (setq node (if previous (ewoc-prev vc-ewoc node) (ewoc-next vc-ewoc node)))
          (when (and node (not (vc-dir-fileinfo->directory (ewoc-data node))))
            (setq target node)))
        (unless target (user-error "No %s file" (if previous "previous" "next")))
        (ewoc-goto-node vc-ewoc target)
        (vc-dir-move-to-goal-column)
        (when (window-live-p codex-git-review--list-window)
          (set-window-point codex-git-review--list-window (point)))
        (codex-git-review-preview)))))

(defun codex-git-review-previous ()
  "Move to the previous file and preview it."
  (interactive) (codex-git-review-next t))

(defun codex-git-review-toggle ()
  "Switch the review between staged and unstaged saved changes."
  (interactive)
  (with-current-buffer (codex-git-review--owner)
    (setq codex-git-review--staged (not codex-git-review--staged))
    (condition-case err
        (codex-git-review-preview)
      (error (setq codex-git-review--staged (not codex-git-review--staged))
             (signal (car err) (cdr err))))))

(defun codex-git-review-refresh ()
  "Refresh status and preview, retaining the selected file if available."
  (interactive)
  (with-current-buffer (codex-git-review--owner)
    (let ((file (or (ignore-errors (codex-git-review--file))
                    codex-git-review--selected-file)))
      (vc-dir-refresh)
      (if (codex-git-review--goto-file file)
          (codex-git-review-preview)
        (setq codex-git-review--selected-file nil)
        (codex-git-review--notice "No changed files reported by VC Directory.\n")))))

(defun codex-git-review-visit ()
  "Open the selected working file without saving or reverting buffers."
  (interactive)
  (let ((file (codex-git-review--file)))
    (with-current-buffer (codex-git-review--owner)
      (let* ((path (codex-git-review--path codex-git-review--root file))
             (safe (codex-emacs-path-check path nil "review source")))
        (codex-git-review--display (codex-safe-call #'find-file-noselect safe))))))

(defun codex-git-review--blob (root file revision)
  "Read FILE from REVISION (index or HEAD); absent entries are empty.
Reject unmerged entries, symlinks and submodules.
Binary text is checked by `codex-git-review--versions' after reading both sides."
  (codex-git-review--path root file)
  (let* ((entries
          (split-string
           (if (eq revision 'index)
               (codex-emacs-git-diff--run root (list "--literal-pathspecs" "ls-files" "--stage" "-z" "--" file))
             (if (string-empty-p (codex-emacs-git-diff--run root '("rev-parse" "--verify" "--quiet" "HEAD") t))
                 ""
               (codex-emacs-git-diff--run root (list "--literal-pathspecs" "ls-tree" "-z" "HEAD" "--" file))))
           "\0" t))
         (entry (car entries)))
    (if (not entry) ""
      (let* ((fields (split-string (car (split-string entry "\t")) " "))
             (mode (nth 0 fields))
             (oid (nth (if (eq revision 'index) 1 2) fields)))
        (unless (and (= (length entries) 1)
                     (or (not (eq revision 'index)) (equal (nth 2 fields) "0")))
          (user-error "Resolve the unmerged index before a two-way review"))
        (unless (member mode '("100644" "100755"))
          (user-error "Ediff snapshots support regular files, not symlinks or submodules"))
        (codex-emacs-git-diff--run root (list "cat-file" "blob" oid))))))

(defun codex-git-review--versions (root file staged)
  "Return saved old/new text for FILE in STAGED or unstaged scope."
  (when (and (not staged)
             (string-empty-p
              (codex-emacs-git-diff--run
               root (list "--literal-pathspecs" "ls-files" "--cached" "-z" "--" file))))
    (user-error "This file is untracked; there is no unstaged Git comparison"))
  (let* ((path (codex-git-review--path root file))
         (index (codex-git-review--blob root file 'index))
         (old (if staged (codex-git-review--blob root file 'HEAD) index))
         (new (if staged index
                (cond ((file-symlink-p path) (user-error "Ediff of symlinks is unsupported"))
                      ((not (file-exists-p path)) "")
                      (t
                       (codex-emacs-path-check path nil "Ediff working file")
                       (when (> (file-attribute-size (file-attributes path)) codex-emacs-git-diff--limit)
                         (user-error "Working file exceeds the 4 MiB preview limit"))
                       (with-temp-buffer
                         (let ((coding-system-for-read 'utf-8-unix))
                           (insert-file-contents-literally path))
                         (decode-coding-string (buffer-string) 'utf-8-unix)))))))
    (when (or (string-match-p "\0" old) (string-match-p "\0" new))
      (user-error "Binary files are shown as summaries in the unified diff"))
    (cons old new)))

(defun codex-git-review-ediff-regions ()
  "Compare regions, returning safely to the parent Ediff on cancellation.
Emacs 30's region picker deletes its indirect buffer on C-g, then returns
that dead buffer to its caller.  Treat that return as cancellation instead."
  (interactive)
  (ediff-barf-if-not-control-buffer)
  (let ((control (current-buffer))
        (configuration (current-window-configuration))
        (clone-region (symbol-function 'ediff-clone-buffer-for-region-comparison))
        clones)
    (condition-case nil
        (cl-letf (((symbol-function 'ediff-clone-buffer-for-region-comparison)
                   (lambda (&rest args)
                     (let ((buffer (apply clone-region args)))
                       (unless (buffer-live-p buffer) (signal 'quit nil))
                       (push buffer clones)
                       buffer))))
          (ediff-inferior-compare-regions))
      (quit
       (dolist (buffer clones)
         (when (buffer-live-p buffer) (kill-buffer buffer)))
       (set-window-configuration configuration)
       (when (buffer-live-p control)
         (with-current-buffer control (ediff-recenter)))
       (message "Region comparison cancelled; the main Ediff comparison is intact")))))

(defun codex-git-review-ediff ()
  "Compare snapshots matching the current scope in side-by-side Ediff."
  (interactive)
  (let ((file (codex-git-review--file)))
    (with-current-buffer (codex-git-review--owner)
      (let* ((texts (codex-git-review--versions codex-git-review--root file codex-git-review--staged))
             (owner (current-buffer))
             (configuration (current-window-configuration))
             (preview (and (window-live-p codex-git-review--diff-window)
                           (window-buffer codex-git-review--diff-window)))
             (a (generate-new-buffer (format "*Review %s: %s*" (if codex-git-review--staged "HEAD" "index") file)))
             (b (generate-new-buffer (format "*Review %s: %s*" (if codex-git-review--staged "index" "disk") file)))
             (ediff-window-setup-function #'ediff-setup-windows-plain)
             (ediff-split-window-function #'split-window-horizontally)
             (ediff-keep-variants t)
             (ediff-grab-mouse nil)
             started)
        (unwind-protect
            (progn
              (cl-mapc (lambda (buffer text)
                         (with-current-buffer buffer
                           (insert text) (set-buffer-modified-p nil)
                           (setq buffer-read-only t)
                           (setq-local header-line-format
                                       " Read-only snapshot | use n/p and q in the Ediff control panel (C-x o to switch panes)")))
                       (list a b) (list (car texts) (cdr texts)))
              (ediff-buffers
               a b
               (list (lambda ()
                       (setq-local ediff-keep-variants t)
                       ;; Limit the workaround to this review's control panel.
                       (use-local-map (copy-keymap (current-local-map)))
                       (local-set-key [remap ediff-inferior-compare-regions]
                                      #'codex-git-review-ediff-regions)
                       (setq-local header-line-format
                                   " Ediff: n/p differences | q return to review | ? help (commands act in this control panel)")
                       (add-hook
                        'ediff-after-quit-hook-internal
                        (lambda ()
                          (when (frame-live-p (window-configuration-frame configuration))
                            (set-window-configuration configuration)
                            ;; Ediff can delete/recreate windows; don't retain
                            ;; dead window objects after restoring the layout.
                            (when (buffer-live-p owner)
                              (with-current-buffer owner
                                (let ((frame (window-configuration-frame configuration)))
                                  (setq codex-git-review--list-window (get-buffer-window owner frame)
                                        codex-git-review--diff-window
                                        (and preview (get-buffer-window preview frame)))
                                  (dolist (window (list codex-git-review--list-window
                                                        codex-git-review--diff-window))
                                    (when (window-live-p window)
                                      (set-window-parameter window 'codex-git-review-owner owner)))))))
                          (dolist (buffer (list a b))
                            (when (and (buffer-live-p buffer)
                                       (not (buffer-modified-p buffer)))
                              (kill-buffer buffer))))
                        t t))))
              (setq started t))
          (unless started
            (set-window-configuration configuration)
            (mapc #'kill-buffer (list a b))))))))

(defun codex-git-review-quit ()
  "Close the dedicated review frame; preserve other frames and buffers."
  (interactive)
  (with-current-buffer (codex-git-review--owner)
    (let ((frame codex-git-review--frame))
      (when (frame-live-p frame)
        (if (cl-every (lambda (window)
                        (eq (window-parameter window 'codex-git-review-owner) (current-buffer)))
                      (window-list frame 'no-minibuffer))
            (delete-frame frame)
          (user-error "Review layout has extra panes; close its frame normally"))))))

(defvar codex-git-review-mode-map
  (let ((map (make-sparse-keymap)))
    (dolist (pair '(("=" . codex-git-review-preview) ("N" . codex-git-review-next)
                    ("P" . codex-git-review-previous) ("t" . codex-git-review-toggle)
                    ("g" . codex-git-review-refresh) ("E" . codex-git-review-ediff)
                    ("RET" . codex-git-review-visit) ("q" . codex-git-review-quit)))
      (define-key map (kbd (car pair)) (cdr pair)))
    map))
(define-minor-mode codex-git-review-mode
  "Coordinate a VC Directory file list with a saved Git diff preview."
  :lighter " Review" :keymap codex-git-review-mode-map)

(defvar codex-git-review-preview-mode-map
  (let ((map (copy-keymap codex-git-review-mode-map)))
    (define-key map (kbd "RET") nil)
    map))
(define-minor-mode codex-git-review-preview-mode
  "Keep scope, refresh and Ediff commands coordinated with the file list."
  :lighter " Review" :keymap codex-git-review-preview-mode-map)

(defun codex-git-review--open (data)
  "Open a review for validated request DATA."
  (let* ((root (codex-emacs-git-diff--root (alist-get 'root data)))
         (owner (gethash root codex-git-review--sessions)))
    (unless (buffer-live-p owner)
      (setq owner (vc-dir-prepare-status-buffer "*Git review files*" root 'Git t))
      (with-current-buffer owner
        (let ((codex-git-review--initializing t))
          (cl-progv '(use-vc-backend) '(Git) (codex-safe-call #'vc-dir-mode)))
        (when (fboundp 'vc-dir-git-mode) (vc-dir-git-mode 1))
        (setq-local codex-git-review--root root)
        (codex-git-review-mode 1))
      (puthash root owner codex-git-review--sessions))
    (with-current-buffer owner
      (unless (and (frame-live-p codex-git-review--frame)
                   (window-live-p codex-git-review--list-window)
                   (window-live-p codex-git-review--diff-window))
        (let ((frame (make-frame `((name . "Git review") (width . 150) (height . 45)
                                  (font . ,(frame-parameter nil 'font))
                                  (no-focus-on-map . t)))))
          (condition-case err
              (with-selected-frame frame
                (setq codex-git-review--list-window (selected-window)
                      codex-git-review--diff-window (split-window (selected-window) 48 'right)
                      codex-git-review--frame frame)
                (set-window-buffer codex-git-review--list-window owner)
                (dolist (window (list codex-git-review--list-window codex-git-review--diff-window))
                  (set-window-parameter window 'codex-git-review-owner owner)))
            (error (delete-frame frame) (signal (car err) (cdr err))))))
      (codex-git-review--header)
      (with-selected-frame codex-git-review--frame
        (select-window codex-git-review--list-window)
        (codex-git-review-refresh)))
    owner))

;;;###autoload
(defun codex-git-review (directory)
  "Open DIRECTORY's Git review frame without taking keyboard focus.
Use C-c a d again to reuse it.  No file watcher is started."
  (interactive (list (read-directory-name "Git review repository: "
                                         (or (vc-root-dir) default-directory) nil t)))
  (codex-emacs-path--first-request `((root . ,directory)) #'codex-git-review--open))

(provide 'codex-git-review)
;;; codex-git-review.el ends here
