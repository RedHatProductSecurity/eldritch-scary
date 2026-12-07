;;; codex-code.el --- Integrate Codex CLI into Emacs -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;; Copyright (C) 2026

;; Keywords: tools, ai, codex

;;; Commentary:

;; Run the Codex CLI in a project-aware vterm buffer and send it prompts, files,
;; buffers, and selected code without leaving Emacs.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'project nil t)
(require 'codex-emacs-path)
(require 'codex-emacs-panes)
(defvar vterm-mode-map)
(defvar vterm--redraw-timer)
(declare-function vterm "vterm")
(declare-function vterm-send-return "vterm")
(declare-function vterm-send-string "vterm")
(declare-function vterm-send-key "vterm")
(declare-function vterm--delayed-redraw "vterm")
(declare-function vterm--window-adjust-process-window-size "vterm")
(declare-function vterm-reset-cursor-point "vterm")
(declare-function vterm--self-insert "vterm")
(defvar eldritch-horror--generation)
(declare-function eldritch-horror-attach "eldritch-horror" (root))
(declare-function eldritch-horror-vterm--environment "eldritch-horror-vterm" ())

(with-eval-after-load 'vterm
  ;; Codex uses Shift+Left/Right to enter/leave questions.  Copy mode disables this
  ;; local map, so its text-selection behavior remains available.
  (dolist (key '("S-<left>" "S-<right>"))
    (define-key vterm-mode-map (kbd key) #'vterm--self-insert)))

(defgroup codex-code nil
  "Integration with the Codex CLI."
  :group 'tools
  :prefix "codex-code-")

(defcustom codex-code-cli-command "codex"
  "Executable used to launch the Codex CLI."
  :type 'string
  :group 'codex-code)

(defcustom codex-code-cli-arguments '("--no-alt-screen")
  "Arguments passed to the Codex CLI for each Emacs session.

The shell starts in the chosen project directory; no provider flags are added."
  :type '(repeat string)
  :group 'codex-code)

(defcustom codex-code-auto-show t
  "Whether sending a prompt should show and select the Codex window."
  :type 'boolean
  :group 'codex-code)

(defcustom codex-code-use-project-context t
  "Whether sessions should start at the current Emacs project root."
  :type 'boolean
  :group 'codex-code)

(defvar-local codex-code--project-root nil
  "Project root associated with the current Codex vterm buffer.")

(defvar-local codex-code--terminal-id nil
  "Terminal identity inherited by Codex launched in this buffer.")
(defvar-local codex-code--thread-id nil
  "Codex thread explicitly linked to this terminal, for resumed sessions.")

(defun codex-code--live-terminal-p (buffer)
  "Return non-nil if BUFFER contains a running vterm process."
  (and (buffer-live-p buffer)
       (with-current-buffer buffer
         (and (derived-mode-p 'vterm-mode)
              (process-live-p (get-buffer-process buffer))))))

(defun codex-code--session-p (buffer)
  "Whether BUFFER is a running vterm associated with Codex."
  (and (codex-code--live-terminal-p buffer)
       (with-current-buffer buffer
         (or codex-code--project-root codex-code--terminal-id
             codex-code--thread-id))))

(defun codex-code--thread-id-p (value)
  "Whether VALUE is a canonical lowercase UUID string."
  (and (stringp value)
       (string-match-p
        "\\`[0-9a-f]\\{8\\}-[0-9a-f]\\{4\\}-[0-9a-f]\\{4\\}-[0-9a-f]\\{4\\}-[0-9a-f]\\{12\\}\\'"
        value)))

(defun codex-code-link-thread (thread)
  "Link the current running vterm to a resumed Codex THREAD UUID.
Use this for a terminal started before --me support; new C-c a s sessions
inherit their terminal identity automatically.  This does not restart Codex."
  (interactive (list (read-string "Codex thread UUID: ")))
  (unless (codex-code--live-terminal-p (current-buffer))
    (user-error "Select the running Codex vterm first"))
  (unless (codex-code--thread-id-p thread)
    (user-error "Expected a lowercase Codex thread UUID"))
  (dolist (buffer (buffer-list))
    (when (equal thread (buffer-local-value 'codex-code--thread-id buffer))
      (with-current-buffer buffer (setq-local codex-code--thread-id nil))))
  (setq-local codex-code--thread-id thread)
  (message "Linked this Codex thread to %s" (buffer-name)))

(defun codex-code--display-terminal (buffer)
  "Show existing terminal BUFFER in the selected regular GUI pane."
  (unless (codex-code--live-terminal-p buffer)
    (user-error "Codex terminal is no longer running"))
  (let ((window (selected-window)))
    (unless (codex-emacs-panes--targetable-p window)
      (user-error "Select a regular graphical pane"))
    (set-window-buffer window buffer)
    (with-current-buffer buffer
      (unless (bound-and-true-p vterm-copy-mode)
        (vterm-reset-cursor-point)
        (set-window-point window (point))))
    (format "Showing Codex terminal %S in pane %s" (buffer-name buffer)
            (codex-emacs-panes--id window "p"))))

;;;###autoload
(defun codex-code-me ()
  "Show a running Codex session in this pane, without starting another process.
Use the sole session immediately; prompt when several are running.
Never start a session or send terminal input."
  (interactive)
  (let ((buffers (cl-remove-if-not #'codex-code--session-p (buffer-list))))
    (unless buffers
      (user-error "No running Codex session; use C-c a s to start one"))
    (message "%s"
             (codex-code--display-terminal
              (if (cdr buffers)
                  (get-buffer (completing-read "Codex session: "
                                              (mapcar #'buffer-name buffers)
                                              nil t))
                (car buffers))))))

;;;###autoload
(defun codex-code-redraw-terminal (&optional application)
  "Resynchronize and redraw the current live vterm without clearing it.
Keep copy mode paused; in that mode, only repaint the Emacs frame.
Otherwise sync the terminal size, flush pending drawing, and find its cursor.
With prefix APPLICATION, also send Ctrl-T twice to a linked Codex terminal.
This uses Codex's default transcript toggle to rebuild its active view;
use it only while Codex is running with that shortcut."
  (interactive "P")
  (unless (and (codex-code--live-terminal-p (current-buffer))
               (bound-and-true-p vterm--term)
               (eq (window-buffer) (current-buffer)))
    (user-error "Select a running vterm first; C-c a m shows Codex"))
  (when (and application (not (codex-code--session-p (current-buffer))))
    (user-error "The stronger repaint requires a linked Codex terminal"))
  (unless (bound-and-true-p vterm-copy-mode)
    ;; These internal APIs belong to the installed vterm package.  Keep the
    ;; version dependency here, without replacing its filter or size policy.
    (unless (and (fboundp 'vterm--window-adjust-process-window-size)
                 (fboundp 'vterm--delayed-redraw))
      (user-error "This vterm version lacks the expected redraw functions"))
    (when (timerp vterm--redraw-timer)
      (cancel-timer vterm--redraw-timer))
    (setq vterm--redraw-timer nil)
    (let* ((process (get-buffer-process (current-buffer)))
           (size (vterm--window-adjust-process-window-size
                  process (get-buffer-window-list (current-buffer) nil t))))
      (when size
        (set-process-window-size process (cdr size) (car size))))
    (vterm--delayed-redraw (current-buffer))
    (vterm-reset-cursor-point)
    (set-window-point (selected-window) (point))
    (when application
      ;; Let Codex rebuild its own view, using the same toggle to enter and
      ;; leave the transcript.  No Escape, Return, clear, or reset is sent.
      (dotimes (_ 2) (vterm-send-key "t" nil nil t))))
  (redraw-frame (selected-frame))
  (message (cond
            ((bound-and-true-p vterm-copy-mode)
             "Repainted frame; VTermCopy stays paused (C-c C-t resumes)")
            (application "Requested Codex view rebuild; terminal size synchronized")
            (t "Repainted vterm; C-u C-c a l also rebuilds the active Codex view"))))

(defun codex-code--resolve-terminal (data)
  "Resolve DATA's identity to exactly one running Codex terminal.
Prefer its terminal ID when supplied; never fall back from a stale ID to a
thread, or guess from buffer names, directories or the selected terminal."
  (let* ((terminal (alist-get 'terminal-id data))
         (thread (alist-get 'thread-id data)))
    (unless (and (or terminal thread)
                 (or (null terminal)
                     (and (stringp terminal) (<= (length terminal) 32)
                          (string-match-p "\\`b-[0-9a-f]\\{12\\}-[1-9][0-9]\\{0,9\\}\\'" terminal)))
                 (or (null thread) (codex-code--thread-id-p thread)))
      (error "Expected a valid Codex terminal or thread identity"))
    (let ((matches (cl-remove-if-not
                    (lambda (buffer)
                      (and (codex-code--session-p buffer)
                           (equal (or terminal thread)
                                  (buffer-local-value (if terminal 'codex-code--terminal-id
                                                        'codex-code--thread-id) buffer))))
                    (buffer-list))))
      (unless (= (length matches) 1)
        (user-error (if matches "Multiple terminals match; link the intended session explicitly"
                      "No linked Codex terminal; use C-c a s, or M-x codex-code-link-thread in the resumed vterm")))
      (car matches))))

(defun codex-code-show-terminal (encoded)
  "Show the running Codex terminal identified by JSON ENCODED in a pane."
  (let* ((data (codex-emacs-request-decode encoded "me"))
         (buffer (codex-code--resolve-terminal data)))
    (codex-emacs-panes-call
     data (lambda (_data) (codex-code--display-terminal buffer)))))

(defun codex-code-redraw-session (encoded)
  "Rebuild the identified Codex session's visible view requested by ENCODED.
Reuse the interactive recovery, preserving pane contents and keyboard focus.
An explicit pane must already show this session; never show a hidden terminal
or send input to an unrelated pane.  Copy mode remains paused."
  (let* ((data (codex-emacs-request-decode encoded "redraw"))
         (buffer (codex-code--resolve-terminal data)))
    (unless (assq 'pane data)
      (let ((window
             (cl-find-if
              (lambda (candidate)
                (and (eq (window-buffer candidate) buffer)
                     (codex-emacs-panes--targetable-p candidate)))
              (cons (selected-window) (get-buffer-window-list buffer nil 'visible)))))
        (unless window
          (user-error "Codex terminal is hidden; use --me before --redraw"))
        (push (cons 'pane (codex-emacs-panes--id window "p")) data)))
    (codex-emacs-panes-call
     data
     (lambda (_data)
       (unless (eq (window-buffer) buffer)
         (user-error "Target pane does not display this Codex session; use --status"))
       (concat "Redraw: " (codex-code-redraw-terminal t))))))

(defun codex-code--project-root ()
  "Return the directory Codex should use for the current buffer."
  (let ((fallback (file-name-as-directory
                   (expand-file-name default-directory))))
    (if (and codex-code-use-project-context
             (fboundp 'project-current))
        (let ((project (project-current nil)))
          (if project
              (file-name-as-directory
               (expand-file-name
                (project-root project)))
            fallback))
      fallback)))

(defun codex-code--session-label (root)
  "Return a concise display label for ROOT."
  (let ((name (file-name-nondirectory (directory-file-name root))))
    (if (string-empty-p name) root name)))

(defun codex-code--find-session (root)
  "Return the live Codex session associated with ROOT, if any."
  (cl-find-if
   (lambda (buffer)
     (with-current-buffer buffer
       (and (codex-code--live-terminal-p buffer) codex-code--project-root
            (equal (file-truename codex-code--project-root)
                   (file-truename root)))))
   (buffer-list)))

(defun codex-code--direct-executable-p ()
  "Return non-nil when Codex is directly executable in Emacs' environment."
  (or (and (file-name-absolute-p codex-code-cli-command)
           (file-executable-p codex-code-cli-command))
      (executable-find codex-code-cli-command)))

(defun codex-code--use-flatpak-host-bridge-p ()
  "Return non-nil when Codex should launch through Flatpak's host bridge."
  (and (getenv "FLATPAK_ID")
       (not (codex-code--direct-executable-p))
       (executable-find "flatpak-spawn")))

(defun codex-code--executable-available-p ()
  "Return non-nil when the configured Codex CLI can be launched."
  (or (codex-code--direct-executable-p)
      (codex-code--use-flatpak-host-bridge-p)))

(defun codex-code--launch-command (root)
  "Build the shell command that launches Codex in ROOT."
  (let ((arguments
         (append (list codex-code-cli-command)
                 codex-code-cli-arguments)))
    (setq arguments (append (list "/usr/bin/env")
                            (eldritch-horror-vterm--environment) arguments))
    (when (codex-code--use-flatpak-host-bridge-p)
      (setq arguments (append '("flatpak-spawn" "--host") arguments)))
    (concat "cd " (shell-quote-argument root) " && "
            (mapconcat #'shell-quote-argument arguments " "))))

(defun codex-code--create-session (root)
  "Create and launch a Codex vterm session for ROOT."
  (unless (require 'vterm nil t)
    (user-error "vterm is missing; install the vterm package"))
  (when (file-remote-p root)
    (user-error "Codex Emacs sessions require a local directory"))
  (unless (codex-code--executable-available-p)
    (user-error "Cannot find the Codex CLI executable: %s"
                codex-code-cli-command))
  (let* ((default-directory root)
         (name (generate-new-buffer-name
                (format "*eldritch-scary:%s*" (codex-code--session-label root))))
         (buffer (save-window-excursion (vterm name))))
    (with-current-buffer buffer
      (setq-local codex-code--project-root root
                  codex-code--terminal-id (codex-emacs-panes--id buffer "b")))
    (with-current-buffer buffer
      (eldritch-horror-attach root)
      (vterm-send-string (codex-code--launch-command root))
      (vterm-send-return))
    buffer))

(defun codex-code--get-session (&optional root)
  "Return or create the Codex session for ROOT or the current project."
  (let* ((root (file-name-as-directory
                (expand-file-name (or root (codex-code--project-root)))))
         (buffer (or (codex-code--find-session root)
                     (codex-code--create-session root))))
    buffer))

(defun codex-code--show-window (buffer)
  "Display Codex BUFFER like a regular `vterm' in the selected window."
  (pop-to-buffer-same-window buffer)
  (selected-window))

(defun codex-code--send-string (text)
  "Send TEXT as a prompt to the current project's Codex session."
  (let ((buffer (codex-code--get-session)))
    (with-current-buffer buffer
      ;; Bracketed paste keeps multiline code in one composer submission.
      (vterm-send-string text t)
      (vterm-send-return))
    (when codex-code-auto-show
      (codex-code--show-window buffer))
    buffer))

(defun codex-code--copy-selection (&optional strip-margin)
  "Copy the active vterm selection, optionally removing STRIP-MARGIN."
  (unless (derived-mode-p 'vterm-mode)
    (user-error "Select text in a vterm buffer"))
  (unless (use-region-p)
    (user-error "Select text with the mouse first"))
  (let ((text (substring-no-properties
               (filter-buffer-substring (region-beginning) (region-end)))))
    (kill-new (if strip-margin
                  (replace-regexp-in-string "^.\\{1,2\\}" "" text)
                text)))
  (deactivate-mark)
  (unless (bound-and-true-p vterm-copy-mode)
    (vterm-reset-cursor-point))
  (message (if strip-margin
               "Copied selection minus the first two characters of each line"
             "Copied selection")))

;;;###autoload
(defun codex-code-copy-selection ()
  "Copy selected vterm text, preserving prefixes and indentation.
Join soft wraps using vterm's normal copy filter.  Do not toggle copy mode
or send terminal input."
  (interactive)
  (codex-code--copy-selection))

;;;###autoload
(defun codex-code-copy-command ()
  "Copy selected vterm text, removing its first two characters per line.
Select the text with the mouse in the live terminal; copy mode is not
required or toggled.  Include the two-character display margin in the
selection.  Lines shorter than two characters become empty.  Vterm's
normal copy filter joins soft wraps before the prefixes are removed."
  (interactive)
  (codex-code--copy-selection t))

(defun codex-code--context-file-name (filename root)
  "Return a useful prompt path for FILENAME relative to ROOT."
  (cond
   ((not filename) "unsaved buffer")
   ((file-in-directory-p filename root)
    (file-relative-name filename root))
   (t (abbreviate-file-name filename))))

(defun codex-code--region-prompt (start end instruction)
  "Build a prompt for START through END using INSTRUCTION."
  (let* ((root (codex-code--project-root))
         (filename (buffer-file-name))
         (display-name (codex-code--context-file-name filename root))
         (start-line (line-number-at-pos start))
         (end-line (line-number-at-pos end))
         (text (buffer-substring-no-properties start end)))
    (format "%s\n\nFile: %s\nLines: %d-%d\n\n<selected_code>\n%s\n</selected_code>"
            instruction display-name start-line end-line text)))

;;;###autoload
(defun codex-code-start (&optional root)
  "Start or show the configured agent CLI in ROOT.

Interactively, prompt for ROOT using the current project as the default."
  (interactive
   (let ((default-root (codex-code--project-root)))
     (list (read-directory-name "Codex root directory: "
                                default-root default-root t))))
  (let ((buffer (codex-code--get-session root)))
    (with-current-buffer buffer
      (unless eldritch-horror--generation
        (eldritch-horror-attach codex-code--project-root)))
    (codex-code--show-window buffer)))

;;;###autoload
(defun codex-code-ask (question)
  "Ask Codex QUESTION."
  (interactive "sAsk Codex: ")
  (codex-code--send-string question))

;;;###autoload
(defun codex-code-send-command (command)
  "Send raw COMMAND to the Codex composer."
  (interactive "sCodex command: ")
  (codex-code--send-string command))

;;;###autoload
(defun codex-code-send-region (start end)
  "Send the active region from START to END to Codex."
  (interactive "r")
  (unless (use-region-p)
    (user-error "No region selected"))
  (codex-code--send-string
   (codex-code--region-prompt
    start end "Use this selected code as context for my next request.")))

;;;###autoload
(defun codex-code-send-buffer ()
  "Send the current buffer contents to Codex."
  (interactive)
  (let* ((root (codex-code--project-root))
         (name (codex-code--context-file-name (buffer-file-name) root))
         (text (buffer-substring-no-properties (point-min) (point-max))))
    (codex-code--send-string
     (format "Use this current buffer as context. It may contain unsaved changes.\n\nFile: %s\n\n<buffer_contents>\n%s\n</buffer_contents>"
             name text))))

;;;###autoload
(defun codex-code-read-file ()
  "Ask Codex to read and analyze the current file."
  (interactive)
  (let ((filename (buffer-file-name)))
    (unless filename
      (user-error "Buffer is not visiting a file"))
    (codex-code--send-string
     (format "Read and analyze %s."
             (codex-code--context-file-name
              filename (codex-code--project-root))))))

;;;###autoload
(defun codex-code-edit-file (instruction)
  "Ask Codex to edit the current file according to INSTRUCTION."
  (interactive "sEdit instruction: ")
  (let ((filename (buffer-file-name)))
    (unless filename
      (user-error "Buffer is not visiting a file"))
    (codex-code--send-string
     (format "Edit %s: %s"
             (codex-code--context-file-name
              filename (codex-code--project-root))
             instruction))))

;;;###autoload
(defun codex-code-explain-region (start end)
  "Ask Codex to explain the region from START to END."
  (interactive "r")
  (unless (use-region-p)
    (user-error "No region selected"))
  (codex-code--send-string
   (codex-code--region-prompt
    start end "Explain this code clearly, including its role and any non-obvious behavior.")))

;;;###autoload
(defun codex-code-improve-region (start end)
  "Ask Codex to suggest improvements for START through END."
  (interactive "r")
  (unless (use-region-p)
    (user-error "No region selected"))
  (codex-code--send-string
   (codex-code--region-prompt
    start end "Review this code and suggest focused improvements. Do not edit files yet.")))

;;;###autoload
(defun codex-code-fix-region (start end)
  "Ask Codex to diagnose and fix bugs in START through END."
  (interactive "r")
  (unless (use-region-p)
    (user-error "No region selected"))
  (codex-code--send-string
   (codex-code--region-prompt
    start end "Diagnose bugs in this code, edit the file to fix confirmed issues, and run focused validation.")))

;;;###autoload
(defun codex-code-review ()
  "Ask Codex to review the current project's changes."
  (interactive)
  (codex-code--send-string "/review"))

;;;###autoload
(defun codex-code-status ()
  "Show Codex session status."
  (interactive)
  (codex-code--send-string "/status"))

;;;###autoload
(defun codex-code-toggle-window ()
  "Toggle the current project's Codex buffer."
  (interactive)
  (let* ((root (codex-code--project-root))
         (buffer (codex-code--find-session root)))
    (if-let* ((window (and buffer (get-buffer-window buffer))))
        (switch-to-prev-buffer window 'bury)
      (codex-code--show-window (or buffer (codex-code--get-session))))))

;;;###autoload
(defun codex-code-restart ()
  "Restart the Codex session for the current project."
  (interactive)
  (let* ((root (codex-code--project-root))
         (buffer (codex-code--find-session root)))
    (when (buffer-live-p buffer)
      (when-let* ((process (get-buffer-process buffer)))
        (set-process-query-on-exit-flag process nil))
      (kill-buffer buffer))
    (codex-code--show-window (codex-code--create-session root))
    (message "Codex session restarted for %s"
             (codex-code--session-label root))))

(autoload 'codex-emacs-refresh-buffer "codex-emacs-view" nil t)
(autoload 'codex-emacs-highlight-visit "codex-emacs-highlight" nil t)
(autoload 'codex-emacs-highlight-clear-buffer "codex-emacs-highlight" nil t)
(autoload 'codex-git-review "codex-git-review" nil t)

(defconst codex-code--commands
  '((?s "Start" codex-code-start)
    (?m "Me" codex-code-me)
    (?l "Redraw terminal" codex-code-redraw-terminal)
    (?w "Copy selection" codex-code-copy-selection)
    (?W "Copy minus margin" codex-code-copy-command)
    (?a "Ask" codex-code-ask)
    (?r "Region" codex-code-send-region)
    (?b "Buffer" codex-code-send-buffer)
    (?f "File" codex-code-read-file)
    (?e "Edit" codex-code-edit-file)
    (?x "Explain" codex-code-explain-region)
    (?i "Improve" codex-code-improve-region)
    (?F "Fix" codex-code-fix-region)
    (?v "Review" codex-code-review)
    (?d "Git review panel" codex-git-review)
    (?p "Session scope" eldritch-horror-scope)
    (?j "Copy routing handoff" eldritch-horror-vterm-copy-handoff)
    (?S "Status" codex-code-status)
    (?R "Restart" codex-code-restart)
    (?t "Toggle" codex-code-toggle-window)
    (?g "Refresh file" codex-emacs-refresh-buffer)
    (?h "Highlight" codex-emacs-highlight-visit)
    (?c "Clear highlight" codex-emacs-highlight-clear-buffer)
    (?V "Balance pane heights" codex-emacs-panes-balance-vertical)
    (?H "Balance pane widths" codex-emacs-panes-balance-horizontal))
  "Commands shared by the prefix keymap and menu: (KEY LABEL COMMAND).")

(defvar codex-code-command-map (make-sparse-keymap)
  "Prefix keymap for Codex commands.")

;; Update the existing map so global and minor-mode prefixes keep sharing it.
(dolist (entry codex-code--commands)
  (define-key codex-code-command-map (vector (car entry)) (nth 2 entry)))
(define-key codex-code-command-map (kbd "?") #'codex-code-menu)

(defvar codex-code-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c a") codex-code-command-map)
    map)
  "Keymap for `codex-code-mode'.")

;;;###autoload
(define-minor-mode codex-code-mode
  "Minor mode for interacting with the Codex CLI.

\\{codex-code-mode-map}"
  :lighter " Codex"
  :keymap codex-code-mode-map
  :group 'codex-code)

;;;###autoload
(define-globalized-minor-mode global-codex-code-mode
  codex-code-mode
  (lambda () (codex-code-mode 1))
  :group 'codex-code)

;;;###autoload
(defun codex-code-menu ()
  "Show a compact menu of Codex commands."
  (interactive)
  (let* ((prompt (concat "Eldritch Scary: "
                         (mapconcat (lambda (entry)
                                      (format "[%c] %s" (car entry) (cadr entry)))
                                    codex-code--commands "  ")
                         "  [q] Quit: "))
         (choice (read-char-choice prompt (append (mapcar #'car codex-code--commands) '(?q))))
         (command (nth 2 (assq choice codex-code--commands))))
    (if command (call-interactively command)
      (message "Cancelled"))))

(provide 'codex-code)

;;; codex-code.el ends here
