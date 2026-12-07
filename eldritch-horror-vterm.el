;;; eldritch-horror-vterm.el --- Auditable vterm request policy -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
;;; Commentary:
;; All terminal admission rules live here.  vterm already parses OSC 51;E and
;; supplies the originating buffer.  We replace, never extend, its command list.
;; Requests carry bounded command arguments, never Lisp. Pane IDs are limited to
;; this session. Reply filenames are generated under a session-owned directory;
;; input cannot supply callbacks, reply paths, roots, or terminal keystrokes.
;; This limits this output channel, not the host process: same-user processes
;; may access files or an independently enabled Emacs server by other means.
;;; Code:
(require 'cl-lib)
(defvar vterm-eval-cmds)
(defvar vterm-enable-manipulate-selection-data-by-osc52)
(defvar eldritch-horror--root)
(defvar eldritch-horror--roots)
(defvar eldritch-horror--generation)
(defvar eldritch-horror-vterm-mode)
(declare-function eldritch-horror--session "eldritch-horror" ())
(declare-function eldritch-horror--perform "eldritch-horror"
                  (origin operation path &optional start end staged options))
(declare-function eldritch-horror-command-parse "eldritch-horror-commands"
                  (arguments))
(defvar-local eldritch-horror-vterm--saved nil)
(defvar-local eldritch-horror-vterm--timer nil)
(defvar-local eldritch-horror-vterm--replies nil)

(defun eldritch-horror-vterm--handoff-file ()
  "Write and return a private routing handoff for the current vterm."
  (unless (and eldritch-horror-vterm-mode
               (derived-mode-p 'vterm-mode)
               (get-buffer-process (current-buffer))
               (process-live-p (get-buffer-process (current-buffer))))
    (user-error "Select a running, attached vterm first"))
  (unless (and eldritch-horror-vterm--replies
               (file-directory-p eldritch-horror-vterm--replies)
               (not (file-symlink-p eldritch-horror-vterm--replies)))
    (user-error "This vterm has no live routing directory"))
  (let* ((file (expand-file-name "eldritch-routing.conf" eldritch-horror-vterm--replies))
         (temporary (make-temp-file
                     (expand-file-name ".routing-" eldritch-horror-vterm--replies)))
         (environment (eldritch-horror-vterm--environment)))
    (unwind-protect
        (progn
          (with-temp-buffer
            (insert "eldritch-routing-v1\n")
            (dolist (entry environment)
              (when (string-match-p "[\r\n]" entry)
                (error "Invalid newline in routing value"))
              (insert entry "\n"))
            (let ((coding-system-for-write 'utf-8-unix))
              (write-region (point-min) (point-max) temporary nil 'silent)))
          (set-file-modes temporary #o600)
          (rename-file temporary file t)
          (setq temporary nil)
          file)
      (when (and temporary (file-exists-p temporary))
        (delete-file temporary)))))

;;;###autoload
(defun eldritch-horror-vterm-copy-handoff ()
  "Copy a private routing handoff path for a selected attached vterm."
  (interactive)
  (let ((session (if (and (derived-mode-p 'vterm-mode) eldritch-horror-vterm-mode)
                     (current-buffer)
                   (eldritch-horror--session))))
    (with-current-buffer session
      (let ((file (eldritch-horror-vterm--handoff-file)))
        (kill-new file)
        (message "Copied Eldritch routing handoff path: %s" file)
        file))))

(defun eldritch-horror-vterm--reply (id result &optional errorp)
  "Write one completion under the trusted session directory, never a supplied path."
  (when id
    (unless (and eldritch-horror-vterm--replies
                 (string-match-p "\\`[0-9a-f]\\{32\\}\\'" id))
      (error "Invalid reply destination"))
    (let* ((coding-system-for-write 'utf-8-unix)
           (file (expand-file-name (concat id (if errorp ".error" ".ok")) eldritch-horror-vterm--replies))
           (temporary (make-temp-file (expand-file-name ".reply-" eldritch-horror-vterm--replies))))
      (unwind-protect
          (progn
            (write-region (concat result "\n") nil temporary nil 'silent)
            ;; Publish only a complete response; refuse any existing destination.
            (rename-file temporary file nil))
        (when (file-exists-p temporary) (delete-file temporary))))))

(defun eldritch-horror-vterm--cleanup-replies ()
  (when (and eldritch-horror-vterm--replies (file-directory-p eldritch-horror-vterm--replies)
             (not (file-symlink-p eldritch-horror-vterm--replies)))
    (delete-directory eldritch-horror-vterm--replies t))
  (setq eldritch-horror-vterm--replies nil))

(defconst eldritch-horror-vterm--commands
  '(("eldritch" eldritch-horror-vterm-request))
  "Complete allowlist for managed terminals; ordinary vterm defaults are removed.")

(defun eldritch-horror-vterm--environment ()
  "Describe vterm's existing shell helper, PTY and optional Flatpak instance.
Host tools use `flatpak enter' for a Flatpak PTY: identical /dev/pts names
can refer to different devices in separate namespaces.  These are routing
hints, not secrets or authorization credentials.  Requests use native OSC;
completion responses use the private directory created by this attachment."
  (let ((instance
         (if (not (getenv "FLATPAK_ID")) ""
           (with-temp-buffer
             (insert-file-contents "/.flatpak-info")
             (goto-char (point-min))
             (unless (re-search-forward "^instance-id=\\([0-9]+\\)$" nil t)
               (error "Cannot identify this Flatpak instance"))
             (match-string 1)))))
    (list (concat "ELDRITCH_VTERM_SHELL="
                  (expand-file-name "etc/emacs-vterm-bash.sh"
                                    (file-name-directory (locate-library "vterm"))))
          (concat "ELDRITCH_VTERM_TTY=" (process-tty-name (get-buffer-process (current-buffer))))
          (concat "ELDRITCH_VTERM_INSTANCE=" instance)
          (concat "ELDRITCH_VTERM_REPLY_DIR=" (or eldritch-horror-vterm--replies "")))))

(defun eldritch-horror-vterm--line (text)
  "Validate decimal line TEXT without accepting Lisp or numeric suffixes."
  (unless (and (string-match-p "\\`[0-9]+\\'" text)
               (<= 1 (string-to-number text) 2147483647))
    (user-error "Expected a line number from 1 to 2147483647"))
  (string-to-number text))

(defun eldritch-horror-vterm--parse (arguments)
  "Validate command arguments through the fixed command dispatcher."
  (eldritch-horror-command-parse arguments))

(defun eldritch-horror-vterm--run (origin generation data &optional reply)
  "Execute DATA only if ORIGIN still has the same GENERATION.
Scope is read again here, so removing a root revokes queued requests as well."
  (when (buffer-live-p origin)
    (with-current-buffer origin
      (when (and eldritch-horror-vterm-mode (eq generation eldritch-horror--generation))
        (setq eldritch-horror-vterm--timer nil)
        (condition-case err
            (let ((result (apply #'eldritch-horror--perform origin data)))
              (eldritch-horror-vterm--reply reply result)
              (unless reply (message "Eldritch: %s" result)))
          (error
           (eldritch-horror-vterm--reply reply (error-message-string err) t)
           (message "Eldritch request refused: %s" (error-message-string err))))))))

(defun eldritch-horror-vterm-request (&rest arguments)
  "Accept bounded data from this vterm, with an optional completion token."
  (let (reply)
    (condition-case err
        (progn
          (unless (and eldritch-horror-vterm-mode (derived-mode-p 'vterm-mode)
                       eldritch-horror--generation eldritch-horror--root)
            (user-error "Terminal is not attached"))
          (when (and (car arguments) (string-match-p "\\`@[0-9a-f]\\{32\\}\\'" (car arguments)))
            (setq reply (substring (pop arguments) 1)))
          (when eldritch-horror-vterm--timer (user-error "A request is already pending"))
          (let ((data (eldritch-horror-vterm--parse arguments)))
            (setq eldritch-horror-vterm--timer
                  (run-at-time 0 nil #'eldritch-horror-vterm--run
                               (current-buffer) eldritch-horror--generation data reply))))
      (error
       (eldritch-horror-vterm--reply reply (error-message-string err) t)
       (message "Eldritch request refused: %s" (error-message-string err))))))

(define-minor-mode eldritch-horror-vterm-mode
  "Restrict vterm editor requests to this session's scoped API.
Enable using `eldritch-horror-attach'.
Disabling restores previous vterm policy."
  :lighter " Eldritch"
  (if eldritch-horror-vterm-mode
      (progn
        (unless (and (derived-mode-p 'vterm-mode) eldritch-horror--root)
          (setq eldritch-horror-vterm-mode nil)
          (user-error "Use M-x eldritch-scary-attach in a vterm"))
        (unless eldritch-horror-vterm--saved
          (setq eldritch-horror-vterm--saved
                (mapcar (lambda (symbol)
                          (list symbol (local-variable-p symbol) (symbol-value symbol)))
                        '(vterm-eval-cmds vterm-enable-manipulate-selection-data-by-osc52))))
        (unless eldritch-horror--generation
          (setq eldritch-horror--generation (make-symbol "attachment")))
        (unless eldritch-horror-vterm--replies
          (setq eldritch-horror-vterm--replies (make-temp-file "eldritch-replies-" t)))
        (add-hook 'kill-buffer-hook #'eldritch-horror-vterm--cleanup-replies nil t)
        (setq-local vterm-eval-cmds (copy-tree eldritch-horror-vterm--commands)
                    vterm-enable-manipulate-selection-data-by-osc52 nil))
    (when (timerp eldritch-horror-vterm--timer) (cancel-timer eldritch-horror-vterm--timer))
    (setq eldritch-horror-vterm--timer nil eldritch-horror--generation nil)
    (eldritch-horror-vterm--cleanup-replies)
    (remove-hook 'kill-buffer-hook #'eldritch-horror-vterm--cleanup-replies t)
    (dolist (entry eldritch-horror-vterm--saved)
      (if (cadr entry) (set (make-local-variable (car entry)) (nth 2 entry))
        (kill-local-variable (car entry))))
    (setq eldritch-horror-vterm--saved nil)))

(provide 'eldritch-horror-vterm)
;;; eldritch-horror-vterm.el ends here
