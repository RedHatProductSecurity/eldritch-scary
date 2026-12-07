;;; codex-emacs-path-test.el --- Path policy boundaries -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'ert)
(require 'codex-emacs-view)

(defmacro codex-path-test--fixture (&rest body)
  (declare (indent 0))
  `(let* ((parent (file-name-as-directory (make-temp-file "codex-policy-" t)))
          (root (expand-file-name "allowed/" parent))
          (outside (expand-file-name "allowed-other/" parent))
          (file (expand-file-name "café's [file].txt" root))
          (other (expand-file-name "outside.txt" outside))
          (codex-emacs-view-allowed-roots (list parent))
          (codex-emacs-path--initial-root nil)
          (codex-emacs-path--pending-root nil))
     (unwind-protect
         (progn
           (make-directory root) (make-directory outside)
           (with-temp-file file (insert "inside\n"))
           (with-temp-file other (insert "outside\n"))
           ,@body)
       (dolist (buffer (buffer-list))
         (when (and (buffer-file-name buffer)
                    (string-prefix-p parent (buffer-file-name buffer)))
           (with-current-buffer buffer (set-buffer-modified-p nil))
           (kill-buffer buffer)))
       (delete-directory parent t))))

(ert-deftest codex-path-positive-alphabet-and-metadata-do-not-invoke-handlers ()
  (codex-path-test--fixture
    (let ((file-name-handler-alist
           (list (cons ".*" (lambda (&rest _) (ert-fail "Filename handler invoked"))))))
      (should (equal (codex-emacs-view--local-path file nil) file))
      (dolist (bad '("/ssh:host:/file" "/sftp:host:/file" "/tmp/a\nb" "/tmp/a\0b"
                     "/tmp/a\u202eb" "/tmp/name$" ""))
        (should-error (codex-emacs-view--local-path bad nil) :type 'user-error)))))

(ert-deftest codex-path-roots-check-real-targets-and-directory-boundaries ()
  (codex-path-test--fixture
    (let ((codex-emacs-view-allowed-roots (list root))
          (escape (expand-file-name "escape" root))
          (root-alias (expand-file-name "root-alias" parent)))
      (make-symbolic-link other escape)
      (make-symbolic-link root root-alias)
      (should (equal (codex-emacs-path-check root t) root))
      (should (equal (codex-emacs-path-check file nil) file))
      (should-error (codex-emacs-path-check outside t) :type 'user-error)
      (should-error (codex-emacs-path-check other nil) :type 'user-error)
      (should-error (codex-emacs-path-check escape nil) :type 'user-error)
      (let ((codex-emacs-view-allowed-roots (list root-alias)))
        (should (equal (codex-emacs-path-check file nil) file)))
      (with-temp-buffer
        (setq-local codex-emacs-view-allowed-roots nil)
        (should-error (codex-emacs-path-check other nil) :type 'user-error)))))

(ert-deftest codex-path-invalid-settings-fail-closed ()
  (codex-path-test--fixture
    (dolist (roots (list t (list "relative-root") (list root "/missing-policy-directory")
                        (list root 12) (list "/ssh:host:/directory")))
      (let ((codex-emacs-view-allowed-roots roots))
        (should-error (codex-emacs-path-check file nil) :type 'user-error)))))

(ert-deftest codex-path-errors-escape-and-bound-original-spelling ()
  (codex-path-test--fixture
    (let* ((codex-emacs-view-allowed-roots (list root))
           (original (concat "../bad\n\033\u202e" (make-string 5000 ?x)))
           (err (should-error (codex-emacs-view--local-path other nil "--refresh" original)
                              :type 'user-error))
           (message (error-message-string err)))
      (should (string-match-p "--refresh=" message))
      (should (string-prefix-p "Path policy: --refresh=\"../bad\\n\\u001b\\u202e" message))
      (should (string-match-p (regexp-quote "\\n") message))
      (should (string-match-p "truncated" message))
      (should (string-match-p "resolved=" message))
      (should (string-match-p "codex-emacs-view-allowed-roots" message))
      (should (< (length message) 600))
      (should (cl-every (lambda (char) (<= 32 char 126)) message)))))

(ert-deftest codex-path-denial-precedes-open-refresh-git-and-review ()
  (codex-path-test--fixture
    (let ((codex-emacs-view-allowed-roots (list root)))
      (cl-letf (((symbol-function 'find-file-noselect) (lambda (&rest _) (ert-fail "Opened denied file")))
                ((symbol-function 'codex-emacs-view--frame) (lambda (&rest _) (ert-fail "Created frame")))
                ((symbol-function 'make-process) (lambda (&rest _) (ert-fail "Started process")))
                ((symbol-function 'revert-buffer-with-fine-grain) (lambda (&rest _) (ert-fail "Reverted buffer"))))
        (should-error (codex-emacs-view-open
                       (base64-encode-string (json-serialize `((file . ,other) (line . 1))) t))
                      :type 'user-error)
        (should-error (codex-emacs-refresh-buffer other) :type 'user-error)
        (should-error (codex-emacs-git-diff--run outside '("status")) :type 'user-error)
        (should-error (codex-emacs-review-resume outside) :type 'user-error)))))

(ert-deftest codex-path-git-diff-pane-check-source-before-opening ()
  (codex-path-test--fixture
    (let ((codex-emacs-view-allowed-roots (list root))
          (escape (expand-file-name "escape.txt" root)))
      (make-symbolic-link other escape)
      (dolist (mode '(codex-emacs-git-diff-mode))
        (with-temp-buffer
          (setq default-directory root)
          (insert "--- a/escape.txt\n+++ b/escape.txt\n@@ -1 +1 @@\n-before\n+outside\n")
          (codex-safe-call mode)
          (goto-char (point-min)) (search-forward "+outside")
          (cl-letf (((symbol-function 'find-file-noselect)
                     (lambda (&rest _) (ert-fail "Opened denied diff source"))))
            (should-error (call-interactively (key-binding (kbd "RET")))
                          :type 'user-error)))))))

(ert-deftest codex-path-symlink-target-must-also-match-filename-alphabet ()
  (codex-path-test--fixture
    (let ((unsafe (expand-file-name "colon:name" root))
          (alias (expand-file-name "safe-alias" root)))
      (with-temp-file unsafe (insert "text\n"))
      (make-symbolic-link unsafe alias)
      (let ((message (error-message-string
                      (should-error (codex-emacs-path-check alias nil)
                                    :type 'user-error))))
        (should (string-match-p "safe-alias" message))
        (should (string-match-p "resolved=" message))))))

(ert-deftest codex-path-git-discovery-cannot-expand-an-allowed-subdirectory ()
  (codex-path-test--fixture
    (let ((default-directory parent))
      (should (= 0 (process-file "git" nil nil nil "init" "--quiet"))))
    (let ((codex-emacs-view-allowed-roots (list root)))
      (should-error (codex-emacs-git-diff--root root) :type 'user-error)
      (should-error (codex-emacs-review--root root) :type 'user-error))))

(defun codex-path-test--request (file &optional root line)
  (base64-encode-string
   (encode-coding-string
    (json-serialize `((file . ,file) (line . ,(or line 1))
                      (initial-root . ,(or root (file-name-directory file)))))
    'utf-8) t))

(ert-deftest codex-path-default-root-is-pinned-after-first-display ()
  (codex-path-test--fixture
    (let ((codex-emacs-view-allowed-roots 'auto))
      (should-error (codex-emacs-path-check file nil) :type 'user-error)
      (save-window-excursion
        (cl-letf (((symbol-function 'codex-emacs-view--frame) (lambda (&optional _) (selected-frame)))
                  ((symbol-function 'codex-emacs-view--existing-frame) #'selected-frame))
          (codex-emacs-view-open (codex-path-test--request file))
          (should (equal (codex-emacs-path--roots) (list root)))
          (should (eq codex-emacs-view-allowed-roots 'auto))
          (codex-emacs-view-open (codex-path-test--request file))
          (with-temp-buffer
            (setq default-directory outside)
            ;; A fresh directory hint cannot widen the remembered root.
            (should-error (codex-emacs-view-open (codex-path-test--request other outside))
                          :type 'user-error))
          (should-not (find-buffer-visiting other))
          (should (equal (codex-emacs-path--roots) (list root))))))))

(ert-deftest codex-path-failed-first-display-does-not-establish-root ()
  (codex-path-test--fixture
    (let ((codex-emacs-view-allowed-roots 'auto))
      (should-error (codex-emacs-view-open (codex-path-test--request file root 0)))
      (should-not codex-emacs-path--initial-root)
      (cl-letf (((symbol-function 'codex-emacs-view--frame) (lambda (&optional _) (error "No GUI"))))
        (should-error (codex-emacs-view-open (codex-path-test--request file))))
      (should-not codex-emacs-path--initial-root)
      (should-not codex-emacs-path--pending-root)
      (save-window-excursion
        (cl-letf (((symbol-function 'codex-emacs-view--frame) (lambda (&optional _) (selected-frame)))
                  ((symbol-function 'codex-emacs-view--existing-frame) #'selected-frame))
          (codex-emacs-view-open (codex-path-test--request other))
          (should (equal (codex-emacs-path--roots) (list outside))))))))

(ert-deftest codex-path-first-symlink-cannot-choose-its-target-directory ()
  (codex-path-test--fixture
    (let ((codex-emacs-view-allowed-roots 'auto))
      ;; This is the launcher's canonical file plus original containing directory.
      (should-error (codex-emacs-view-open (codex-path-test--request other root)) :type 'user-error)
      (should-not codex-emacs-path--initial-root)
      (should-not (find-buffer-visiting other)))))

(ert-deftest codex-path-first-git-diff-establishes-only-requested-directory ()
  (codex-path-test--fixture
    (let ((default-directory root)
          (codex-emacs-view-allowed-roots 'auto))
      (should (= 0 (process-file "git" nil nil nil "init" "--quiet")))
      (save-window-excursion
        (cl-letf (((symbol-function 'codex-emacs-view--frame) (lambda (&optional _) (selected-frame)))
                  ((symbol-function 'codex-emacs-view--existing-frame) #'selected-frame))
          (codex-emacs-git-diff-show
           (base64-encode-string (json-serialize `((root . ,root) (staged . :false))) t))))
      (should (equal (codex-emacs-path--roots) (list root)))
      (should-error (codex-emacs-path-check other nil) :type 'user-error))))

(ert-deftest codex-path-managing-roots-updates-global-policy-and-empty-blocks ()
  (codex-path-test--fixture
    (let ((codex-emacs-view-allowed-roots 'auto)
          (codex-emacs-path--initial-root root))
      (codex-emacs-roots-add outside)
      (should (equal (codex-emacs-path-check other nil) other))
      (codex-emacs-roots-add outside)
      (should (= (length (codex-emacs-path--roots)) 2))
      (let ((before (copy-sequence (codex-emacs-path--roots))))
        (should-error (codex-emacs-roots-add "/ssh:host:/file") :type 'user-error)
        (should (equal before (codex-emacs-path--roots))))
      (with-temp-buffer
        (setq-local codex-emacs-view-allowed-roots '("/"))
        (codex-emacs-roots-replace root)
        (should (equal (codex-emacs-path--roots) (list root)))
        (should-error (codex-emacs-path-check other nil) :type 'user-error))
      (codex-emacs-roots-remove root)
      (should-not codex-emacs-view-allowed-roots)
      (should-error (codex-emacs-view-open (codex-path-test--request other)) :type 'user-error)
      (should-error (codex-emacs-path-check file nil) :type 'user-error)
      (codex-emacs-roots-replace outside)
      (should (equal (codex-emacs-path-check other nil) other)))))

(ert-deftest codex-path-manager-can-remove-a-deleted-root-and-repair-invalid-settings ()
  (codex-path-test--fixture
    (let ((codex-emacs-view-allowed-roots (list root outside)))
      (delete-file other)
      (delete-directory outside)
      (codex-emacs-roots-remove outside)
      (should (equal (codex-emacs-path-check file nil) file))
      (setq codex-emacs-view-allowed-roots '("/missing-policy-directory"))
      (codex-emacs-roots-replace root)
      (should (equal (codex-emacs-path-check file nil) file)))))

;;; codex-emacs-path-test.el ends here
