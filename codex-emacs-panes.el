;;; codex-emacs-panes.el --- Inspect, label, and target GUI panes -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Code:
(require 'cl-lib)
(require 'json)
(require 'codex-emacs-request)
(require 'codex-emacs-highlight)

(defgroup codex-emacs-panes nil
  "Inspect, target, and label Emacs panes."
  :group 'windows)

(defvar codex-emacs-panes--session
  (substring (secure-hash 'sha256 (format "%s:%s" (emacs-pid) (current-time))) 0 12)
  "Namespace for IDs; preserved on reload and replaced on Emacs restart.")
(defvar codex-emacs-panes--ids (make-hash-table :test #'eq :weakness 'key))
(defvar codex-emacs-panes--counter 0)
(defvar codex-emacs-panes--pending-focus nil
  "Window requested by an in-flight operation with explicit focus.")

(defun codex-emacs-panes--id (object prefix)
  "Return OBJECT's stable session ID with PREFIX, assigning one when needed."
  (or (gethash object codex-emacs-panes--ids)
      (puthash object (format "%s-%s-%d" prefix codex-emacs-panes--session
                              (cl-incf codex-emacs-panes--counter))
               codex-emacs-panes--ids)))

(defvar codex-emacs-panes--base-mode-line nil
  "Default mode line retained while pane identifiers are enabled.")
(defvar codex-emacs-panes--mode-line
  '(:eval (codex-emacs-panes--render-mode-line))
  "Mode line wrapper that reserves space for this pane's identifier.")
(put 'codex-emacs-panes--mode-line 'risky-local-variable t)

(defun codex-emacs-panes--label (window)
  "Return WINDOW's compact label, with its full status ID as a tooltip."
  (let* ((id (codex-emacs-panes--id window "p"))
         (number (car (last (split-string id "-")))))
    (propertize (format "[p%s] " number)
                'face 'mode-line-emphasis
                'help-echo (concat "Pane " id "\nStable identifier for interactive pane inspection."))))

(defun codex-emacs-panes--render-mode-line ()
  "Retain the usual mode line and reserve its right edge for a pane label.
Emacs evaluates this in the window whose mode line is being rendered."
  (let ((window (selected-window)))
    (if (or (not (display-graphic-p (window-frame window)))
            (window-minibuffer-p window)
            (null codex-emacs-panes--base-mode-line))
        codex-emacs-panes--base-mode-line
      (let* ((label (codex-emacs-panes--label window))
             (width (string-width label))
             (available (max 1 (- (window-body-width window) width 1))))
        ;; Bound the existing constructs instead of flattening their text:
        ;; their faces, mouse bindings, and tooltips remain intact.
        (list (list (- available) codex-emacs-panes--base-mode-line)
              (propertize " " 'display `(space :align-to (- right ,width)))
              label)))))

(define-minor-mode codex-emacs-pane-id-mode
  "Show compact pane IDs at the right edge of the default GUI mode line.
Hover over a label for its full stable ID.  IDs belong
to windows, so changing buffers preserves them.  Buffer-local mode lines,
including intentionally hidden ones, keep their own configuration."
  :global t :group 'codex-emacs-panes
  (if codex-emacs-pane-id-mode
      (unless (or (null (default-value 'mode-line-format))
                  (eq (default-value 'mode-line-format) 'codex-emacs-panes--mode-line))
        (setq codex-emacs-panes--base-mode-line (default-value 'mode-line-format))
        (setq-default mode-line-format 'codex-emacs-panes--mode-line))
    ;; Leave a mode line replaced by the user or another package alone.
    (when (eq (default-value 'mode-line-format) 'codex-emacs-panes--mode-line)
      (setq-default mode-line-format codex-emacs-panes--base-mode-line)))
  (force-mode-line-update t))

(defun codex-emacs-panes--targetable-p (window)
  "Whether WINDOW is a regular editable pane in a graphical frame."
  (and (window-live-p window) (display-graphic-p (window-frame window))
       (not (window-minibuffer-p window))
       (not (window-dedicated-p window))
       (not (window-parameter window 'window-side))))

(defun codex-emacs-panes--describe (window)
  "Return JSON-ready metadata for WINDOW, without returning buffer text."
  (with-current-buffer (window-buffer window)
    (let* ((overlay (codex-emacs-highlight--get))
           (start (window-start window))
           (end (or (window-end window t) start)))
      `((id . ,(codex-emacs-panes--id window "p"))
        (selected . ,(if (eq window (frame-selected-window (window-frame window))) t :false))
        (buffer . ,(buffer-name))
        (file . ,(or buffer-file-name :null))
        (modified . ,(if (buffer-modified-p) t :false))
        (targetable . ,(if (codex-emacs-panes--targetable-p window) t :false))
        (edges . ,(vconcat (window-edges window)))
        (body-size . ,(vector (window-body-width window) (window-body-height window)))
        (point-line . ,(line-number-at-pos (window-point window) t))
        (visible-lines . ,(vector (line-number-at-pos start t)
                                  (line-number-at-pos (max start (1- end)) t)))
        (highlight . ,(or (codex-emacs-highlight--lines window) :null))
        (highlight-visible . ,(if (not overlay) :null
                                (if (and (pos-visible-in-window-p (overlay-start overlay) window)
                                         (pos-visible-in-window-p
                                          (max (overlay-start overlay) (1- (overlay-end overlay))) window))
                                    t :false)))))))

(defun codex-emacs-panes-status (encoded)
  "Return encoded JSON metadata for GUI frames and panes requested by ENCODED.
Never open files or frames, select a pane, save, or revert.  IDs are session
bookkeeping only; they grant no permission to open a file."
  (codex-emacs-request-decode encoded "status")
  (let ((data
         `((version . 1) (running . t)
           (frames . ,(vconcat
                       (mapcar
                        (lambda (frame)
                          `((id . ,(codex-emacs-panes--id frame "f"))
                            (selected . ,(if (eq frame (selected-frame)) t :false))
                            (visible . ,(if (eq (frame-visible-p frame) t) t :false))
                            (panes . ,(vconcat (mapcar #'codex-emacs-panes--describe
                                                       (window-list frame 'nomini))))))
                        (cl-remove-if-not #'display-graphic-p (frame-list))))))))
    (concat "Status " (base64-encode-string
                        (encode-coding-string (json-serialize data) 'utf-8) t))))

(defun codex-emacs-panes-focus (window)
  "Select WINDOW and give its frame input focus.
This is intentionally separate from normal launcher display operations, which
preserve the user's selected frame and pane."
  (setq codex-emacs-panes--pending-focus window)
  (select-frame-set-input-focus (window-frame window))
  (select-window window))

(defun codex-emacs-panes-result (action window &optional fields)
  "Encode structured ACTION result metadata for WINDOW and optional FIELDS.
The response contains no buffer text or authentication data."
  (let* ((frame (window-frame window))
         (pane (codex-emacs-panes--describe window))
         (data (append
                `((version . 1)
                  (action . ,action)
                  (frame . ,(codex-emacs-panes--id frame "f"))
                  (pane . ,(alist-get 'id pane))
                  (frame-selected . ,(if (eq frame (selected-frame)) t :false))
                  (selected . ,(alist-get 'selected pane))
                  (buffer . ,(alist-get 'buffer pane))
                  (file . ,(alist-get 'file pane))
                  (modified . ,(alist-get 'modified pane))
                  (visible-lines . ,(alist-get 'visible-lines pane))
                  (highlight . ,(alist-get 'highlight pane))
                  (highlight-visible . ,(alist-get 'highlight-visible pane)))
                fields)))
    (concat "Result " (base64-encode-string
                        (encode-coding-string (json-serialize data) 'utf-8) t))))

(defun codex-emacs-panes--find (id)
  "Resolve status ID to a live, targetable pane without changing selection."
  (unless (and (stringp id) (<= (length id) 64)
               (string-match-p "\\`p-[0-9a-f]\\{12\\}-[1-9][0-9]*\\'" id))
    (error "Expected a pane ID from --status"))
  (let (window)
    (dolist (frame (cl-remove-if-not #'display-graphic-p (frame-list)))
      (dolist (candidate (window-list frame 'nomini))
        (when (equal id (gethash candidate codex-emacs-panes--ids))
          (setq window candidate))))
    (unless (codex-emacs-panes--targetable-p window)
      (user-error "Pane is closed or unavailable; run --status and choose a current targetable pane"))
    window))

(defun codex-emacs-panes-call (data function)
  "Call FUNCTION with DATA, optionally anchored to DATA's pane ID.
Reject stale or unsuitable targets before FUNCTION has any effects.  Preserve
the original selected frame and pane, including when FUNCTION signals."
  (let ((codex-emacs-panes--pending-focus nil)
        result)
    (setq result
          (if (not (assq 'pane data))
              (funcall function data)
            (let ((window (codex-emacs-panes--find (alist-get 'pane data))))
              (unless (member (alist-get 'display data) '(nil "buffer" "right" "below"))
                (error "--pane supports only display buffer, right, or below"))
              (with-selected-frame (window-frame window)
                (with-selected-window window
                  (funcall function data))))))
    ;; Targeted calls restore the original selection after FUNCTION. Reapply
    ;; only the destination explicitly requested by --focus.
    (when (window-live-p codex-emacs-panes--pending-focus)
      (codex-emacs-panes-focus codex-emacs-panes--pending-focus))
    result))

(defun codex-emacs-panes--children (window)
  "Return the direct child windows of WINDOW in display order."
  (when-let* ((child (window-child window)))
    (let (children)
      (while child
        (push child children)
        (setq child (window-next-sibling child)))
      (nreverse children))))

(defun codex-emacs-panes--balance-direction (window horizontal)
  "Balance WINDOW's nested combinations in one direction.
When HORIZONTAL is non-nil, equalize widths; otherwise equalize heights."
  (let ((children (codex-emacs-panes--children window)))
    (when (and children (window-combination-p window horizontal))
      (let* ((size-function (if horizontal #'window-total-width
                              #'window-total-height))
             (target (/ (funcall size-function window) (length children))))
        ;; Leave the final child to absorb any remainder from integer division.
        (dolist (child (butlast children))
          (let ((delta (- target (funcall size-function child))))
            (unless (= delta 0)
              (window-resize child delta horizontal))))))
    (dolist (child children)
      (codex-emacs-panes--balance-direction child horizontal))))

(defun codex-emacs-panes--balance (horizontal)
  "Balance the selected frame's panes in one direction.
Restore the original layout if Emacs cannot satisfy a minimum-size constraint."
  (let ((configuration (current-window-configuration)))
    (condition-case error-data
        (progn
          (codex-emacs-panes--balance-direction (frame-root-window) horizontal)
          (message "Balanced pane %s"
                   (if horizontal "widths" "heights")))
      (error
       (set-window-configuration configuration)
       (signal (car error-data) (cdr error-data))))))

(defun codex-emacs-panes-balance-vertical ()
  "Balance the heights of vertically stacked panes."
  (interactive)
  (codex-emacs-panes--balance nil))

(defun codex-emacs-panes-balance-horizontal ()
  "Balance the widths of horizontally adjacent panes."
  (interactive)
  (codex-emacs-panes--balance t))

(provide 'codex-emacs-panes)
;;; codex-emacs-panes.el ends here
