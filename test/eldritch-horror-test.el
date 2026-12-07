;;; eldritch-horror-test.el --- Native admission tests -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'ert)
(require 'eldritch-horror)
(defvar vterm-eval-cmds '(("find-file" find-file)))
(defvar vterm-enable-manipulate-selection-data-by-osc52 t)

(defmacro eldritch-test-session (&rest body)
  `(with-temp-buffer
     (setq major-mode 'vterm-mode)
     (eldritch-horror-attach temporary-file-directory)
     (unwind-protect (progn ,@body) (eldritch-horror-vterm-mode -1))))

(ert-deftest eldritch-reload-preserves-session-state-and-buffer-edits ()
  (eldritch-test-session
    (insert "unsaved terminal text")
    (let ((generation eldritch-horror--generation)
          (roots eldritch-horror--roots)
          (buffer (current-buffer))
          (window (selected-window)))
      (eldritch-horror-reload)
      (should (eq buffer (current-buffer)))
      (should (eq window (selected-window)))
      (should (eq generation eldritch-horror--generation))
      (should (equal roots eldritch-horror--roots))
      (should eldritch-horror-vterm-mode)
      (should (equal vterm-eval-cmds eldritch-horror-vterm--commands))
      (should (buffer-modified-p))
      (should (equal (buffer-string) "unsaved terminal text")))))

(ert-deftest eldritch-reload-refuses-unsaved-source-before-loading-any-module ()
  (let* ((file (symbol-file 'eldritch-horror-reload 'defun))
         (buffer (find-file-noselect file)))
    (unwind-protect
        (progn
          (with-current-buffer buffer
            (let ((inhibit-read-only t)) (insert ";; unsaved test edit\n")))
          (cl-letf (((symbol-function 'load)
                     (lambda (&rest _) (ert-fail "Loaded before checking unsaved edits"))))
            (should-error (eldritch-horror-reload) :type 'user-error))
          (with-current-buffer buffer
            (should (buffer-modified-p))
            (should (string-prefix-p ";; unsaved test edit" (buffer-string)))))
      (with-current-buffer buffer (set-buffer-modified-p nil))
      (kill-buffer buffer))))

(ert-deftest eldritch-reload-checks-shared-dependencies-before-loading ()
  (let* ((file (symbol-file 'codex-emacs-git-diff--show 'defun))
         (buffer (find-file-noselect file)))
    (unwind-protect
        (progn
          (with-current-buffer buffer (insert ";; unsaved dependency edit\n"))
          (cl-letf (((symbol-function 'load)
                     (lambda (&rest _) (ert-fail "Loaded before checking dependencies"))))
            (should-error (eldritch-horror-reload) :type 'user-error))
          (should (buffer-modified-p buffer)))
      (with-current-buffer buffer (set-buffer-modified-p nil))
      (kill-buffer buffer))))

(ert-deftest eldritch-adapter-replaces-and-restores-policy ()
  (let ((original vterm-eval-cmds))
    (eldritch-test-session
      (should (equal vterm-eval-cmds eldritch-horror-vterm--commands))
      (should-not vterm-enable-manipulate-selection-data-by-osc52)
      (eldritch-horror-vterm-mode -1)
      (should (eq vterm-eval-cmds original))
      (should-not (local-variable-p 'vterm-eval-cmds)))))

(ert-deftest eldritch-parser-rejects-authority-and-invalid-data ()
  (eldritch-test-session
    (dolist (args '(("eval" "anything") ("scope" "/") ("file" "x" "0")
                    ("file" "x" "1x") ("file" "x" "2147483648")
                    ("file" "x" "4" "2") ("file" "x" "1" "2" "extra")
                    ("refresh" "x" "--force") ("diff" "." "yes")
                    ("clear" "x" "other-session") ("file" "/ssh:host:/file")
                    ("file" "x" 2) ("file")))
      (should-error (eldritch-horror-vterm--parse args)))
    (should-error (eldritch-horror-vterm--parse (list "file" (make-string 9000 ?a))))))

(ert-deftest eldritch-relative-path-ignores-terminal-cwd ()
  (eldritch-test-session
    (let ((default-directory "/"))
      (should (equal (cadr (eldritch-horror-vterm--parse '("file" "a")))
                     (expand-file-name "a" temporary-file-directory))))))

(ert-deftest eldritch-scope-is-per-session-and-empty-denies ()
  (let* ((file (make-temp-file "eldritch-scope-"))
         (other (generate-new-buffer " *other-session*")))
    (unwind-protect
        (eldritch-test-session
          (with-current-buffer other (setq-local eldritch-horror--roots nil))
          (should (eldritch-horror--perform (current-buffer) "refresh" file))
          (should-error (eldritch-horror--perform other "refresh" file))
          (setq eldritch-horror--roots nil)
          (should-error (eldritch-horror--perform (current-buffer) "refresh" file)))
      (kill-buffer other) (delete-file file))))

(ert-deftest eldritch-scope-rejects-outside-and-symlink-escape ()
  (let* ((root (make-temp-file "eldritch-root-" t))
         (file (make-temp-file "eldritch-outside-"))
         (link (expand-file-name "escape" root)))
    (unwind-protect
        (eldritch-test-session
          (make-symbolic-link file link)
          (setq eldritch-horror--roots (list root))
          (should-error (eldritch-horror--perform (current-buffer) "refresh" file))
          (should-error (eldritch-horror--perform (current-buffer) "refresh" link)))
      (delete-directory root t) (delete-file file))))

(ert-deftest eldritch-queued-request-checks-current-scope-and-generation ()
  (let ((file (make-temp-file "eldritch-queued-")) called)
    (unwind-protect
        (eldritch-test-session
          (let ((generation eldritch-horror--generation))
            (cl-letf (((symbol-function 'codex-emacs-refresh-buffer)
                       (lambda (&rest _) (setq called t))))
              (setq eldritch-horror--roots nil)
              (eldritch-horror-vterm--run (current-buffer) generation (list "refresh" file))
              (should-not called)
              (setq eldritch-horror--roots (list temporary-file-directory))
              (eldritch-horror-vterm-mode -1)
              (eldritch-horror-vterm--run (current-buffer) generation (list "refresh" file))
              (should-not called)
              (eldritch-horror-attach temporary-file-directory)
              (eldritch-horror-vterm--run (current-buffer) generation (list "refresh" file))
              (should-not called))))
      (delete-file file))))

(ert-deftest eldritch-request-queue-is-bounded ()
  (eldritch-test-session
    (eldritch-horror-vterm-request "file" "a")
    (let ((first eldritch-horror-vterm--timer))
      (should (timerp first))
      (eldritch-horror-vterm-request "file" "b")
      (should (eq first eldritch-horror-vterm--timer)))))

(ert-deftest eldritch-refresh-preserves-unsaved-buffer-without-prompt ()
  (let* ((file (make-temp-file "eldritch-unsaved-" nil nil "disk"))
         (buffer (find-file-noselect file)))
    (unwind-protect
        (eldritch-test-session
          (with-current-buffer buffer (insert "unsaved"))
          (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) (ert-fail "Prompted"))))
            (should-error (eldritch-horror--perform (current-buffer) "refresh" file)))
          (with-current-buffer buffer
            (should (buffer-modified-p)) (should (string-match-p "unsaved" (buffer-string)))))
      (with-current-buffer buffer (set-buffer-modified-p nil))
      (kill-buffer buffer) (delete-file file))))

(ert-deftest eldritch-clear-affects-only-specified-in-scope-buffer ()
  (let* ((a (make-temp-file "eldritch-a-" nil nil "a\n"))
         (b (make-temp-file "eldritch-b-" nil nil "b\n"))
         (ba (find-file-noselect a)) (bb (find-file-noselect b)))
    (unwind-protect
        (eldritch-test-session
          (codex-emacs-highlight--show ba '(1 . 2))
          (codex-emacs-highlight--show bb '(1 . 2))
          (eldritch-horror--perform (current-buffer) "clear" a)
          (should-not (codex-emacs-highlight--get ba))
          (should (codex-emacs-highlight--get bb)))
      (kill-buffer ba) (kill-buffer bb) (delete-file a) (delete-file b))))

(ert-deftest eldritch-repeated-enable-keeps-pending-generation ()
  (eldritch-test-session
    (eldritch-horror-vterm-request "file" "a")
    (let ((generation eldritch-horror--generation)
          (timer eldritch-horror-vterm--timer))
      (eldritch-horror-vterm-mode 1)
      (should (eq generation eldritch-horror--generation))
      (should (eq timer eldritch-horror-vterm--timer)))))

(ert-deftest eldritch-rejects-dedicated-side-and-foreign-preview-windows ()
  (let ((file (make-temp-file "eldritch-window-")))
    (unwind-protect
        (save-window-excursion
          (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t)))
           (eldritch-test-session
            (switch-to-buffer (current-buffer))
            (let ((window (selected-window)))
              (unwind-protect
                  (progn
                    (set-window-dedicated-p window t)
                    (should-error (eldritch-horror--perform (current-buffer) "file" file))
                    (set-window-dedicated-p window nil)
                    (set-window-parameter window 'window-side 'left)
                    (should-error (eldritch-horror--perform (current-buffer) "file" file))
                    (set-window-parameter window 'window-side nil)
                    (let ((preview (split-window-right)))
                      (set-window-parameter preview 'codex-emacs-view-origin window)
                      (set-window-parameter preview 'eldritch-horror-owner 'other-session)
                      (should-error (eldritch-horror--perform (current-buffer) "file" file))))
                (set-window-dedicated-p window nil)
                (set-window-parameter window 'window-side nil))))))
      (delete-file file))))

(ert-deftest eldritch-killed-origin-cannot-execute ()
  (let ((origin (generate-new-buffer " *dead eldritch*")))
    (kill-buffer origin)
    (cl-letf (((symbol-function 'eldritch-horror--perform)
               (lambda (&rest _) (ert-fail "Executed killed origin"))))
      (eldritch-horror-vterm--run origin 'old '("refresh" "unused")))))
