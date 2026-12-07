# eldritch-scary

An Emacs/vterm home for agent CLIs, with a small, scoped editor API. The model
and provider belong to the CLI. The package needs Emacs 29.1+, vterm, and Git/diff
for review. Editor requests use vterm’s native OSC command transport.

Eldritch Scary provides terminal launch, file display, highlighting, pane layout,
and guarded VC/Ediff review. It is installed from a source checkout and is not
yet a published MELPA package. The terminal API exposes the scoped operations
listed below.

## Install and launch

Install Emacs 29.1 or later with dynamic module support, Git, diff, Bash, and
[vterm](https://github.com/akermu/emacs-libvterm). Building vterm from source
requires a C compiler, CMake, and libvterm development files; follow vterm's
installation instructions for your platform. Install and authenticate your
chosen agent CLI separately.

Clone this repository into a directory of your choice. Add the following to
your Emacs init file, replacing the checkout path:

```elisp
(add-to-list 'load-path "/path/to/eldritch-scary")
(require 'eldritch-scary)
(global-set-key (kbd "C-c a") eldritch-scary-command-map)

;; Optional: show pane IDs in graphical mode lines.
;; (eldritch-scary-pane-id-mode 1)
```

`C-c a s` chooses a directory and launches the configured CLI in vterm. Configure
`eldritch-scary-cli-command` and `eldritch-scary-cli-arguments` for another CLI; the
launcher sets the working directory without adding provider-specific flags.
The default remains `codex` with `--no-alt-screen`. CLI prompt/context commands
are retained; provider-specific terminal redraw conveniences remain optional.

If an already-running chat inherited stale routing values, reload the integration
with `M-x eldritch-scary-reload`, then run
`M-x eldritch-scary-copy-handoff` (or `C-c a j`). Choose the attached
session if prompted, then paste the copied path into the chat. Use that path on
helper requests, for example:

```bash
eldritch-request --config /tmp/eldritch-replies-XXXXXX/eldritch-routing.conf status --ascii
```

The handoff contains only that vterm's routing values. It is stored with the
session's private reply files and disappears when the vterm is detached or
killed. It does not change the running CLI's environment.

`M-x eldritch-scary-attach` attaches an existing vterm without restarting it.
The initial scope is its chosen project directory. `C-c a p` chooses a session,
then offers **s** show, **a** add, **r** remove, and **R** replace. Scope changes
apply immediately, including to pending requests. An empty scope denies every
path. Scope lasts for the attachment; disabling and reattaching starts fresh.

`M-x eldritch-scary-reload` reloads the saved launcher, vterm adapter, and shared
integration code while preserving running terminals and their scope. It refuses
unsaved edits to those integration files. To make the command available in an
already-running Emacs for the first time, use `M-x load-file` on
`/path/to/eldritch-scary/eldritch-scary.el`. Reloading does not refresh an existing
CLI's environment; new routing variables require a fresh CLI session.

## Native terminal API

Use the checked shell helper; every request is a fixed command plus data.
There is no Python launcher, generated Lisp, or `emacsclient --eval` step.

```bash
eldritch-request file /project/src/main.py 20 35
eldritch-request split right /project/tests/test_main.py
eldritch-request split below /project/README.md
eldritch-request frame /project/a.txt /project/b.txt /project/c.txt /project/d.txt
eldritch-request status
eldritch-request status --ascii
```

`frame` opens the files left to right in one new frame with equal columns.
Use `--layout rows` to stack them. It checks all paths first and removes the new
frame if the layout cannot fit. `split` creates a new pane next to the last
preview from this terminal, or next to the terminal if no preview exists.

| Command | Options / behavior |
| --- | --- |
| `file PATH [LINE [END]]` | Opens beside the terminal; an inclusive range highlights and centers. Alternative: `--lines START:END`, optionally `--center`. |
| `split right\|below PATH` | Same file/range options; creates a new pane relative to the last preview. |
| `frame FILE...` | 1–16 files, `--layout columns\|rows`; preserves the existing frame. |
| `diff DIRECTORY [staged\|unstaged]` | Saved tracked changes; defaults to unstaged. |
| `status [--ascii]` | JSON pane metadata/IDs or an ASCII layout tree for this terminal's panes. No buffer contents. |
| `refresh PATH` | Refreshes an open clean buffer; refuses unsaved edits without a prompt. |
| `clear [PATH]` | Clears one file's highlight, or highlights in this session's panes. Also accepts `--pane ID`. |
| `review DIRECTORY` | Resumes this session's remembered review for the project. |
| `me [--pane ID]` | Shows the originating terminal in one of its own panes. |
| `redraw [--pane ID]` | Redraws the originating terminal without sending keystrokes. |
| `balance [--pane ID]` | Balances a frame only when all its panes belong to this session. |
| `request JSON_FILE\|-` | Reads a declarative file/diff request from a file or stdin. |
| `doctor` | Checks routing without sourcing the helper or sending a request. |

File and diff commands accept `--display buffer|right|below|frame|review`,
`--pane ID`, `--new-pane`, and `--focus`. File views also accept
`--with-git-diff` and `--staged`. Pane IDs come from `status`; they are accepted
only for the originating terminal and its own previews, with buffer/right/below
layouts. If the user switches a preview to another buffer, it ceases to be a
request target. The originating terminal cannot be replaced by a file/diff.
Focus stays with the user unless `--focus` is explicit. Active selections and
unsaved source text are retained by the shared display functions.

`--display review` remembers a project view independently for each terminal.
`review DIRECTORY` restores that view; it refuses to repurpose user panes.
The old `--watch` option remains unsupported; guarded `refresh` is explicit.
Starting an Emacs server is outside this native vterm interface.

Declarative requests use the same validation as commands, for example:

```json
{"action":"file","file":"src/main.py","lines":[20,35],"center":true,"display":"right"}
```

`action` is `file` (default) or `git-diff` with `root` instead of `file`.
Optional fields correspond to `line` or `lines`, `pane`, `display`, `center`,
`focus`, `new-pane`, `git-diff`, `staged`, and `json`. Unknown fields and invalid
types are rejected. Relative file paths resolve against the fixed launch
folder, including paths in JSON. No field can provide Lisp or a callback.

### Routing and completion

The launcher exports `ELDRITCH_VTERM_SHELL`, `ELDRITCH_VTERM_TTY`,
`ELDRITCH_VTERM_INSTANCE`, and `ELDRITCH_VTERM_REPLY_DIR`. The instance value is
empty for native Emacs. The helper enters the originating Flatpak namespace when
needed, sources vterm's installed shell helper, and writes the OSC request plus
a redraw newline to that terminal. Never substitute an identically named host
PTY, hardcode these values globally, or inject setup into a running agent's
composer. Custom launchers export these values after attaching vterm and before
starting the CLI. Reloading cannot update a running CLI's environment.

The helper waits for completion by default. Emacs publishes its response in a
private directory created by the attachment. A request supplies only a random
response token; it cannot choose a response path. The helper prints the response
and removes it. Errors return nonzero. File views and status return JSON; use
`--json` to also get JSON for commands whose normal result is text.

`--async` sends without waiting; success then means delivery only. A 10-second
completion timeout does not prove failure: check Emacs Messages before retrying.
For a routing check, use `eldritch-request doctor`, or
`eldritch-request --config HANDOFF doctor` for an existing chat. It does not
confirm attachment, window visibility, or path scope. An older running CLI
without completion routing can use `--async`; a fresh launch supplies all four
variables.

For an interactive shell whose stdout goes directly to its originating vterm,
the underlying mechanism is still:

```bash
source "$ELDRITCH_VTERM_SHELL"
vterm_cmd eldritch file src/main.py 20 35
```

Prefer `eldritch-request` from tool shells so routing, redraw, and completion are
handled consistently. Requests have 1–64 string arguments totaling at most
65536 bytes, paths at most 4096 characters, and positive decimal line numbers
up to 2147483647. Only one deferred request may be pending per session. Origin,
attachment identity, current scope, and pane ownership are checked in Emacs.
Remote paths and symlink escapes are rejected; hidden, dedicated, or side-window
terminals cannot open previews.

The adapter replaces the buffer-local vterm allowlist with the single `eldritch`
dispatcher and disables OSC 52 clipboard writes. Disabling the adapter restores
the previous policy and removes its response directory. The API exposes no
arbitrary Lisp, terminal input, save/discard operation, or root mutation. A
user-copied per-vterm handoff lets the helper route to that selected attached
vterm; the Emacs dispatcher still checks its fixed scope and pane ownership.
The routing values are hints, not credentials.

## Review and everyday keys

| Key | Action |
| --- | --- |
| C-c a s / m | Start/show a CLI / show an existing terminal |
| C-c a d | Open/reuse the Git review frame |
| C-c a p | Manage the selected session's scope |
| C-c a j | Copy the selected session's routing handoff |
| C-c a g | Interactive guarded file refresh |
| C-c a h / c | Visit / clear this buffer's highlight |
| C-c a w | Copy selected terminal text, preserving prefixes and indentation |
| C-c a W | Copy selected terminal text minus its two-character line margin |
| C-c a l | Resynchronize/redraw terminal |
| C-c a V / H | Balance pane heights / widths |
| C-c a ? | Command menu |

In the review list: `n`/`p` move, `=` previews, `N`/`P` move and preview,
`RET` visits source, `t` switches staged/unstaged, `g` refreshes, `E` starts
Ediff, and `q` closes the review. Help stays at the bottom. Ediff uses disposable saved-version
snapshots; it does not save or replace source buffers. Parent repositories
report submodule commit changes; review submodule contents separately.

## Boundaries and structure

Session scope limits **terminal-originated requests**, not the user. User-invoked
review/refresh/source-navigation commands retain the existing global path
policy (`M-x eldritch-scary-roots-manage`). Ordinary Emacs editing is unaffected.
Removing scope does not close buffers already shown. These are channel controls,
not an OS sandbox: same-user processes can access files, write other PTYs, or
use an independently enabled Emacs server. File checks are not race-proof
filesystem isolation. Normal user mode hooks still run; file/directory locals
are disabled for guarded opens. Git reads retain timeout/output bounds and
disable configured helpers, hooks, filters and inherited Git redirection.

A different shell provider should capture its own trusted origin and validate
its transport before invoking shared operations. It must not accept origin or
scope as request data. No provider framework or additional protocol is needed.

Loading the package does not install dependencies, launch an agent, select a
theme or font, or bind global keys. You can enable `eldritch-scary-mode` locally
instead of setting the global prefix.

Put the checkout on the tool shell's PATH, or use its absolute helper path:

```sh
export PATH="/path/to/eldritch-scary:$PATH"
eldritch-request --help
```

The default CLI's `/review` and `/status` shortcuts and optional transcript
repaint are Codex-specific. When configuring another CLI, set both its executable
and arguments; the scoped editor API does not depend on those shortcuts.

## Development and license

Run the checks with vterm already installed:

```sh
make check
```

`make test` runs ERT, `make compile` byte-compiles in a temporary directory and
rejects warnings, and `make shellcheck` checks the Bash helper. `LOAD_PATH` can
supply extra `-L` flags for a system-installed vterm.

Without Make, run ERT directly:

```sh
emacs --batch -Q --eval "(progn (require 'package) (package-initialize))" \
  -L . -L test -l test/run.el
```

The collaboration skill is [skills/eldritch-emacs/SKILL.md](skills/eldritch-emacs/SKILL.md).
It includes portable workflow guidance and lessons from development. To use it
with Codex, copy its directory into your configured skills directory; for other
agents, follow their skill-loading mechanism. The proposed repository working
agreements are in [docs/AGENTS.proposed.md](docs/AGENTS.proposed.md).

See [CONTRIBUTING.md](CONTRIBUTING.md) for checks and
[docs/EXTENDING.md](docs/EXTENDING.md) for internal module names and extension
boundaries. Substantial portions were developed with AI assistance; see
[AI-DEVELOPMENT.md](AI-DEVELOPMENT.md). This project is licensed under
**GPL-3.0-or-later**; see [COPYING](COPYING).
