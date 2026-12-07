;;; eldritch-horror-vterm-test.el --- Actual shell/PTY/OSC delivery -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'codex-terminal-test-helper)
(require 'eldritch-horror)

(defconst eldritch-test-request
  (expand-file-name "../eldritch-request" (file-name-directory load-file-name)))

(defun eldritch-test-call (&rest arguments)
  "Run the helper while allowing Emacs to process its native requests."
  (with-temp-buffer
    (let ((process (make-process :name "eldritch-helper-test" :buffer (current-buffer)
                                 :command (cons eldritch-test-request arguments)
                                 :connection-type 'pipe :noquery t :sentinel #'ignore))
          (deadline (+ (float-time) 12)))
      (unwind-protect
          (progn
            (while (and (process-live-p process) (< (float-time) deadline))
              (accept-process-output nil 0.05))
            (should-not (process-live-p process))
            (accept-process-output process 0.05)
            (list (process-exit-status process) (buffer-string)))
        (when (process-live-p process) (delete-process process))))))

(ert-deftest eldritch-vterm-copy-handoff-is-on-prefix-key ()
  (should (eq (lookup-key codex-code-command-map (kbd "j"))
              #'eldritch-horror-vterm-copy-handoff)))

(ert-deftest eldritch-vterm-copy-handoff-is-private-and-session-scoped ()
  (codex-terminal-test--with-vterm
    (eldritch-horror-attach temporary-file-directory)
    (let ((kill-ring nil)
          (replies eldritch-horror-vterm--replies)
          (expected (eldritch-horror-vterm--environment))
          handoff)
      (unwind-protect
          (progn
            ;; The command can be invoked from another Emacs buffer and chooses
            ;; the sole attached vterm without changing the selected window.
            (with-temp-buffer
              (setq handoff (eldritch-horror-vterm-copy-handoff)))
            (should (equal handoff (current-kill 0)))
            (should (equal handoff (expand-file-name "eldritch-routing.conf" replies)))
            (should (= #o600 (file-modes handoff)))
            (with-temp-buffer
              (insert-file-contents handoff)
              (should
               (equal (split-string (buffer-string) "\n" t)
                      (cons "eldritch-routing-v1" expected))))
            (should (eq buffer (window-buffer (selected-window))))
            (should (process-live-p vterm--process)))
        (eldritch-horror-vterm-mode -1))
      (should-not (file-exists-p replies))
      (should-not (file-exists-p handoff)))))

(ert-deftest eldritch-request-config-handoff-overrides-stale-process-environment ()
  (codex-terminal-test--with-vterm
    (eldritch-horror-attach temporary-file-directory)
    (let* ((environment (eldritch-horror-vterm--environment))
           (process-environment (append environment process-environment))
           (handoff (eldritch-horror-vterm--handoff-file))
           (vterm-timer-delay 0.01))
      (unwind-protect
          (let ((process-environment (copy-sequence process-environment)))
            (setenv "ELDRITCH_VTERM_SHELL" "/must-not-source")
            (setenv "ELDRITCH_VTERM_TTY" "/dev/null")
            (setenv "ELDRITCH_VTERM_INSTANCE" "1945291610")
            (setenv "ELDRITCH_VTERM_REPLY_DIR" "/must-not-use")
            (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t)))
              (pcase-let ((`(,status ,output)
                           (eldritch-test-call "--config" handoff "status" "--ascii")))
                (should (= 0 status))
                (should (string-match-p "p-" output)))))
        (eldritch-horror-vterm-mode -1)))))

(ert-deftest eldritch-request-config-rejects-non-private-handoff ()
  (codex-terminal-test--with-vterm
    (eldritch-horror-attach temporary-file-directory)
    (let* ((environment (eldritch-horror-vterm--environment))
           (process-environment (append environment process-environment))
           (handoff (eldritch-horror-vterm--handoff-file)))
      (unwind-protect
          (progn
            (set-file-modes handoff #o644)
            (with-temp-buffer
              (should (= 2 (call-process eldritch-test-request nil '(t t) nil
                                         "--config" handoff "doctor")))
              (should (string-match-p "handoff file must be private"
                                      (buffer-string))))
            (set-file-modes handoff #o600))
        (eldritch-horror-vterm-mode -1)))))

(ert-deftest eldritch-request-config-requires-a-handoff-path ()
  (with-temp-buffer
    (should (= 2 (call-process eldritch-test-request nil '(t t) nil
                               "--config" "" "doctor")))
    (should (string-match-p "--config needs a nonempty HANDOFF path"
                            (buffer-string)))))

(ert-deftest eldritch-real-native-completion-and-json-request-roundtrip ()
  (codex-terminal-test--with-vterm
    (eldritch-horror-attach temporary-file-directory)
    (let* ((directory (make-temp-file "eldritch-roundtrip-" t))
           (file (expand-file-name "two 'quoted' words.txt" directory))
           (request (expand-file-name "request.json" directory))
           (replies eldritch-horror-vterm--replies)
           (process-environment (append (eldritch-horror-vterm--environment) process-environment))
           (vterm-timer-delay 0.01)
           opened)
      (unwind-protect
          (progn
            (should (= #o700 (file-modes replies)))
            (with-temp-file file (insert "one\ntwo\nthree\n"))
            (with-temp-file request
              (insert (json-serialize `((file . ,file) (lines . [1 2]) (center . t)))))
            (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t)))
              (pcase-let ((`(,status ,output) (eldritch-test-call "request" request)))
                (should (= 0 status))
                (should (equal file (gethash "file" (json-parse-string output)))))
              (setq opened (find-buffer-visiting file))
              (should opened)
              (pcase-let ((`(,status ,output) (eldritch-test-call "status")))
                (should (= 0 status))
                (should (= 2 (length (gethash "panes" (json-parse-string output))))))
              (with-current-buffer opened (insert "unsaved"))
              (pcase-let ((`(,status ,output) (eldritch-test-call "refresh" file)))
                (should (= 1 status))
                (should (string-match-p "Unsaved edits preserved" output)))
              (pcase-let ((`(,status ,output) (eldritch-test-call "eval" "(error \"no\")")))
                (should (= 1 status))
                (should (string-match-p "Unknown editor operation" output))))
            (should-not (directory-files replies nil "^[^.].*"))
            (should (eq buffer (window-buffer (selected-window)))))
        (when (buffer-live-p opened)
          (with-current-buffer opened (set-buffer-modified-p nil)) (kill-buffer opened))
        (eldritch-horror-vterm-mode -1)
        (should-not (file-exists-p replies))
        (delete-directory directory t)))))

(ert-deftest eldritch-request-explains-missing-routing-before-delivery ()
  (dolist (missing '("ELDRITCH_VTERM_SHELL" "ELDRITCH_VTERM_TTY"
                    "ELDRITCH_VTERM_INSTANCE"))
    (let ((process-environment (copy-sequence process-environment)))
      (setenv "ELDRITCH_VTERM_SHELL" "/must-not-source")
      (setenv "ELDRITCH_VTERM_TTY" "/must-not-create")
      (setenv "ELDRITCH_VTERM_INSTANCE" "")
      (setenv missing nil)
      (with-temp-buffer
        (should (= 2 (call-process eldritch-test-request nil '(t t) nil
                                   "file" "unused")))
        (should (string-match-p (concat "missing editor routing variables: " missing)
                                (buffer-string)))
        (should (string-match-p "C-c a s" (buffer-string)))
        (should (string-match-p "without changing the running CLI's"
                                (buffer-string)))
        (should (string-match-p "--config HANDOFF" (buffer-string)))))))

(ert-deftest eldritch-request-rejects-empty-required-routing ()
  (dolist (empty '("ELDRITCH_VTERM_SHELL" "ELDRITCH_VTERM_TTY"))
    (let ((process-environment (copy-sequence process-environment)))
      (setenv "ELDRITCH_VTERM_SHELL" "/must-not-source")
      (setenv "ELDRITCH_VTERM_TTY" "/must-not-create")
      (setenv "ELDRITCH_VTERM_INSTANCE" "")
      (setenv empty "")
      (with-temp-buffer
        (should (= 2 (call-process eldritch-test-request nil '(t t) nil
                                   "file" "unused")))
        (should (string-match-p (concat "missing editor routing variables: " empty)
                                (buffer-string)))))))

(ert-deftest eldritch-doctor-checks-routing-without-sourcing-or-writing-to-pty ()
  (codex-terminal-test--with-vterm
    (let* ((environment (eldritch-horror-vterm--environment))
           (process-environment (append environment process-environment))
           (directory (make-temp-file "eldritch-doctor-" t))
           (helper (expand-file-name "helper.sh" directory))
           (sentinel (expand-file-name "must-not-exist" directory))
           (before (buffer-string)))
      (unwind-protect
          (progn
            (with-temp-file helper
              (insert "touch " (shell-quote-argument sentinel) "\n"))
            (setenv "ELDRITCH_VTERM_SHELL" helper)
            (dolist (instance (delete-dups (list (getenv "ELDRITCH_VTERM_INSTANCE") "")))
              (setenv "ELDRITCH_VTERM_INSTANCE" instance)
              (with-temp-buffer
                (should (= 0 (call-process eldritch-test-request nil '(t t) nil "doctor")))
                (should (string-match-p "routing checks passed" (buffer-string)))
                (should (string-match-p "session scope are not checked" (buffer-string))))
              (should-not (file-exists-p sentinel)))
            (accept-process-output vterm--process 0.05)
            (should (equal before (buffer-string))))
        (delete-directory directory t)))))

(ert-deftest eldritch-doctor-rejects-missing-helper-and-non-terminal-paths ()
  (let* ((process-environment (copy-sequence process-environment))
         (directory (make-temp-file "eldritch-invalid-routing-" t))
         (regular (expand-file-name "regular-file" directory))
         (absent (expand-file-name "absent" directory)))
    (unwind-protect
        (progn
          (with-temp-file regular (insert "unchanged"))
          (setenv "ELDRITCH_VTERM_INSTANCE" "")
          (dolist (values (list (list absent "/dev/null" "ELDRITCH_VTERM_SHELL")
                                (list regular absent "ELDRITCH_VTERM_TTY")
                                (list regular regular "ELDRITCH_VTERM_TTY")
                                (list regular "/dev/null" "ELDRITCH_VTERM_TTY")))
            (setenv "ELDRITCH_VTERM_SHELL" (nth 0 values))
            (setenv "ELDRITCH_VTERM_TTY" (nth 1 values))
            (with-temp-buffer
              (should (= 2 (call-process eldritch-test-request nil '(t t) nil "doctor")))
              (should (string-match-p (nth 2 values) (buffer-string)))))
          (should-not (file-exists-p absent))
          (with-temp-buffer
            (insert-file-contents regular)
            (should (equal (buffer-string) "unchanged"))))
      (delete-directory directory t))))

(ert-deftest eldritch-doctor-rejects-extra-arguments ()
  (with-temp-buffer
    (should (= 2 (call-process eldritch-test-request nil '(t t) nil "doctor" "file" "unused")))
    (should (string-match-p "Usage:" (buffer-string)))))

(ert-deftest eldritch-real-vterm-shell-helper-delivers-through-pty ()
  (codex-terminal-test--with-vterm
    (eldritch-horror-attach temporary-file-directory)
    (let* ((vterm-timer-delay 0.01)
           (file (make-temp-file "eldritch-pty-"))
           (environment (eldritch-horror-vterm--environment))
           (process-environment (append environment process-environment))
           received)
      (unwind-protect
          (cl-letf (((symbol-function 'codex-emacs-refresh-buffer)
                     (lambda (path &rest _) (setq received path))))
            ;; Exercise both same-instance and native (empty instance) routing.
            ;; The wrapper still delegates to the installed helper unchanged.
            (dolist (instance (delete-dups (list (getenv "ELDRITCH_VTERM_INSTANCE") "")))
              (setenv "ELDRITCH_VTERM_INSTANCE" instance)
              (setq received nil)
              (should (= 0 (call-process eldritch-test-request nil nil nil
                                         "--async" "refresh" file)))
              (let ((deadline (+ (float-time) 3)))
                (while (and (not received) (< (float-time) deadline))
                  (accept-process-output vterm--process 0.05)))
              (should (equal received file)))
            (should (eq buffer (current-buffer)))
            (should (eq buffer (window-buffer (selected-window))))
            (should (process-live-p vterm--process)))
        (eldritch-horror-vterm-mode -1)
        (delete-file file)))))
