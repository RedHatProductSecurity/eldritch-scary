;;; codex-emacs-review.el --- Remember project review frames -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Session memory only: no files are written and no buffers are saved/reverted.

;;; Code:
(require 'cl-lib)
(require 'json)
(require 'codex-emacs-request)
(require 'codex-emacs-highlight)
(declare-function codex-emacs-view--local-path "codex-emacs-view")
(declare-function codex-emacs-view--frame "codex-emacs-view")
(declare-function codex-emacs-view--main-window "codex-emacs-view")
(declare-function codex-emacs-view--display "codex-emacs-view")
(declare-function codex-emacs-view-open "codex-emacs-view")
(declare-function codex-emacs-git-diff--root "codex-emacs-git-diff")
(declare-function codex-emacs-git-diff-show "codex-emacs-git-diff")
(defvar codex-emacs-git-diff--file)
(defvar codex-emacs-git-diff--staged)

(defvar codex-emacs-review--projects (make-hash-table :test #'equal)
  "Canonical project roots mapped to frames and last successful requests.
Retained when a frame closes, cleared when this Emacs process exits.")

(defun codex-emacs-review--root (directory)
  "Find DIRECTORY's Git worktree root, or use the local directory itself."
  (setq directory (file-name-as-directory (codex-emacs-view--local-path directory t)))
  (condition-case err
      (codex-emacs-git-diff--root directory)
    (error
     ;; Let Git resolve worktrees and filesystem boundaries itself.  Only its
     ;; explicit "not a repository" result means this is an ordinary folder.
     (if (string-match-p "\\`Git: fatal: not a git repository\\b" (error-message-string err))
         directory
       (signal (car err) (cdr err))))))

(defun codex-emacs-review--frame (root)
  "Reuse ROOT's review frame, or create it without discarding its memory."
  (let* ((entry (gethash root codex-emacs-review--projects))
         (frame (plist-get entry :frame)))
    (unless (and frame (frame-live-p frame)
                 (equal (frame-parameter frame 'codex-emacs-review-root) root))
      (setq frame (codex-emacs-view--frame t))
      (modify-frame-parameters frame `((name . ,(concat "Review: " (directory-file-name root)))
                                       (codex-emacs-review-root . ,root)))
      (puthash root (plist-put entry :frame frame) codex-emacs-review--projects))
    (make-frame-visible frame)
    frame))

(defun codex-emacs-review--display (buffer &optional diff protected-window)
  "Show BUFFER and optional DIFF in this review frame's stable source pane."
  (let ((source (frame-parameter nil 'codex-emacs-review-source-window)))
    (unless (and (window-live-p source) (eq (window-frame source) (selected-frame))
                 (not (window-dedicated-p source))
                 (not (window-parameter source 'window-side)))
      (setq source (codex-emacs-view--main-window)))
    (with-selected-window source
      (setq source (codex-emacs-view--display buffer "buffer" diff protected-window))
      ;; A file-only or whole-repository view must not retain another file's diff.
      ;; Only remove the adjacent diff pane made by this launcher.
      (unless diff
        (when-let* ((right (window-in-direction 'right source))
                    (_ (not (eq right protected-window)))
                    (_ (eq (window-parameter right 'codex-emacs-view-origin) source))
                    (_ (eq (window-parameter right 'codex-emacs-view-role) 'git-diff))
                    (_ (with-current-buffer (window-buffer right)
                         (derived-mode-p 'codex-emacs-git-diff-mode))))
          (delete-window right))))
    (set-frame-parameter nil 'codex-emacs-review-source-window source)
    source))

(defun codex-emacs-review--remember (root frame request)
  "Remember successful REQUEST in FRAME for ROOT."
  (puthash root (list :frame frame :request (copy-tree request)) codex-emacs-review--projects))

(defun codex-emacs-review--capture (frame)
  "Keep the current source line and diff choice before FRAME closes or resumes."
  (let* ((root (frame-parameter frame 'codex-emacs-review-root))
         (entry (and root (gethash root codex-emacs-review--projects)))
         (request (plist-get entry :request))
         (source (frame-parameter frame 'codex-emacs-review-source-window))
         (file (alist-get 'file request)))
    (when (and request (eq frame (plist-get entry :frame)) (window-live-p source))
      (when (and file (equal (buffer-local-value 'buffer-file-name (window-buffer source)) file))
        (setf (alist-get 'line request)
              (with-current-buffer (window-buffer source)
                (line-number-at-pos (window-point source) t)))
        (setf (alist-get 'lines request nil t) (codex-emacs-highlight--lines source))
        (setf (alist-get 'center request nil t)
              (and-let* ((overlay (codex-emacs-highlight--get (window-buffer source))))
                (overlay-get overlay 'codex-center))))
      (let ((window (if file (window-in-direction 'right source) source)))
        (when (and (window-live-p window)
                   (or (not file) (eq (alist-get 'git-diff request) t)))
          (with-current-buffer (window-buffer window)
            (when (and (derived-mode-p 'codex-emacs-git-diff-mode)
                       (equal default-directory root)
                       (equal (and codex-emacs-git-diff--file
                                   (expand-file-name codex-emacs-git-diff--file root)) file))
              (setf (alist-get 'staged request) (if codex-emacs-git-diff--staged t :false)))))))))

(add-hook 'delete-frame-functions #'codex-emacs-review--capture)

(defun codex-emacs-review--clear-ranges (&optional buffer)
  "Prevent explicitly cleared highlights from reappearing on resume.
When BUFFER is supplied, clear only remembered ranges for its file."
  (let ((file (and buffer (buffer-local-value 'buffer-file-name buffer))))
    (maphash (lambda (_root entry)
               (let ((request (plist-get entry :request)))
                 (when (or (not buffer) (and file (equal (alist-get 'file request) file)))
                   (setf (alist-get 'lines request nil t) nil)
                   (setf (alist-get 'center request nil t) nil)
                   (setf (plist-get entry :request) request))))
             codex-emacs-review--projects)))

(add-hook 'codex-emacs-highlight-cleared-hook #'codex-emacs-review--clear-ranges)
(add-hook 'codex-emacs-highlight-buffer-cleared-hook #'codex-emacs-review--clear-ranges)

(defun codex-emacs-review--read-root (prompt)
  "Choose a remembered project with PROMPT."
  (let (roots)
    (maphash (lambda (root entry) (when (plist-get entry :request) (push root roots)))
             codex-emacs-review--projects)
    (unless roots (user-error "No remembered reviews; start one with --display review"))
    (completing-read prompt (sort roots #'string-lessp) nil t nil nil
                     (frame-parameter nil 'codex-emacs-review-root))))

(defun codex-emacs-review-resume (directory)
  "Resume DIRECTORY's last review, recreating its frame when needed."
  (interactive (list (codex-emacs-review--read-root "Resume review: ")))
  (let* ((root (codex-emacs-review--root directory))
         (entry (gethash root codex-emacs-review--projects))
         (frame (plist-get entry :frame)))
    (unless (plist-get entry :request)
      (user-error "No remembered review for %s; start one with --display review" root))
    (when (and frame (frame-live-p frame)) (codex-emacs-review--capture frame))
    (let* ((request (plist-get entry :request))
           (encoded (base64-encode-string (encode-coding-string (json-serialize request) 'utf-8) t)))
      (pcase (alist-get 'action request)
        ("file" (codex-emacs-view-open encoded))
        ("git-diff" (codex-emacs-git-diff-show encoded))
        (_ (error "Invalid remembered review"))))))

(defun codex-emacs-review-forget (directory)
  "Forget DIRECTORY's review without closing its frame or killing buffers."
  (interactive (list (codex-emacs-review--read-root "Forget review: ")))
  ;; Known roots can be forgotten even after their project directory is deleted.
  (let* ((root (if (gethash directory codex-emacs-review--projects) directory
                 (codex-emacs-review--root directory)))
         (entry (gethash root codex-emacs-review--projects))
         (frame (plist-get entry :frame)))
    (unless entry (user-error "No remembered review for %s" root))
    (when (and frame (frame-live-p frame)
               (equal (frame-parameter frame 'codex-emacs-review-root) root))
      (set-frame-parameter frame 'codex-emacs-review-root nil)
      (set-frame-parameter frame 'codex-emacs-review-source-window nil))
    (remhash root codex-emacs-review--projects)
    (message "Forgot review for %s; frame and buffers preserved" root)))

(defun codex-emacs-review-open (encoded)
  "Resume the project requested by base64 JSON ENCODED."
  (let ((data (codex-emacs-request-decode encoded)))
    (codex-emacs-review-resume
     (codex-emacs-view--local-path (alist-get 'root data) t "--review" (alist-get 'root-input data)))))

(provide 'codex-emacs-review)
;;; codex-emacs-review.el ends here
