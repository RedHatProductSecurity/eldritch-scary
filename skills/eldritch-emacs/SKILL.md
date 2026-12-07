---
name: eldritch-emacs
description: Collaborate through Eldritch Scary's scoped Emacs/vterm editor API, including previews, guarded refresh, Git review, routing diagnostics, and integration maintenance.
---

# Eldritch Scary collaboration

The user launches an agent with `C-c a s`. Use the checkout's `eldritch-request`
helper, available on PATH or by its known absolute path. Do not assume a home
directory, installation path, theme, CLI provider, or Flatpak installation.

## Editor requests

Use native requests for navigation and layout; do not generate Lisp or use
`emacsclient --eval` for these operations. Send requests sequentially. Examples:

```sh
eldritch-request file /project/src/main.py 40 55
eldritch-request split right /project/tests/test_main.py
eldritch-request status --ascii
eldritch-request refresh /project/src/main.py
eldritch-request diff /project unstaged
```

Preserve keyboard focus, selections, existing panes, and unsaved buffers. Show
the relevant source before an authorized edit when routing is available. Edit
on disk, request guarded refresh, then show the changed range. A highlight is
current buffer text, not a Git patch. Use `C-c a d` for user-requested Git
review and `g` to refresh it. Only target this terminal's own preview panes;
user-repurposed panes must remain untouched.

Session roots are fixed at launch; `C-c a p` lets the user manage them. Empty
scope denies every path. A denial is not permission to widen roots or use a
different server. Scope access does not authorize edits.

## Routing and completion

The launcher supplies `ELDRITCH_VTERM_SHELL`, `ELDRITCH_VTERM_TTY`,
`ELDRITCH_VTERM_INSTANCE`, and `ELDRITCH_VTERM_REPLY_DIR`. Native Emacs has an
empty instance value. Flatpak PTYs live in another namespace; never substitute
an identically named host device.

If routing is missing or stale, ask the user to run `C-c a j` or
`M-x eldritch-scary-copy-handoff` in the intended attached session and paste the
copied path. Never guess among active instances. A handoff is per chat and per
request; copying it does not update a running agent's environment. Use the
exact supplied path before the command on every request:

```sh
eldritch-request --config /tmp/eldritch-replies-EXAMPLE/eldritch-routing.conf doctor
eldritch-request --config /tmp/eldritch-replies-EXAMPLE/eldritch-routing.conf status --ascii
```

`doctor` checks routing without sending a request; it does not establish
attachment or visibility. `status` confirms delivery and identifies owned panes.
If a tool sandbox cannot see a Flatpak instance, use an already authorized
execution route if available. Otherwise report the limitation and continue
independent disk work. Never bypass session checks or change routing values.
Detaching or killing a session removes its handoff; request a new one if needed.

Default success confirms Emacs completion. `--async` confirms delivery only.
A timeout may follow a successful display: inspect Emacs Messages before
repeating a layout request. Report the exact command, error, and approximate
time without publishing private routing data or buffer contents.

## Maintenance

Use `M-x eldritch-scary-reload` after saved integration changes. It preserves
terminals and scope and refuses unsaved integration sources. Let the user
resolve those buffers. Reloading cannot update a running CLI's environment.
Do not restart a live conversation to validate a disk change.

Read [development lessons](references/development-lessons.md) when diagnosing
integration regressions. The checkout's README documents command syntax;
`docs/EXTENDING.md` explains legacy implementation names. Validate changes
with `make check` in an isolated batch session. Separate batch results from
graphical observations and state what could not be verified.
