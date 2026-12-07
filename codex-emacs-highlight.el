;;; codex-emacs-highlight.el --- Persistent review ranges -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; One range per buffer, visible in every pane displaying that buffer.

;;; Code:
(require 'codex-emacs-request)
(declare-function codex-emacs-panes-call "codex-emacs-panes" (data function))

(defface codex-emacs-highlight-marker-face
  '((((class color) (background dark)) (:foreground "#5FD7D7" :weight bold))
    (((class color) (background light)) (:foreground "#007A78" :weight bold))
    (t (:inherit shadow :weight bold)))
  "Face for the fringe marker on the range currently being discussed with Codex."
  :group 'faces)

(defconst codex-emacs-highlight--marker-display
  '(left-fringe right-triangle codex-emacs-highlight-marker-face)
  "Display specification for the marker at the start of a Codex range.")
(defconst codex-emacs-highlight--bar-display
  '(left-fringe filled-rectangle codex-emacs-highlight-marker-face)
  "Display specification for the wide bar between a Codex range's ends.")

(defvar-local codex-emacs-highlight--overlay nil
  "This buffer's Codex range, shared by all panes displaying the buffer.")
(put 'codex-emacs-highlight--overlay 'permanent-local t)
(defvar-local codex-emacs-highlight--end-marker nil
  "Overlay drawing the marker at the end of the current range.")
(put 'codex-emacs-highlight--end-marker 'permanent-local t)
(defvar codex-emacs-highlight-cleared-hook nil
  "Hook run when all ranges are explicitly cleared, including review memory.")
(defvar codex-emacs-highlight-buffer-cleared-hook nil
  "Hook run with a buffer whose range and remembered ranges were cleared.")

(defun codex-emacs-highlight--get (&optional buffer)
  "Return BUFFER's live range overlay, or the current buffer's when omitted."
  (when (buffer-live-p (or buffer (current-buffer)))
    (with-current-buffer (or buffer (current-buffer))
      (when (and (overlayp codex-emacs-highlight--overlay)
                 (eq (overlay-buffer codex-emacs-highlight--overlay) (current-buffer)))
        codex-emacs-highlight--overlay))))

(defun codex-emacs-highlight--remove ()
  "Remove only the current buffer's Codex range."
  (when-let* ((overlay (codex-emacs-highlight--get)))
    (delete-overlay overlay))
  (when (overlayp codex-emacs-highlight--end-marker)
    (delete-overlay codex-emacs-highlight--end-marker))
  (setq codex-emacs-highlight--overlay nil
        codex-emacs-highlight--end-marker nil)
  (remove-hook 'after-change-functions #'codex-emacs-highlight--refresh-end-marker t))

(defun codex-emacs-highlight--refresh-end-marker (&rest _)
  "Keep the current range's bottom marker at the last marked line."
  (when-let* ((range (codex-emacs-highlight--get)))
    (when (overlayp codex-emacs-highlight--end-marker)
      (delete-overlay codex-emacs-highlight--end-marker))
    (save-excursion
      (goto-char (max (overlay-start range) (1- (overlay-end range))))
      (let ((position (line-beginning-position)))
        ;; Give the fringe renderer a character-sized overlay at the endpoint.
        ;; The before-string is still the only visible content; buffer text is
        ;; not changed.
        (setq codex-emacs-highlight--end-marker
              (make-overlay position (min (1+ position) (point-max))
                            (current-buffer) nil nil)))
      (overlay-put codex-emacs-highlight--end-marker 'before-string
                   (propertize " " 'display codex-emacs-highlight--marker-display))
      (overlay-put codex-emacs-highlight--end-marker 'evaporate t))))

(defun codex-emacs-highlight--restore-change-hook ()
  "Restore marker maintenance after a major mode resets local hooks."
  (when (codex-emacs-highlight--get)
    (add-hook 'after-change-functions #'codex-emacs-highlight--refresh-end-marker nil t)
    (codex-emacs-highlight--refresh-end-marker)))

(add-hook 'after-change-major-mode-hook #'codex-emacs-highlight--restore-change-hook)

(defun codex-emacs-highlight--validate (lines)
  "Validate an optional JSON vector of inclusive LINES."
  (unless (or (null lines)
              (and (vectorp lines) (= (length lines) 2)
                   (integerp (aref lines 0)) (integerp (aref lines 1))
                   (<= 1 (aref lines 0) (aref lines 1) 2147483647)))
    (error "Expected lines [START, END] with 1 <= START <= END <= 2147483647"))
  lines)

(defun codex-emacs-highlight--bounds (lines)
  "Return inclusive LINES as buffer bounds without changing point or narrowing."
  (codex-emacs-highlight--validate lines)
  (let ((accessible-min (point-min)) (accessible-max (point-max)) bounds)
    (save-excursion
      (save-restriction
        (widen)
        (let ((count (count-lines (point-min) (point-max))))
          (unless (<= (aref lines 1) count)
            (user-error "Requested range exceeds the buffer's %d lines" count)))
        (goto-char (point-min))
        (forward-line (1- (aref lines 0)))
        (let ((start (point)))
          (forward-line (1+ (- (aref lines 1) (aref lines 0))))
          (setq bounds (cons start (point))))))
    (unless (and (<= accessible-min (car bounds)) (<= (cdr bounds) accessible-max))
      (user-error "Requested range is outside the narrowing; widen the buffer first"))
    bounds))

(defun codex-emacs-highlight-clear-buffer ()
  "Clear this buffer's Codex highlight and remembered review ranges."
  (interactive)
  (codex-emacs-highlight--remove)
  (run-hook-with-args 'codex-emacs-highlight-buffer-cleared-hook (current-buffer))
  (let ((result (format "Cleared Codex highlight in %S" (buffer-name))))
    (when (called-interactively-p 'interactive) (message "%s" result))
    result))

(defun codex-emacs-highlight-clear (&optional encoded)
  "Clear Codex highlights and remembered ranges, leaving selections alone.
ENCODED may target one pane's buffer; otherwise clear all buffers."
  (interactive)
  (let* ((data (and encoded (codex-emacs-request-decode encoded "clear-highlight")))
         (result
          (if (assq 'pane data)
              (progn
                ;; Load lazily: pane metadata itself uses this highlight module.
                (require 'codex-emacs-panes)
                (save-excursion
                  (codex-emacs-panes-call
                   data (lambda (_data) (codex-emacs-highlight-clear-buffer)))))
            (dolist (buffer (buffer-list))
              (with-current-buffer buffer
                (when (local-variable-p 'codex-emacs-highlight--overlay)
                  (codex-emacs-highlight--remove))))
            (run-hooks 'codex-emacs-highlight-cleared-hook)
            "Cleared Codex highlights")))
    (when (called-interactively-p 'interactive) (message "%s" result))
    result))

(defun codex-emacs-highlight--show (buffer bounds &optional center)
  "Mark BUFFER's validated BOUNDS in all its panes, remembering CENTER.
Keep the buffer's syntax faces intact; the persistent overlay anchors the range
and draws fringe markers at its first and last lines.  Other buffers and their
reviews retain their own markers."
  (with-current-buffer buffer
    (codex-emacs-highlight--remove)
    (setq codex-emacs-highlight--overlay
          (make-overlay (car bounds) (cdr bounds) buffer nil nil))
    (overlay-put codex-emacs-highlight--overlay 'before-string
                (propertize " " 'display codex-emacs-highlight--marker-display))
    (overlay-put codex-emacs-highlight--overlay 'line-prefix
                (propertize " " 'display codex-emacs-highlight--bar-display))
    (overlay-put codex-emacs-highlight--overlay 'codex-center center)
    (overlay-put codex-emacs-highlight--overlay 'evaporate t)
    (add-hook 'after-change-functions #'codex-emacs-highlight--refresh-end-marker nil t)
    (codex-emacs-highlight--refresh-end-marker)))

(defun codex-emacs-highlight--center (window bounds)
  "Center BOUNDS vertically in WINDOW without changing point or selection.
Count wrapped display rows.  A range taller than the pane starts at the top;
the accessible buffer beginning may limit the context above shorter ranges."
  (with-selected-window window
    (let* ((rows (count-screen-lines (car bounds) (cdr bounds) nil window))
           (padding (max 0 (/ (- (window-body-height window) rows) 2))))
      (save-excursion
        (goto-char (car bounds))
        (vertical-motion (- padding) window)
        (set-window-start window (point) t)))))

(defun codex-emacs-highlight-visit ()
  "Jump to and center this buffer's existing Codex highlight.
Keep the current narrowing; report a hidden or missing range without moving."
  (interactive)
  (let ((overlay (codex-emacs-highlight--get)))
    (unless overlay (user-error "No Codex highlight in this buffer"))
    (let ((bounds (cons (overlay-start overlay) (overlay-end overlay))))
      (unless (<= (point-min) (car bounds) (cdr bounds) (point-max))
        (user-error "Highlight is outside the narrowing; widen the buffer first"))
      (goto-char (car bounds))
      (codex-emacs-highlight--center (selected-window) bounds))))

(defun codex-emacs-highlight--lines (window)
  "Return the range of WINDOW's current buffer as line numbers, following edits."
  (when-let* ((buffer (and (window-live-p window) (window-buffer window)))
              (overlay (codex-emacs-highlight--get buffer)))
    (with-current-buffer buffer
      (vector (line-number-at-pos (overlay-start overlay) t)
              (line-number-at-pos (max (overlay-start overlay) (1- (overlay-end overlay))) t)))))

;; Adopt the former global overlay when upgrading a running Emacs session.
(let ((previous (default-value 'codex-emacs-highlight--overlay)))
  (when (overlayp previous)
    (setq-default codex-emacs-highlight--overlay nil)
    (when-let* ((buffer (overlay-buffer previous)))
      (with-current-buffer buffer
        (setq codex-emacs-highlight--overlay previous)
        (overlay-put previous 'window nil)))))

(provide 'codex-emacs-highlight)
;;; codex-emacs-highlight.el ends here
