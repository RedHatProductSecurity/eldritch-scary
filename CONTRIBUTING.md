# Contributing

Keep changes focused and preserve existing configurations and unsaved editor
work. Discuss large API changes before implementing them. Public commands use
`eldritch-scary-`; see [the extension guide](docs/EXTENDING.md) for internal names.

Install Emacs 29.1+, vterm with its native module, Git, diff, Bash, Make, and
ShellCheck. Run `make check` from the checkout. Set `EMACS` to an alternate
Emacs command and `LOAD_PATH` to extra `-L` flags when needed. Tests use temporary
repositories and real PTYs; do not run them inside a live user's editor.

Regression tests should reproduce observable failures and protect meaningful
behavior: scope checks, focus, selections, unsaved text, response metadata, and
Git index preservation. Small documentation changes need no new tests.

For editor changes, batch checks do not establish graphical behavior. Check the
affected interaction in a disposable GUI session and report anything not
verified. Never repurpose an unrelated editor session to complete a live check.

Describe the problem, resulting behavior, relevant tradeoffs, and validation in
each pull request. Disclose substantial AI assistance. Tests written by the
same assistant are regression coverage, not independent review. Contributions
are provided under GPL-3.0-or-later; preserve existing attribution and notices.

Commit changes only when authorized by the user. Keep independent fixes in
separate commits. Pushing, publishing, or tagging needs separate authorization.
