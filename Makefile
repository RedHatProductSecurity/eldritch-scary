EMACS ?= emacs
LOAD_PATH ?=
BATCH = $(EMACS) --batch -Q --eval "(progn (require 'package) (package-initialize))" $(LOAD_PATH) -L . -L test

.PHONY: check test compile shellcheck

check: test compile shellcheck

test:
	$(BATCH) -l test/run.el

compile:
	$(BATCH) -l test/byte-compile-check.el

shellcheck:
	bash -n eldritch-request
	shellcheck eldritch-request
