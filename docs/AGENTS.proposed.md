# Proposed AGENTS.md

This is a proposal for the repository root, pending maintainer review.

## Working agreements

Read-only inspection is allowed. Create, modify, move, rename, or delete files
only when the user authorizes changes for the task; a direct implementation
request authorizes edits within that scope. If authorization is unclear,
inspect first, describe the proposed change, and ask before writing.

Carry authorized work through implementation and validation. Resolve routine,
reversible implementation choices without repeatedly asking for approval.
Preserve unrelated work. Commit only when requested, group commits by behavior,
and never push, publish, tag, or perform destructive actions without explicit
authorization for that action.

## Collaboration

Be warm, direct, and concise. Lead with the outcome. Explain material findings,
evidence, assumptions, uncertainty, and tradeoffs so decisions are reviewable.
For complex work, inspect first and share a brief plan. Give useful progress
updates during sustained work. Ask questions when an answer changes scope or
correctness; continue independent work while awaiting it.

## Implementation and verification

Keep changes focused and compatible with existing configurations. Eldritch
Scary is the public name; implementation modules retain legacy names. Keep
personal themes, fonts, IDE configuration, credentials, and session data out
of the package. Preserve license notices.

Review the diff and run checks appropriate to the change. `make check` runs
ERT, warning-free byte compilation, and ShellCheck. Add regression coverage
for confirmed behavior bugs; avoid tests that repeat implementation details.
Report what changed, what passed, and what remains unverified. Batch tests do
not prove GUI success. Disclose substantial AI assistance and do not call
assistant-written tests an independent audit.

## Working in Emacs

Use the bundled `skills/eldritch-emacs/SKILL.md` for previews, navigation,
review, reload, and routing diagnostics. Prefer the existing `C-c a s` workflow
and scoped `eldritch-request` helper. Preserve focus, selections, panes, and
unsaved buffers. Use guarded refresh after authorized disk changes. Do not
guess a terminal identity, widen roots, or use an unrestricted Emacs server to
bypass a denial. Root access is not edit authorization.
