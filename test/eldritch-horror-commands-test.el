;;; eldritch-horror-commands-test.el --- Native layouts and arguments -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'ert)
(require 'eldritch-horror)

(ert-deftest eldritch-command-cli-and-json-have-the-same-validation ()
  (eldritch-test-session
    (let ((cli (eldritch-horror-command-parse
                '("file" "a.txt" "--lines" "2:4" "--center" "--display" "below"))))
      (should (equal cli (eldritch-horror-command-parse
                          '("json" "{\"file\":\"a.txt\",\"lines\":[2,4],\"center\":true,\"display\":\"below\"}")))))
    (dolist (args '(("file" "x" "--eval" "x")
                    ("file" "x" "--pane") ("split" "diagonal" "x")
                    ("frame") ("frame" "a" "--layout" "grid")
                    ("clear" "x" "--pane" "p")
                    ("refresh" "x" "--focus") ("file" "x" "--center")
                    ("json" "{\"file\":\"x\",\"callback\":\"anything\"}")
                    ("json" "{\"file\":\"x\",\"scope\":[\"/\"]}")
                    ("json" "{\"file\":\"x\",\"focus\":\"false\"}")
                    ("json" "{\"file\":\"x\",\"line\":2,\"lines\":[1,3]}")
                    ("json" "{\"file\":\"x\",\"lines\":[5,2]}")
                    ("json" "{\"file\":\"x\",\"line\":0}")
                    ("json" "[]") ("json" "null")))
      (should-error (eldritch-horror-command-parse args)))))

(ert-deftest eldritch-splits-target-owned-panes-and-preserve-user-selection ()
  (let* ((file (make-temp-file "eldritch-split-" nil ".txt" "first\nsecond\nthird\n"))
         (other (generate-new-buffer " *other pane*"))
         (window-min-width 5)
         source preview lower)
    (unwind-protect
        (save-window-excursion
          (delete-other-windows)
          (eldritch-test-session
            (switch-to-buffer (current-buffer))
            (let ((origin (current-buffer)))
              (setq source (selected-window))
              (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t)))
                (apply #'eldritch-horror--perform origin
                       (eldritch-horror-command-parse (list "file" file)))
                (setq preview (window-in-direction 'right source))
                (should (eldritch-horror-command-owned-p preview origin))
                (should (eq source (selected-window)))
                (should (eq origin (window-buffer source)))
                ;; Unsaved text stays live when the same file is shown again.
                (with-current-buffer (window-buffer preview) (goto-char (point-max)) (insert "unsaved\n"))
                (apply #'eldritch-horror--perform origin
                       (eldritch-horror-command-parse (list "split" "below" file "2" "3")))
                (setq lower (window-in-direction 'below preview))
                (should (eq (window-buffer lower) (window-buffer preview)))
                (should (buffer-modified-p (window-buffer lower)))
                (should (eq source (selected-window)))
                (should (= 3 (length (gethash "panes" (json-parse-string
                                  (eldritch-horror--perform origin "status" nil))))))
                ;; Repurposing a preview by hand revokes its target ownership.
                (should (string-match-p "columns" (eldritch-horror-command-status origin t)))
                (should (string-match-p "rows" (eldritch-horror-command-status origin t)))
                (set-window-buffer preview other)
                (should-error (eldritch-horror--perform origin "file" file))
                (should-error
                 (apply #'eldritch-horror--perform origin
                        (eldritch-horror-command-parse
                         (list "file" file "--pane" (codex-emacs-panes--id preview "p") "--display" "buffer"))))
                (should (eq other (window-buffer preview)))
                (should (= 2 (length (gethash "panes" (json-parse-string
                                  (eldritch-horror--perform origin "status" nil))))))))))
      (when-let* ((buffer (find-buffer-visiting file)))
        (with-current-buffer buffer (set-buffer-modified-p nil)) (kill-buffer buffer))
      (kill-buffer other) (delete-file file))))

(ert-deftest eldritch-frame-validates-all-paths-before-opening-and-orders-columns ()
  (let* ((root (make-temp-file "eldritch-frame-" t))
         (files (mapcar (lambda (name) (expand-file-name name root)) '("a" "b" "c" "d")))
         (window-min-width 5)
         (codex-emacs-path--request-scope (list root)))
    (unwind-protect
        (progn
          (dolist (file files) (with-temp-file file (insert file)))
          (cl-letf (((symbol-function 'make-frame) (lambda (&rest _) (ert-fail "Created frame before validation"))))
            (should-error (eldritch-horror-command-frame (current-buffer) (append files '("/does-not-exist")) "columns")))
          ;; Real window layout in the batch frame; only GUI creation is stubbed.
          (save-window-excursion
            (delete-other-windows)
            (cl-letf (((symbol-function 'make-frame) (lambda (&rest _) (selected-frame)))
                      ((symbol-function 'make-frame-visible) #'ignore))
              (let* ((first (eldritch-horror-command-frame (current-buffer) files "columns"))
                     (windows (sort (window-list nil 'nomini)
                                    (lambda (a b) (< (car (window-edges a)) (car (window-edges b)))))))
                (should (eq first (car windows)))
                (should (equal files (mapcar (lambda (window) (buffer-file-name (window-buffer window))) windows)))
                (should (<= (- (apply #'max (mapcar #'window-total-width windows))
                               (apply #'min (mapcar #'window-total-width windows))) 1))))))
      (dolist (file files) (when-let* ((buffer (find-buffer-visiting file))) (kill-buffer buffer)))
      (delete-directory root t))))

(ert-deftest eldritch-frame-rolls-back-on-layout-failure ()
  (let* ((file (make-temp-file "eldritch-frame-fail-"))
         (codex-emacs-path--request-scope (list temporary-file-directory))
         deleted)
    (unwind-protect
        (cl-letf (((symbol-function 'make-frame) (lambda (&rest _) (selected-frame)))
                  ((symbol-function 'split-window) (lambda (&rest _) (error "Too small")))
                  ((symbol-function 'delete-frame) (lambda (&rest _) (setq deleted t))))
          (should-error (eldritch-horror-command-frame (current-buffer) (list file file) "rows"))
          (should deleted))
      (when-let* ((buffer (find-buffer-visiting file))) (kill-buffer buffer))
      (delete-file file))))

;;; eldritch-horror-commands-test.el ends here
