;;; codex-emacs-request.el --- Shared launcher request decoding -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Code:
(require 'json)

(defun codex-emacs-request-decode (encoded &optional action)
  "Decode bounded base64 JSON ENCODED, optionally requiring ACTION.
Return an alist with symbol keys, JSON null as nil and false as :false.
Keep nested objects as hash tables so an empty object differs from null."
  (unless (and (stringp encoded) (< (length encoded) 131072))
    (error "Invalid request size"))
  (let ((object (json-parse-string
                 (decode-coding-string (base64-decode-string encoded) 'utf-8)
                 :object-type 'hash-table :null-object nil :false-object :false))
        data)
    (unless (hash-table-p object)
      (error "Expected a JSON request object"))
    (maphash (lambda (key value) (push (cons (intern key) value) data)) object)
    (when (and action (not (equal (alist-get 'action data) action)))
      (error "Expected %s action" action))
    data))

(defun codex-emacs-request-boolean (data key &optional required)
  "Read KEY in decoded DATA as a JSON boolean, returning t or nil.
Only t and :false are JSON booleans.  Unless REQUIRED is non-nil,
also accept an omitted or JSON-null value as nil."
  (let ((value (alist-get key data)))
    (unless (or (memq value '(t :false))
                (and (not required) (null value)))
      (error "Expected a boolean %s option" key))
    (eq value t)))

(provide 'codex-emacs-request)
;;; codex-emacs-request.el ends here
