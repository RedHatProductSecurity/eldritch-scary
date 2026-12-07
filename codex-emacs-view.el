;;; codex-emacs-view.el --- Local file viewing from outside Emacs -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Shared file presentation.  Loading this module never starts an Emacs server.
;; Shared operations accept validated request data.

;;; Code:

(require 'codex-emacs-request)
(require 'codex-emacs-panes)
(require 'cl-lib)
(require 'seq)
(require 'codex-emacs-path)
(require 'codex-emacs-highlight)
(require 'codex-safe-navigation)
(require 'codex-emacs-git-diff)
(require 'codex-emacs-review)

(defun codex-emacs-view--local-path (path directory &optional argument original)
  "Validate PATH as a local file or, when DIRECTORY is non-nil, directory."
  (unless (and (stringp path) (file-name-absolute-p path))
    (codex-emacs-path--reject (or argument "path") (or original path) "expected an absolute local path"))
  (codex-emacs-path-check path directory argument original))

(defun codex-emacs-view--request (data)
  "Validate the decoded JSON request DATA."
  (let* ((file (codex-emacs-view--local-path
                (alist-get 'file data) nil "file" (alist-get 'file-input data)))
         (line (alist-get 'line data))
         (watch (alist-get 'watch data))
         (display (codex-emacs-view--layout (alist-get 'display data) "buffer"))
         (git-diff (codex-emacs-request-boolean data 'git-diff))
         (staged (codex-emacs-request-boolean data 'staged))
         (lines (codex-emacs-highlight--validate (alist-get 'lines data)))
         (center (codex-emacs-request-boolean data 'center))
         (focus (codex-emacs-request-boolean data 'focus))
         (new-pane (codex-emacs-request-boolean data 'new-pane))
         (json-result (codex-emacs-request-boolean data 'json)))
    (unless (and (integerp line) (<= 1 line 2147483647))
      (error "Expected a positive line number"))
    (when watch (error "Unsupported watch option"))
    (when (and staged (not git-diff))
      (error "Staged requires a Git diff"))
    (when (and center (not lines))
      (error "Center requires a highlighted line range"))
    (when (and new-pane (not (member display '("right" "below"))))
      (error "New pane requires display right or below"))
    (list file line watch display git-diff staged lines center focus new-pane json-result)))

(defun codex-emacs-view--layout (value default)
  "Validate layout VALUE, using DEFAULT when omitted."
  (setq value (or value default))
  (unless (member value '("buffer" "right" "below" "frame" "review"))
    (error "Expected display buffer, right, below, frame, or review"))
  value)

(defun codex-emacs-view--existing-frame ()
  "Return the selected graphical frame, or another live graphical frame."
  (if (display-graphic-p (selected-frame)) (selected-frame)
    (cl-find-if #'display-graphic-p (frame-list))))

(defun codex-emacs-view--frame (&optional new)
  "Reuse a graphical frame, unless NEW requests a separate one."
  (or (and (not new) (codex-emacs-view--existing-frame))
      (let ((frame (make-frame
                    `((no-focus-on-map . t)
                      (window-system . ,(cond ((featurep 'pgtk) 'pgtk)
                                              ((featurep 'x) 'x)
                                              (t (error "Graphical Emacs required"))))))))
        (with-selected-frame frame
          ;; This only affects a newly created frame, never an existing layout.
          (delete-other-windows))
        frame)))

(defun codex-emacs-view--main-window ()
  "Choose a regular editable pane in the selected frame."
  (or (cl-find-if (lambda (window)
                    (not (or (window-parameter window 'window-side)
                             (window-dedicated-p window))))
                  (cons (selected-window) (window-list nil 'nomini)))
      (error "No regular pane available; use --display frame")))

(defun codex-emacs-view--adjacent-window (origin role direction &optional any-owned protected-window force-new)
  "Reuse our ROLE pane in DIRECTION from ORIGIN, or split ORIGIN.
With ANY-OWNED, another launcher role can be repurposed to preserve a selection.
When FORCE-NEW is non-nil, always split instead of reusing a launcher pane."
  (let ((neighbor (window-in-direction direction origin)))
    (if (and (not force-new) neighbor
             (not (eq neighbor protected-window))
             (eq (window-parameter neighbor 'codex-emacs-view-origin) origin)
             (or (eq (window-parameter neighbor 'codex-emacs-view-role) role)
                 (and any-owned (memq (window-parameter neighbor 'codex-emacs-view-role)
                                      '(file git-diff))))
             (not (window-dedicated-p neighbor)))
        (progn (set-window-parameter neighbor 'codex-emacs-view-role role) neighbor)
      (let ((window (split-window origin nil direction)))
        (set-window-parameter window 'codex-emacs-view-origin origin)
        (set-window-parameter window 'codex-emacs-view-role role)
        window))))

(defun codex-emacs-view--display (buffer layout &optional diff protected-window force-new)
  "Show BUFFER using LAYOUT, optionally with DIFF on its immediate right.
Preserve keyboard focus and restore the layout if it cannot fit the panes.
When FORCE-NEW is non-nil, do not reuse adjacent launcher panes."
  (let ((configuration (current-window-configuration)))
    (condition-case err
        (let* ((origin (codex-emacs-view--main-window))
               (protected (eq origin protected-window))
               (adjacent (or protected (member layout '("right" "below"))))
               (direction (if (equal layout "below") 'below 'right))
               (window (if adjacent
                           (codex-emacs-view--adjacent-window origin 'file direction protected nil force-new)
                         origin))
               (diff-window (and diff (codex-emacs-view--adjacent-window
                                       window 'git-diff 'right nil protected-window force-new))))
          (display-buffer-record-window (if adjacent 'window 'reuse) window buffer)
          (set-window-buffer window buffer)
          (when diff
            (display-buffer-record-window 'window diff-window diff)
            (set-window-buffer diff-window diff))
          window)
      (error (set-window-configuration configuration)
             (signal (car err) (cdr err))))))

(defconst codex-emacs-view--refresh-confirm-timeout 35
  "Seconds to confirm a revert, shorter than the launcher's client timeout.")

(defun codex-emacs-view--confirm-refresh (file interactivep)
  "Ask the user before discarding FILE's unsaved edits, or signal a failure.
INTERACTIVEP permits confirmation in the caller's terminal frame."
  (let* ((frame (if interactivep (selected-frame) (codex-emacs-view--existing-frame)))
         (answer
          (if (or noninteractive (not (frame-live-p frame))
                  (not (eq (frame-visible-p frame) t)))
              'unavailable
            (with-selected-frame frame
              (let ((use-dialog-box nil))
                (condition-case nil
                    (with-timeout (codex-emacs-view--refresh-confirm-timeout 'timeout)
                      (yes-or-no-p (format "Discard unsaved edits in %S and reload from disk? " file)))
                  (quit nil)))))))
    (unless (eq answer t)
      (user-error
       "Refresh failed: %s; unsaved edits preserved in %S. Revert the buffer in Emacs (M-x revert-buffer), then retry --refresh"
       (pcase answer ('timeout "confirmation timed out")
              ('unavailable "confirmation unavailable") (_ "revert not confirmed"))
       file))))

(defun codex-emacs-refresh-buffer (&optional file original)
  "Reload an open local FILE, asking before discarding any unsaved edits.
Keep modes and use Emacs's fine-grained revert to retain markers, selections,
narrowing, and highlights where the underlying text survives.  No pane opens."
  (interactive)
  (let* ((file (codex-emacs-view--local-path (or file buffer-file-name) nil "--refresh" original))
         (buffer (find-buffer-visiting file))
         (result
          (if (not buffer)
              (format "Refresh skipped: %s is not open" file)
            (with-current-buffer buffer
              (when (buffer-modified-p)
                (codex-emacs-view--confirm-refresh file (called-interactively-p 'interactive)))
              (let ((deactivate-mark nil)
                    (mark-active mark-active)
                    ;; This command is specifically for local file contents.
                    (revert-buffer-function #'revert-buffer--default))
                (codex-safe-call #'revert-buffer-with-fine-grain t t))
              (format "Refreshed %s" file)))))
    (when (called-interactively-p 'interactive) (message "%s" result))
    result))

(defun codex-emacs-view-refresh (encoded)
  "Refresh the local file requested by base64 JSON ENCODED."
  (let ((data (codex-emacs-request-decode encoded "refresh")))
    (codex-emacs-refresh-buffer (alist-get 'file data) (alist-get 'file-input data))))

(defun codex-emacs-view-open (encoded)
  "Display the local file described by base64 JSON ENCODED.
Do not evaluate file/directory locals or revert an existing buffer.  Normal
user-configured major mode hooks still run; this is not a content sandbox."
  (codex-emacs-panes-call
   (codex-emacs-request-decode encoded)
   (lambda (data) (codex-emacs-path--first-request data #'codex-emacs-view--open))))

(defun codex-emacs-view--open (data)
  "Display decoded DATA under the current allowed roots."
  (pcase-let* ((`(,file ,line ,watch ,display ,git-diff ,staged ,lines ,center ,focus ,new-pane ,json-result)
               (codex-emacs-view--request data))
              (protected-window
               (and lines (with-current-buffer (window-buffer (selected-window))
                            (region-active-p))
                    (selected-window))))
    ;; Keep the guard active through opening, display, and user callbacks.
    (codex-safe-call
     (lambda ()
       (let* ((buffer (or (find-buffer-visiting file) (find-file-noselect file)))
              (bounds (and lines (with-current-buffer buffer
                                   (codex-emacs-highlight--bounds lines))))
              ;; Read/validate the diff before changing the visible layout.
              (diff (and git-diff (codex-emacs-git-diff--buffer
                                  (file-name-directory file) staged file
                                  (and protected-window (window-buffer protected-window)))))
              (review-root (when (equal display "review")
                             (if diff (buffer-local-value 'default-directory diff)
                               (codex-emacs-review--root (or watch (file-name-directory file))))))
              (existing (codex-emacs-view--existing-frame))
              (frame (if review-root (codex-emacs-review--frame review-root)
                       (codex-emacs-view--frame (equal display "frame"))))
              window actual-display)
         (with-selected-frame frame
           (setq actual-display (if review-root "review"
                                  (if (and (not existing) new-pane) display
                                    (if (or (not existing) (equal display "frame")) "buffer" display)))
                 window (if review-root (codex-emacs-review--display buffer diff protected-window)
                          (codex-emacs-view--display
                           buffer actual-display diff protected-window new-pane)))
           (let ((position (with-current-buffer buffer
                             (save-excursion
                               (save-restriction
                                 (widen)
                                 (goto-char (point-min))
                                 (forward-line (1- line))
                                 (point))))))
             (set-window-point window position)
             (set-window-start window (if bounds (car bounds) position) t))
           (when bounds (codex-emacs-highlight--show buffer bounds center))
           (when center (codex-emacs-highlight--center window bounds)))
         (when focus (codex-emacs-panes-focus window))
         (when review-root
           (codex-emacs-review--remember
            review-root frame
            `((action . "file") (file . ,file) (line . ,line) (watch . ,(or watch :null))
              ,@(when lines `((lines . ,lines)))
              ,@(when center '((center . t)))
              (display . "review") (git-diff . ,(if git-diff t :false)) (staged . ,(if staged t :false)))))
         (if json-result
             (codex-emacs-panes-result
              "file" window
              `((file . ,file) (line . ,line) (display . ,actual-display)
                (focus-requested . ,(if focus t :false))
                (new-pane-requested . ,(if new-pane t :false))
                (git-diff . ,(if git-diff t :false))
                (staged . ,(if staged t :false))
                (watch . ,(or watch :null))
                (watch-ready . ,(if watch t :false))))
           (format "Showing %s:%d%s%s%s" file line
                   (if lines (format " (highlighted lines %d:%d%s)" (aref lines 0) (aref lines 1)
                                     (if center ", centered" "")) "")
                   (if git-diff (if staged " with staged file diff" " with unstaged file diff") "")
                   (if watch " (project snapshot ready)" ""))))))))

(provide 'codex-emacs-view)
;;; codex-emacs-view.el ends here
