;;; byte-compile-check.el --- Compile package sources in isolation -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'bytecomp)

(let* ((root (expand-file-name ".." (file-name-directory load-file-name)))
       (directory (make-temp-file "eldritch-compile-" t))
       (load-path (cons directory load-path))
       (byte-compile-error-on-warn t))
  (unwind-protect
      (progn
        (dolist (source (directory-files root t "\\.el\\'"))
          (copy-file source (expand-file-name (file-name-nondirectory source) directory)))
        (dolist (source (directory-files directory t "\\.el\\'"))
          (unless (byte-compile-file source)
            (error "Byte compilation failed: %s" (file-name-nondirectory source)))))
    (delete-directory directory t)))

;;; byte-compile-check.el ends here
