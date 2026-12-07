;;; eldritch-scary-test.el --- Public entry point checks -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'ert)
(require 'eldritch-scary)

(ert-deftest eldritch-scary-public-keymap-keeps-legacy-commands ()
  (dolist (entry codex-code--commands)
    (let ((public (lookup-key eldritch-scary-command-map (vector (car entry))))
          (legacy (nth 2 entry)))
      (should (string-prefix-p "eldritch-scary-" (symbol-name public)))
      (should (commandp public))
      (should (eq (indirect-function public) (indirect-function legacy)))
      (should (eq legacy (lookup-key codex-code-command-map (vector (car entry))))))))

(ert-deftest eldritch-scary-settings-share-the-launcher-configuration ()
  (let ((original codex-code-cli-command))
    (unwind-protect
        (progn
          (setq eldritch-scary-cli-command "test-agent")
          (should (equal codex-code-cli-command "test-agent")))
      (setq codex-code-cli-command original))))

(ert-deftest eldritch-scary-mode-keeps-global-bindings-opt-in ()
  (with-temp-buffer
    (let ((global (lookup-key (current-global-map) (kbd "C-c a"))))
      (eldritch-scary-mode 1)
      (should (eq (key-binding (kbd "C-c a s")) 'eldritch-scary-start))
      (eldritch-scary-mode -1)
      (should (equal (lookup-key (current-global-map) (kbd "C-c a")) global)))))

;;; eldritch-scary-test.el ends here
