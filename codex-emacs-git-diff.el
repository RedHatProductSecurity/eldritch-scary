;;; codex-emacs-git-diff.el --- Read-only Git diff viewer -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Shared by native terminal requests and interactive reviews.  Git reads disk/index contents; source
;; buffers are not saved or reverted.  No staging or commit commands are run.

;;; Code:
(require 'cl-lib)
(require 'codex-emacs-request)
(require 'codex-emacs-panes)
(require 'diff-mode)
(require 'codex-safe-navigation)
(require 'codex-emacs-path)
(require 'subr-x)
(declare-function codex-emacs-view--local-path "codex-emacs-view")
(declare-function codex-emacs-view--frame "codex-emacs-view" (&optional new))
(declare-function codex-emacs-view--existing-frame "codex-emacs-view")
(declare-function codex-emacs-view--layout "codex-emacs-view")
(declare-function codex-emacs-view--display "codex-emacs-view")
(declare-function codex-emacs-review--frame "codex-emacs-review")
(declare-function codex-emacs-review--display "codex-emacs-review")
(declare-function codex-emacs-review--remember "codex-emacs-review")
(declare-function codex-emacs-review--capture "codex-emacs-review")

(defvar-local codex-emacs-git-diff--staged nil)
(defvar-local codex-emacs-git-diff--file nil)
(defconst codex-emacs-git-diff--limit (* 4 1024 1024))

(defun codex-emacs-git-diff--run (root args &optional allow-empty)
  "Read Git output for ARGS at ROOT, limiting time and output size.
ALLOW-EMPTY permits exit status 1 for a config query with no matching keys.
The value `status' returns (EXIT . TEXT) for VC header queries."
  (setq root (file-name-as-directory (codex-emacs-path-check root t "Git directory")))
  (let ((default-directory root)
        (process-environment
         (cl-remove-if (lambda (entry) (string-prefix-p "GIT_" entry)) process-environment)))
    (setenv "GIT_OPTIONAL_LOCKS" "0")
    (setenv "GIT_TERMINAL_PROMPT" "0")
    (setenv "GIT_NO_LAZY_FETCH" "1")
    (setenv "LC_ALL" "C")
    (with-temp-buffer
      (let ((process
             (make-process
              :name "emacs-git-diff" :buffer (current-buffer)
              :command (append (list (or (executable-find "git") (error "Git is not installed"))
                                     "--no-pager" "-c" "core.fsmonitor=false"
                                     "-c" "diff.autoRefreshIndex=false"
                                     "-c" "core.hooksPath=/dev/null"
                                     "-c" "log.showSignature=false") args)
              :connection-type 'pipe :coding 'utf-8-unix :noquery t
              :sentinel #'ignore
              :filter (lambda (proc output)
                        (with-current-buffer (process-buffer proc)
                          (if (> (+ (1- (position-bytes (point-max))) (string-bytes output))
                                 codex-emacs-git-diff--limit)
                              (progn (process-put proc 'too-large t) (delete-process proc))
                            (goto-char (point-max)) (insert output))))))
            (deadline (+ (float-time) 15)))
        (unwind-protect
            (progn
              (while (and (process-live-p process) (< (float-time) deadline))
                (accept-process-output process 0.05))
              ;; An exited child may still have unread pipe output.  Drain it
              ;; before inspecting the text or destroying this temporary buffer.
              (unless (process-live-p process)
                (while (accept-process-output process 0.01)))
              (when (process-get process 'too-large) (error "Git diff exceeds the 4 MiB preview limit"))
              (when (process-live-p process) (error "Git diff timed out after 15 seconds"))
              (unless (or (eq allow-empty 'status) (= (process-exit-status process) 0)
                          (and allow-empty (= (process-exit-status process) 1)
                               (= (buffer-size) 0)))
                (error "Git: %s" (string-trim (buffer-string))))
              (if (eq allow-empty 'status)
                  (cons (process-exit-status process) (buffer-string))
                (buffer-string)))
          (when (process-live-p process) (delete-process process)))))))

(defun codex-emacs-git-diff--filter-options (root)
  "Disable configured content filters for read-only Git operations in ROOT."
  (let* ((keys (split-string
                (codex-emacs-git-diff--run
                 root '("config" "--null" "--name-only" "--get-regexp"
                        "^filter\\..*\\.(clean|smudge|process|required)$") t) "\0" t))
         (filters (delete-dups
                   (mapcar (lambda (key) (replace-regexp-in-string "\\.[^.]+\\'" "" key)) keys)))
         (options (cl-mapcan
                   (lambda (filter)
                     (cl-mapcan (lambda (suffix) (list "-c" (concat filter suffix)))
                                '(".clean=" ".smudge=" ".process=" ".required=false"))) filters)))
    options))

(defun codex-emacs-git-diff--contents (root staged &optional file)
  "Get ROOT's diff, optionally limited to FILE, using HEAD when STAGED."
  (codex-emacs-git-diff--run
     root (append (codex-emacs-git-diff--filter-options root) '("--literal-pathspecs" "diff" "--no-ext-diff" "--no-textconv" "--no-color"
                            "--no-exit-code" "--src-prefix=a/" "--dst-prefix=b/"
                            "--submodule=short")
                  (when staged '("--cached")) '("--") (when file (list file)))))

(defalias 'codex-emacs-git-diff-visit-source #'codex-safe-diff-goto-source)

(defun codex-emacs-git-diff-toggle ()
  "Toggle this pane between staged and unstaged diffs, keeping its file scope.
Only the view changes.  Do not save source buffers or stage/unstage files."
  (interactive)
  (unless (derived-mode-p 'codex-emacs-git-diff-mode)
    (user-error "Use this command in a Git diff pane"))
  (let* ((staged (not codex-emacs-git-diff--staged))
         (buffer (codex-emacs-git-diff--buffer
                  default-directory staged
                  (and codex-emacs-git-diff--file
                       (expand-file-name codex-emacs-git-diff--file default-directory)))))
    ;; Prepare the other scope first; a Git error leaves the old view intact.
    ;; Separate buffers also preserve another frame's view of the old scope.
    (display-buffer-record-window 'reuse (selected-window) buffer)
    (set-window-buffer (selected-window) buffer)
    (when (fboundp 'codex-emacs-review--capture)
      (codex-emacs-review--capture (selected-frame)))
    (message "Showing %s changes" (if staged "staged" "unstaged"))))

(defun codex-emacs-git-diff-quit ()
  "Close a launcher-created diff pane, or quit a reused pane normally."
  (interactive)
  (let ((origin (window-parameter nil 'codex-emacs-view-origin))
        (buffer (current-buffer)))
    (if (and (window-live-p origin) (not (one-window-p t)))
        (progn (delete-window) (select-window origin) (bury-buffer buffer))
      (quit-window))))

(defvar codex-emacs-git-diff-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map diff-mode-map)
    (define-key map (kbd "g") #'codex-emacs-git-diff-refresh)
    (define-key map (kbd "t") #'codex-emacs-git-diff-toggle)
    (define-key map (kbd "n") #'diff-hunk-next)
    (define-key map (kbd "p") #'diff-hunk-prev)
    (define-key map (kbd "RET") #'codex-emacs-git-diff-visit-source)
    (define-key map (kbd "q") #'codex-emacs-git-diff-quit)
    map))

(define-key codex-emacs-git-diff-mode-map (kbd "q") #'codex-emacs-git-diff-quit)
(define-key codex-emacs-git-diff-mode-map (kbd "t") #'codex-emacs-git-diff-toggle)

(define-derived-mode codex-emacs-git-diff-mode diff-mode "Git diff"
  "Review a Git diff.
Use t to toggle scope, g to refresh, RET to visit, and q to close."
  (setq buffer-read-only t)
  (setq-local revert-buffer-function (lambda (&rest _) (codex-emacs-git-diff-refresh))))

(defun codex-emacs-git-diff-refresh ()
  "Refresh this Git diff without saving source buffers or changing the index."
  (interactive)
  (let ((contents (codex-emacs-git-diff--contents
                   default-directory codex-emacs-git-diff--staged codex-emacs-git-diff--file))
        (position (point))
        (inhibit-read-only t))
    (erase-buffer)
    (insert (if (string-empty-p contents) "No changes in this Git diff.\n" contents))
    (goto-char (min position (point-max)))
    (set-buffer-modified-p nil)))

(defun codex-emacs-git-diff--root (directory)
  "Return the canonical local Git worktree root containing DIRECTORY."
  (file-name-as-directory
   (codex-emacs-view--local-path
    (string-remove-suffix "\n" (codex-emacs-git-diff--run directory '("rev-parse" "--show-toplevel"))) t)))

(defun codex-emacs-git-diff--buffer (directory staged &optional file preserve-buffer)
  "Prepare DIRECTORY's Git diff buffer, optionally limited to local FILE.
Use a separate preview if refreshing would overwrite PRESERVE-BUFFER."
  (let* ((root (codex-emacs-git-diff--root directory))
         (relative (when file
                     (unless (file-in-directory-p file root)
                       (error "File must be inside the Git worktree"))
                     (file-relative-name file root)))
         (label (if staged "staged" "unstaged"))
         (name (format "*Git diff: %s%s [%s]*" root
                       (if relative (concat " :: " relative) "") label))
         (buffer (get-buffer-create
                  (if (and preserve-buffer (eq (get-buffer name) preserve-buffer))
                      (concat name " <review preview>")
                    name))))
    (with-current-buffer buffer
      (unless (derived-mode-p 'codex-emacs-git-diff-mode)
        (codex-safe-call #'codex-emacs-git-diff-mode))
      (setq default-directory root
            codex-emacs-git-diff--staged staged
            codex-emacs-git-diff--file relative)
      (setq-local header-line-format
                  (concat " Git diff (" label
                          (if relative (concat "; " relative) "; whole repository")
                          "; saved tracked changes) | t: staged/unstaged | g: refresh | n/p: hunks | RET: source | q: close"))
      (codex-emacs-git-diff-refresh))
    buffer))

(defun codex-emacs-git-diff-show (encoded)
  "Display the Git diff requested by base64 JSON ENCODED."
  (codex-emacs-panes-call
   (codex-emacs-request-decode encoded)
   (lambda (data) (codex-emacs-path--first-request data #'codex-emacs-git-diff--show))))

(defun codex-emacs-git-diff--show (data)
  "Display decoded Git diff DATA under the current allowed roots."
  (let* ((directory (file-name-as-directory
                     (codex-emacs-view--local-path
                      (alist-get 'root data) t "--git-diff" (alist-get 'root-input data))))
         (staged (codex-emacs-request-boolean data 'staged t))
         (display (codex-emacs-view--layout (alist-get 'display data) "right"))
         (focus (codex-emacs-request-boolean data 'focus))
         (new-pane (codex-emacs-request-boolean data 'new-pane))
         (json-result (codex-emacs-request-boolean data 'json)))
    (when (and new-pane (not (member display '("right" "below"))))
      (error "New pane requires display right or below"))
    (let* ((buffer (codex-emacs-git-diff--buffer directory staged))
           (review-root (and (equal display "review") (buffer-local-value 'default-directory buffer)))
           (existing (codex-emacs-view--existing-frame))
           (frame (if review-root (codex-emacs-review--frame review-root)
                    (codex-emacs-view--frame (equal display "frame"))))
           window actual-display)
      (with-selected-frame frame
        (setq actual-display (if review-root "review"
                              (if (and (not existing) new-pane) display
                                (if (or (not existing) (equal display "frame")) "buffer" display)))
              window (if review-root (codex-emacs-review--display buffer)
                       (codex-emacs-view--display buffer actual-display nil nil new-pane))))
      (when focus (codex-emacs-panes-focus window))
      (when review-root
        (codex-emacs-review--remember
         review-root frame `((action . "git-diff") (root . ,review-root) (display . "review")
                             (staged . ,(if staged t :false)))))
      (if json-result
          (codex-emacs-panes-result
           "git-diff" window
           `((root . ,directory) (display . ,actual-display)
             (focus-requested . ,(if focus t :false))
             (new-pane-requested . ,(if new-pane t :false))
             (staged . ,(if staged t :false))))
        (format "Showing %s Git diff for %s" (if staged "staged" "unstaged") directory)))))

(provide 'codex-emacs-git-diff)
;;; codex-emacs-git-diff.el ends here
