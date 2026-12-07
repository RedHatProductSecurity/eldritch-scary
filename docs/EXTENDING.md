# Extending Eldritch Scary

The public package is `eldritch-scary.el`. Its command and setting aliases keep
the implementation under the original `eldritch-horror` and `codex-*` names.
Existing configurations using those names continue to work. Prefer the public
names for new user configuration. Internal names are not a stable extension API.

- `eldritch-horror.el`: attachment, interactive scope, and integration reload.
- `eldritch-horror-vterm.el`: terminal admission, completion replies, and routing.
- `eldritch-horror-commands.el`: data validation and scoped pane operations.
- `codex-code.el`: CLI lifecycle and interactive commands.
- `codex-emacs-*` and `codex-safe-navigation.el`: display, path, and Git checks.
- `codex-git-review.el`: VC Directory and Ediff coordination.
- `test/`: ERT tests, including shell → PTY → vterm → Lisp delivery.

Loading libraries must not start a terminal, install packages, set a theme or
font, or claim global keys. Public settings share the underlying launcher
variables; public keybindings preserve legacy keymaps separately.

A different terminal provider must capture its trusted origin and validate its
transport before invoking shared operations. Never accept origin, scope, a
callback, or Lisp expressions from request data. Recheck attachment identity,
current roots, and pane ownership when deferred work executes. Empty scope
denies all paths. Root management remains an interactive user operation.

The native vterm interface and its `ELDRITCH_VTERM_*` routing variables keep
their existing names. It is an editor channel with access checks, not process
isolation. See the README for its supported commands and boundaries.
