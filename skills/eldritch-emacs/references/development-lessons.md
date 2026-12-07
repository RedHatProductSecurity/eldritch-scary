# Development lessons

These are distilled project decisions and diagnosed failures, not copied
personal logs. Recheck the current implementation before treating a historical
failure as an open bug.

- Keep the integration focused on agent terminals and scoped editor operations.
  Themes, fonts, Python IDE setup, authentication, and model choice belong to
  the user's editor configuration or CLI. Loading must not start an agent or
  claim global keybindings.
- Reusing the installed vterm OSC helper avoids a second transport and arbitrary
  Lisp execution. Capture origin before deferral and recheck generation, roots,
  and ownership at execution time. Only one request may be pending per session.
- Routing descriptors identify a terminal; they do not grant broader scope.
  Do not put routing values in shell startup files or infer identity from a
  project path, application name, or active-instance list.
- A Git diff once appeared and then reported an unbound `window` variable.
  Its JSON completion code sat outside the lexical binding of the destination
  window. Test the response pane and frame as well as display side effects;
  a parenthesis-balance check cannot detect this class of error.
- Completion failure after display can prevent ownership bookkeeping and make
  the resulting panes look repurposed. Inspect current metadata before retrying;
  do not automatically reclaim or close the user's panes.
- Emacs changed the internal `vc-git--call` signature to include an input-file
  argument. A wrapper that assumed the old signature passed a buffer descriptor
  as a Git command. Cover supported signatures and retain bounded Git reads.
- Reload must include shared dependencies and check all relevant unsaved source
  buffers before loading anything. Reloading only the adapter leaves fixed code
  inactive. Existing CLI environment variables remain unchanged in either case.
- Git review uses saved HEAD/index/disk snapshots, never silently saved buffer
  contents. Preserve the index, disable configured helpers and filters, bound
  output/time, and treat submodule content as a separate review.
- An unrelated Python language-server failure came from a launcher using a
  newer Python than its installed packages. Diagnose the actual executable,
  interpreter, and stderr before changing editor integration. Virtual-environment
  activation can affect all Emacs buffers; it is outside this package's scope.
- Preserve focus, active selections, and unsaved text. Tests of real shell/PTY
  delivery add confidence beyond mocked dispatch; batch tests still do not
  establish GUI behavior or independent review.
