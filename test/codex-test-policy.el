;;; codex-test-policy.el --- Isolated roots for integration fixtures -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'ert)
(require 'codex-emacs-path)

(defmacro codex-test-deftest (name arguments &rest body)
  "Define test NAME with explicit permission for its temporary fixtures.
ARGUMENTS and BODY have the same meaning as in `ert-deftest'.  Tests of
automatic initialization override these bindings within their own fixture."
  (declare (indent 2))
  `(ert-deftest ,name ,arguments
     (let ((codex-emacs-view-allowed-roots (list temporary-file-directory))
           (codex-emacs-path--initial-root nil)
           (codex-emacs-path--pending-root nil))
       ,@body)))

(provide 'codex-test-policy)
;;; codex-test-policy.el ends here
