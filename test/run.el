;;; run.el --- Native package regression suite -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'ert)
(dolist (file '("eldritch-scary-test" "eldritch-horror-launch-test" "eldritch-horror-test" "eldritch-horror-commands-test" "codex-emacs-path-test"
                "codex-emacs-view-test" "codex-emacs-git-diff-test"
                "codex-git-review-test" "codex-emacs-highlight-test"
                "codex-emacs-refresh-test" "codex-emacs-review-test"
                "codex-emacs-panes-test" "codex-emacs-copy-test" "eldritch-horror-vterm-test"))
  (load file nil t))
(ert-run-tests-batch-and-exit)
