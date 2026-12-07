;;; codex-git-review-test.el --- Review integration tests -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'ert)
(require 'codex-git-review)

(defun review-test-git (root &rest args)
  (let ((default-directory root))
    (with-temp-buffer
      (unless (zerop (apply #'process-file "git" nil t nil args))
        (error "Git fixture: %s" (buffer-string)))
      (buffer-string))))

(defun review-test-write (root file text)
  (with-temp-file (expand-file-name file root) (insert text)))

(defmacro review-test-repo (&rest body)
  (declare (indent 0))
  `(let* ((root (file-name-as-directory (make-temp-file "review-test-" t)))
          (codex-emacs-view-allowed-roots (list root))
          (codex-git-review--sessions (make-hash-table :test #'equal)))
     (unwind-protect
         (progn
           (review-test-git root "init" "-q")
           (review-test-git root "config" "user.email" "test@example.invalid")
           (review-test-git root "config" "user.name" "Review Test")
           ,@body)
       (dolist (buffer (buffer-list))
         (when (with-current-buffer buffer (equal default-directory root))
           (with-current-buffer buffer (set-buffer-modified-p nil))
           (kill-buffer buffer)))
       (delete-directory root t))))

(ert-deftest review-versions-distinguish-head-index-disk-and-unsaved ()
  (review-test-repo
    (review-test-write root "source file.txt" "head\n")
    (review-test-git root "add" ".")
    (review-test-git root "commit" "-qm" "baseline")
    (review-test-write root "source file.txt" "index\n")
    (review-test-git root "add" ".")
    (review-test-write root "source file.txt" "disk\n")
    (let* ((file (expand-file-name "source file.txt" root))
           (source (find-file-noselect file))
           (index-before (with-temp-buffer
                           (insert-file-contents-literally (expand-file-name ".git/index" root))
                           (buffer-string))))
      (with-current-buffer source (erase-buffer) (insert "unsaved\n"))
      (should (equal (codex-git-review--versions root "source file.txt" nil)
                     '("index\n" . "disk\n")))
      (should (equal (codex-git-review--versions root "source file.txt" t)
                     '("head\n" . "index\n")))
      (should (equal (with-current-buffer source (buffer-string)) "unsaved\n"))
      (should (with-current-buffer source (buffer-modified-p)))
      (should (equal index-before (with-temp-buffer
                                   (insert-file-contents-literally (expand-file-name ".git/index" root))
                                   (buffer-string)))))))

(ert-deftest review-additions-deletions-and-unborn-head ()
  (review-test-repo
    (review-test-write root "new.txt" "new\n")
    (review-test-git root "add" ".")
    (should (equal (codex-git-review--versions root "new.txt" t) '("" . "new\n")))
    (review-test-git root "commit" "-qm" "baseline")
    (delete-file (expand-file-name "new.txt" root))
    (should (equal (codex-git-review--versions root "new.txt" nil) '("new\n" . "")))
    (review-test-git root "add" "-u")
    (should (equal (codex-git-review--versions root "new.txt" t) '("new\n" . "")))
    (let ((buffer (codex-emacs-git-diff--buffer root t (expand-file-name "new.txt" root))))
      (should (with-current-buffer buffer (string-match-p "-new" (buffer-string)))))))

(ert-deftest review-rejects-untracked-binary-and-symlink-snapshots ()
  (review-test-repo
    (review-test-write root "file.txt" "tracked\n")
    (review-test-write root "untracked.txt" "untracked\n")
    (review-test-git root "add" "file.txt")
    (should-error (codex-git-review--versions root "untracked.txt" nil) :type 'user-error)
    (review-test-write root "file.txt" "binary\0data")
    (should-error (codex-git-review--versions root "file.txt" nil) :type 'user-error)
    (delete-file (expand-file-name "file.txt" root))
    (make-symbolic-link "untracked.txt" (expand-file-name "file.txt" root))
    (should-error (codex-git-review--versions root "file.txt" nil) :type 'user-error)))

(ert-deftest review-path-policy-still-applies ()
  (review-test-repo
    (should-error (codex-git-review--path root "../escape.txt") :type 'user-error)
    (let ((codex-emacs-view-allowed-roots nil))
      (should-error (codex-git-review--path root "file.txt") :type 'user-error))))

(ert-deftest review-rejects-conflicted-index ()
  (review-test-repo
    (review-test-write root "file.txt" "base\n")
    (review-test-git root "add" ".")
    (review-test-git root "commit" "-qm" "baseline")
    (let ((oid (string-trim (review-test-git root "rev-parse" "HEAD:file.txt"))))
      (with-temp-buffer
        (insert (format "0 %040d\tfile.txt\n100644 %s 1\tfile.txt\n100644 %s 2\tfile.txt\n100644 %s 3\tfile.txt\n"
                        0 oid oid oid))
        (let ((default-directory root))
          (should (zerop (call-process-region (point-min) (point-max) "git" nil nil nil "update-index" "--index-info")))))
      (should-error (codex-git-review--versions root "file.txt" nil) :type 'user-error))))

(ert-deftest review-header-reader-handles-both-vc-call-signatures ()
  (dolist (with-infile '(nil t))
    (with-temp-buffer
      (let ((codex-git-review--initializing t)
            (root default-directory)
            calls)
        (cl-letf (((symbol-function 'vc-git--call)
                   (if with-infile
                       (lambda (_infile _buffer _command &rest _) (ert-fail "Unbounded Git call"))
                     (lambda (_buffer _command &rest _) (ert-fail "Unbounded Git call"))))
                  ((symbol-function 'codex-emacs-git-diff--run)
                   (lambda (directory arguments mode)
                     (should (equal directory root))
                     (should (eq mode 'status))
                     (push arguments calls)
                     '(0 . "main\n"))))
          (should
           (= 0 (codex-git-review--safe-refresh
                 (lambda ()
                   (apply #'vc-git--call
                          (append (when with-infile '(nil))
                                  '(t "symbolic-ref" "HEAD")))))))
          (should (equal calls '(("symbolic-ref" "HEAD"))))
          (should (equal (buffer-string) "main\n")))))))

(ert-deftest review-real-vc-list-preview-navigation-refresh-and-focus ()
  (review-test-repo
    (review-test-write root "a.txt" "old a\n")
    (review-test-write root "b.txt" "old b\n")
    (review-test-git root "add" ".")
    (review-test-git root "commit" "-qm" "baseline")
    (review-test-write root "a.txt" "new a\n")
    (review-test-write root "b.txt" "new b\n")
    (save-window-excursion
      (let ((owner (vc-dir-prepare-status-buffer "*Review test files*" root 'Git t))
            (origin (selected-window))
            (diff-window (split-window-below)))
        (with-current-buffer owner
          (let ((codex-git-review--initializing t))
            (cl-progv '(use-vc-backend) '(Git) (codex-safe-call #'vc-dir-mode)))
          (setq codex-git-review--root root
                codex-git-review--list-window origin
                codex-git-review--diff-window diff-window)
          (set-window-buffer origin owner)
          (set-window-parameter diff-window 'codex-git-review-owner owner)
          (codex-git-review-mode 1)
          (should (codex-git-review--goto-file "a.txt"))
          (codex-git-review-preview)
          (should (eq (selected-window) origin))
          (should (string-match-p "+new a" (with-current-buffer (window-buffer diff-window) (buffer-string))))
          (codex-git-review-next)
          (should (equal codex-git-review--selected-file "b.txt"))
          (should (eq (selected-window) origin))
          (review-test-write root "b.txt" "refreshed b\n")
          (codex-git-review-refresh)
          (should (equal codex-git-review--selected-file "b.txt"))
          (should (string-match-p "+refreshed b" (with-current-buffer (window-buffer diff-window) (buffer-string))))
          (with-current-buffer (window-buffer diff-window) (codex-git-review-toggle))
          (should codex-git-review--staged)
          (should (string-match-p "No tracked changes" (with-current-buffer (window-buffer diff-window) (buffer-string))))
          (should (eq (lookup-key codex-git-review-mode-map (kbd "N")) #'codex-git-review-next))
          (should-not (lookup-key codex-git-review-mode-map (kbd "n"))))))))

(ert-deftest review-ediff-snapshots-and-cleanup-do-not-touch-source ()
  (review-test-repo
    (review-test-write root "a.txt" "old\n")
    (review-test-git root "add" ".")
    (review-test-write root "a.txt" "new\n")
    (let ((owner (generate-new-buffer " *review owner*"))
          snapshots cleanup)
      (unwind-protect
          (with-current-buffer owner
            (setq codex-git-review--root root codex-git-review--selected-file "a.txt")
            (cl-letf (((symbol-function 'codex-git-review--file) (lambda () "a.txt"))
                      ((symbol-function 'ediff-buffers)
                       (lambda (a b hooks &rest _)
                         (setq snapshots (list a b))
                         (should (equal (with-current-buffer a (buffer-string)) "old\n"))
                         (should (equal (with-current-buffer b (buffer-string)) "new\n"))
                         (should (with-current-buffer a buffer-read-only))
                         (with-temp-buffer
                           (use-local-map (make-sparse-keymap))
                           (mapc #'funcall hooks)
                           (setq cleanup (remove t ediff-after-quit-hook-internal))))))
              (codex-git-review-ediff))
            (mapc #'funcall cleanup)
            (should-not (cl-some #'buffer-live-p snapshots)))
        (kill-buffer owner)))))

(ert-deftest review-utf8-snapshots-match ()
  (review-test-repo
    (review-test-write root "words.txt" "café\n")
    (review-test-git root "add" ".")
    (should (equal (codex-git-review--versions root "words.txt" nil) '("café\n" . "café\n")))))

(ert-deftest review-real-ediff-restores-layout-and-cleans-snapshots ()
  (review-test-repo
    (review-test-write root "a.txt" "old\n")
    (review-test-git root "add" ".")
    (review-test-write root "a.txt" "new\n")
    (save-window-excursion
      (let ((owner (generate-new-buffer " *review real ediff*"))
            (preview (generate-new-buffer " *review real preview*"))
            (origin (selected-window)) control snapshots)
        (unwind-protect
            (progn
              (set-window-buffer origin owner)
              (with-current-buffer owner
                (setq codex-git-review--root root codex-git-review--selected-file "a.txt"
                      codex-git-review--list-window origin
                      codex-git-review--diff-window (split-window-below))
                (set-window-buffer codex-git-review--diff-window preview)
                (cl-letf (((symbol-function 'codex-git-review--file) (lambda () "a.txt")))
                  (codex-git-review-ediff)))
              (setq control (cl-find-if
                             (lambda (buffer)
                               (eq (buffer-local-value 'major-mode buffer) 'ediff-mode))
                             (buffer-list)))
              (should (buffer-live-p control))
              (with-current-buffer control
                (setq snapshots (list ediff-buffer-A ediff-buffer-B))
                (should (= ediff-number-of-differences 1))
                (should (eq (command-remapping 'ediff-inferior-compare-regions)
                            #'codex-git-review-ediff-regions))
                (ediff-really-quit nil))
              (should (eq (window-buffer origin) owner))
              (with-current-buffer owner
                (should (window-live-p codex-git-review--list-window))
                (should (window-live-p codex-git-review--diff-window))
                (should (eq (window-buffer codex-git-review--diff-window) preview))
                (codex-git-review--display preview))
              (should-not (cl-some #'buffer-live-p snapshots)))
          (when (buffer-live-p owner) (kill-buffer owner))
          (when (buffer-live-p preview) (kill-buffer preview)))))))

(ert-deftest review-rename-scope-agrees-with-unified-file-diff ()
  (review-test-repo
    (review-test-write root "old.txt" "text\n")
    (review-test-git root "add" ".")
    (review-test-git root "commit" "-qm" "baseline")
    (review-test-git root "mv" "old.txt" "new.txt")
    (should (equal (codex-git-review--versions root "new.txt" t) '("" . "text\n")))
    (should (string-match-p "new file mode" (codex-emacs-git-diff--contents root t "new.txt")))
    (should (equal (codex-git-review--versions root "old.txt" t) '("text\n" . "")))))

(ert-deftest review-git-reader-drains-output-after-child-exits ()
  (review-test-repo
    (let (output delivered)
      (cl-letf (((symbol-function 'make-process)
                 (lambda (&rest args) (setq output (plist-get args :buffer)) 'finished-child))
                ((symbol-function 'process-live-p) (lambda (_) nil))
                ((symbol-function 'process-get) (lambda (&rest _) nil))
                ((symbol-function 'process-exit-status) (lambda (_) 0))
                ((symbol-function 'accept-process-output)
                 (lambda (&rest _)
                   (unless delivered
                     (setq delivered t)
                     (with-current-buffer output (insert "pending output\n"))
                     t))))
        (should (equal (codex-emacs-git-diff--run root '("status")) "pending output\n"))))))

(ert-deftest review-ediff-region-picker-cancellation-keeps-parent-alive ()
  (save-window-excursion
    (let ((a (generate-new-buffer " *region test A*"))
          (b (generate-new-buffer " *region test B*"))
          (ediff-window-setup-function #'ediff-setup-windows-plain)
          (ediff-keep-variants t)
          control)
      (unwind-protect
          (progn
            (with-current-buffer a (insert "old\n") (set-buffer-modified-p nil))
            (with-current-buffer b (insert "new\n") (set-buffer-modified-p nil))
            (ediff-buffers a b (list (lambda () (setq control (current-buffer)))))
            (with-current-buffer control
              ;; C-g in Emacs's real region picker used to return a dead clone,
              ;; which the parent then described as a killed vital buffer.
              (dotimes (stage 2)
                (let ((calls 0))
                  (cl-letf (((symbol-function 'recursive-edit)
                             (lambda ()
                               (when (= (cl-incf calls) (1+ stage)) (signal 'quit nil)))))
                    (codex-git-review-ediff-regions))))
              (should (buffer-live-p a))
              (should (buffer-live-p b))
              (should (buffer-live-p control))
              (should (equal (with-current-buffer a (buffer-string)) "old\n"))
              (should (equal (with-current-buffer b (buffer-string)) "new\n"))
              (ediff-next-difference)
              (should (= ediff-current-difference 0))
              (ediff-really-quit nil)
              (setq control nil)))
        (when (buffer-live-p control)
          (with-current-buffer control (ediff-really-quit nil)))
        (dolist (buffer (list a b))
          (when (buffer-live-p buffer) (kill-buffer buffer)))))))

;;; codex-git-review-test.el ends here

(ert-deftest review-refresh-does-not-run-helpers-write-index-or-inherit-git-env ()
  (review-test-repo
    (review-test-write root "file.txt" "base\n")
    (review-test-write root ".gitattributes" "*.txt filter=hostile\n")
    (review-test-git root "add" ".")
    (review-test-git root "commit" "-qm" "base")
    (review-test-write root "file.txt" "modified\n")
    (let* ((marker (expand-file-name "executed" root))
           (command (concat "touch " (shell-quote-argument marker)))
           (index (expand-file-name ".git/index" root))
           (before (with-temp-buffer (insert-file-contents-literally index) (buffer-string)))
           (buffer (vc-dir-prepare-status-buffer "*Safe review test*" root 'Git t)))
      (review-test-git root "config" "core.fsmonitor" command)
      (review-test-git root "config" "filter.hostile.clean" command)
      (review-test-git root "config" "filter.hostile.process" command)
      (review-test-git root "config" "filter.hostile.required" "true")
      (let ((process-environment (cons "GIT_INDEX_FILE=/nonexistent/review-index" process-environment)))
        (with-current-buffer buffer
          (let ((codex-git-review--initializing t))
            (cl-progv '(use-vc-backend) '(Git) (codex-safe-call #'vc-dir-mode)))
          (setq-local codex-git-review--root root)
          (codex-git-review-mode 1)
          (vc-dir-refresh)
          (should (codex-git-review--goto-file "file.txt"))
          (should (eq 'edited (vc-dir-fileinfo->state (ewoc-data (ewoc-locate vc-ewoc)))))
          ;; Exercise VC's separate partial-refresh path too.
          (vc-dir-refresh-files '("file.txt"))))
      (should-not (file-exists-p marker))
      (should (equal before (with-temp-buffer (insert-file-contents-literally index) (buffer-string)))))))

(ert-deftest review-porcelain-preserves-rename-unborn-and-conflict-entries ()
  (review-test-repo
    (review-test-write root "old name.txt" "hello\n")
    (review-test-git root "add" ".")
    (let (entries)
      (codex-git-review--status root nil (lambda (result) (setq entries result)))
      (should (eq (cadr (assoc "old name.txt" entries)) 'added))
      (review-test-git root "commit" "-qm" "base")
      (review-test-git root "mv" "old name.txt" "new name.txt")
      (codex-git-review--status root nil (lambda (result) (setq entries result)))
      (should (eq (cadr (assoc "old name.txt" entries)) 'removed))
      (should (eq (cadr (assoc "new name.txt" entries)) 'added))
      (review-test-write root "untracked\nname.txt" "new\n")
      (codex-git-review--status root nil (lambda (result) (setq entries result)))
      (should (eq (cadr (assoc "untracked\nname.txt" entries)) 'unregistered))
      (let ((oid (string-trim (review-test-git root "rev-parse" "HEAD:old name.txt"))))
        (with-temp-buffer
          (insert (format "0 %040d\tnew name.txt\n100644 %s 1\tnew name.txt\n100644 %s 2\tnew name.txt\n100644 %s 3\tnew name.txt\n"
                          0 oid oid oid))
          (let ((default-directory root))
            (should (zerop (call-process-region (point-min) (point-max) "git" nil nil nil "update-index" "--index-info")))))
        (codex-git-review--status root nil (lambda (result) (setq entries result)))
        (should (eq (cadr (assoc "new name.txt" entries)) 'conflict))))))

(ert-deftest review-recreated-deletion-has-one-unregistered-entry ()
  (review-test-repo
    (review-test-write root "file.txt" "base\n")
    (review-test-git root "add" ".")
    (review-test-git root "commit" "-qm" "base")
    (review-test-git root "rm" "--cached" "file.txt")
    (codex-git-review--status
     root nil (lambda (entries)
                (should (= (length entries) 1))
                (should (eq (cadr (assoc "file.txt" entries)) 'unregistered))))))

(ert-deftest review-submodule-commit-changes-do-not-run-nested-content-helpers ()
  (review-test-repo
    (let* ((sub (expand-file-name "sub" root))
           (marker (expand-file-name "nested-helper-ran" root)))
      (make-directory sub)
      (review-test-git sub "init" "-q")
      (review-test-git sub "config" "user.email" "test@example.invalid")
      (review-test-git sub "config" "user.name" "Review Test")
      (review-test-write sub "file.txt" "first\n")
      (review-test-write sub ".gitattributes" "*.txt filter=nested\n")
      (review-test-git sub "add" ".")
      (review-test-git sub "commit" "-qm" "first")
      (let ((oid (string-trim (review-test-git sub "rev-parse" "HEAD"))))
        (review-test-git root "update-index" "--add" "--cacheinfo" (concat "160000," oid ",sub")))
      (review-test-git root "commit" "-qm" "submodule pointer")
      (review-test-write sub "file.txt" "second\n")
      (review-test-git sub "add" ".")
      (review-test-git sub "commit" "-qm" "second")
      (review-test-write sub "file.txt" "dirty\n")
      (review-test-git sub "config" "filter.nested.process"
                       (concat "touch " (shell-quote-argument marker)))
      (review-test-git sub "config" "core.fsmonitor"
                       (concat "touch " (shell-quote-argument marker)))
      (codex-git-review--status
       root nil (lambda (entries) (should (eq (cadr (assoc "sub" entries)) 'edited))))
      (should-not (file-exists-p marker)))))
