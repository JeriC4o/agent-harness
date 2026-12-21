# Learnings-entry format (canonical template)

> **Switched off.** No entry is written in any project; this page binds only once the AXIOM in [`${CLAUDE_PLUGIN_ROOT}/docs/agents-method.md` § Learning Log](${CLAUDE_PLUGIN_ROOT}/docs/agents-method.md#learning-log) is removed.

Read THIS for the Learning Log entry format — do **not** re-read the log just to recall the shape. Reserve reading the log for its CONTENT (recurrence / escalation audit, dedup check, prior entries), and read it as the union: `ai-docs/learnings.md` **plus** every `ai-docs/learnings/*.md` are one single history.

The authoritative rules live in **${CLAUDE_PLUGIN_ROOT}/docs/agents-method.md § Learning Log**; field semantics in **`${CLAUDE_PLUGIN_ROOT}/docs/learning-log.md`**. This file is the quick-reference template only.

## Target file

**A new entry is authored into `ai-docs/learnings/<username>-<branch>.md` — never appended to `ai-docs/learnings.md`**, which is the archive (existing history + the destination of `/improve`'s fold). Directory contract, union semantics and the fold: `ai-docs/learnings/README.md`.

Derive the path mid-task from two commands — no directory listing, no lookup:

| Component | Source |
|---|---|
| `username` | `git config user.name` |
| `branch` | `git branch --show-current` |

Sanitize `username` and `branch` **independently** through this pipeline — replace every character outside the allowed set with `-`, collapse each run of `-`, then strip leading/trailing `-` and `.`. **This is the tree's ONLY copy; every other file links here instead of restating it.**

```
sed 's/[^A-Za-z0-9._-]/-/g; s/--*/-/g; s/^[-.]*//; s/[-.]*$//'
```

**The derivation yields the BASENAME, and the basename INCLUDES the `.md` extension** — `<username>-<branch>.md`, sanitized halves joined, then `.md` appended. It is not the directory-relative stem, and the caller does not add the extension. This is a contract, not a formatting note: `/improve`'s fold composes its skip-self path as `ai-docs/learnings/$name` with nothing appended, so a derivation that stops at `<username>-<branch>` produces a `self` no candidate can ever equal. **G2 and G2b then both disable silently** — G2b's glob `*-<branch_suffix>` inherits the same truncation and matches nothing, so it cannot report the divergence either — the fold exits 0, and the branch's live append target is consumed into the append-only archive, where Boundary rule 1 makes it unremovable. Both guards key on the derivation FAILING; this shape succeeds and is wrong, which is why neither catches it and why the extension is stated here rather than left to the reader.

**`username` is the git identity, NOT the OS account.** An OS account name is frequently a machine
account — `ubuntu`, `runner`, `root` inside a container or on CI — shared by every human who works
there, which defeats the disjointness this whole scheme exists for. The git identity is per-person by
construction, needs no network, and is the name the branch and the review surface already carry.
**The fold and the entry writer MUST derive it identically:** the fold's skip-self guard compares
composed paths, so a divergence makes it protect a path that does not exist. The fold's
derivation-mismatch guard catches that **only when a file for this branch already exists under the
other username** — which is the case that has teeth, since that file is the live append target. Where
no such file exists yet the glob matches nothing, the fold proceeds with a wrong composed path, and
the next entry written under the other derivation is unprotected from then on. Where `user.name` is unset the derivation yields an empty name, and the fold's
emptiness guard turns that into a loud abort; that is the intended behaviour, not a regression.

| Branch | Target file |
|---|---|
| `add-retry-logic` | `ai-docs/learnings/alice-add-retry-logic.md` |
| `users/alice/add-retry-logic` | `ai-docs/learnings/alice-users-alice-add-retry-logic.md` |
| `main` | `ai-docs/learnings/alice-main.md` |

Row 2 is the one worth reading twice: the username appears **twice** in the result whenever the branch
name embeds it. That is the pipeline working, not a bug — `username` and `branch` are sanitized
independently and then joined.

**The default branch is not special-cased.** `branch` is literally `main`, so the target is `ai-docs/learnings/<username>-main.md` — per-user, therefore still conflict-free, and an ordinary foldable file. That name exists so the derivation is *total* (never undefined), **not** as a licence to stay on `main`: AXIOM 1 still requires a feature branch before any PR-targeted edit, entry writes included.

**Why this shape — disjoint filenames.** One file per user per branch **cannot collide** with another user's or another branch's file, and that is exactly what makes two branches' entries merge without a conflict: each branch adds a file no other branch touches, so the merge is a pure add instead of two appends racing for the same trailing lines. Sanitization is not injective in principle (`a/b` and `a-b` compose to the same basename); no such pair exists today, and a collision would degrade only to one shared file — today's behaviour — never to data loss.

## Entry template

```
### YYYY-MM-DD — [category] — [short description]
**What happened:** [quote or paraphrase of the incident / observation]
**Rule:** [what to do instead, or what to keep doing]
**Kind:** correction | validation    (optional; defaults to `correction` when omitted)
**Escalated?** no | AGENTS.md | agents-method | skill:[name] | hook | settings | agent:[name] | rules:[name] | templates:[name] | gate:[script] | doc-convention | code-style | workflow | context.md | claude-tools-hierarchy    (comma-separate multiple)
**Superseded by:** [ref] — [one-line reason]    (optional; omit when not applicable)
```

- `category` ∈ `code-style | process | architecture | testing | documentation | tooling | search | other`.
- `Kind: validation` = a working protocol/pattern to KEEP doing (carrot). `Kind: correction` (or omitted) = a violation to stop doing (stick). **`Kind:` is a CLOSED enum — those two values or omitted, nothing else.** An invented third value (`confirmed-approach`, `insight`, `note`) does not fail loudly: the pass over correction entries matches `correction`, the pass over validation entries matches `validation`, so an off-schema entry falls through BOTH and becomes invisible to `/improve` — the one thing the log exists to feed. It also cannot be repaired in place (Hard rule 1), so the only remedy is appending a correcting entry.
- Convert relative dates to absolute (`YYYY-MM-DD`).

## Hard rules (see ${CLAUDE_PLUGIN_ROOT}/docs/agents-method.md § Learning Log for the full text)

1. **APPEND-ONLY, on both surfaces.** Never edit / rewrite / reorder / summarise / delete an existing entry — in `ai-docs/learnings.md` or in any `ai-docs/learnings/*.md`, committed or not. "I haven't committed it yet" is NOT a licence to repair a bad entry in place; that is the exact moment the temptation peaks (you have just written the defective line), and a wrong `Kind:` in particular can only ever be fixed by appending. A newer correction that supersedes an older one is a NEW entry that says so; leave the old one intact. (Only `Escalated?` / `Superseded by:` may be updated in-place, and only by the `self-improve` / `learnings-escalation-audit` subagents.)
2. **No same-turn escalation.** Writing a Learning Log entry — to `ai-docs/learnings/<username>-<branch>.md` or to `ai-docs/learnings.md` — MUST NOT also edit `AGENTS.md`, `CLAUDE.md`, `${CLAUDE_PLUGIN_ROOT}/skills/**`, `${CLAUDE_PLUGIN_ROOT}/agents/**`, `${CLAUDE_PLUGIN_ROOT}/hooks/hooks.json`, `${CLAUDE_PLUGIN_ROOT}/docs/code-style.md`, or `${CLAUDE_PLUGIN_ROOT}/docs/doc-convention.md` in the same turn. Set `Escalated? no` and stop. (Exception: in-flow capture during `/task` Steps 8–12 may append a NEW entry alongside an instruction-file edit when it documents an in-task insight, `Escalated? no`.)
3. **Write on ANY instruction violation** — no "obvious / minor / trivial / duplicate" skip. The history (incl. recurrences) is the artefact `/improve` audits.
4. **Anchor the append at EOF, on UNIQUE text.** `**Kind:** correction` and `**Escalated?** no` are NOT anchors — they repeat in nearly every entry, so a patch keyed on one lands in the MIDDLE of the log. Read the tail of the TARGET file first (`tail -20 ai-docs/learnings/<username>-<branch>.md`) and anchor on the complete FINAL entry — its `### YYYY-MM-DD — …` header together with its last field line — then confirm with `tail -5` that the new entry is last. The branch's first entry has no tail to anchor on: create the file with that entry as its entire content. A misplaced entry stays where it landed: Boundary rule 1 forbids moving it. **A PostToolUse hook (`${CLAUDE_PLUGIN_ROOT}/hooks/hooks.json`) now flags this after the fact** — it compares the line of the `### ` heading your edit added against the file's last heading and, when they differ, tells the agent through `additionalContext`. It is advisory (exit 0) and fires only AFTER the write, so it is a safety net, not a substitute for anchoring correctly.
5. **Write the entry with `Edit` / `Write` — NEVER a Bash heredoc.** An entry's `**What happened:**` narrative quotes the construct that was blocked, and every `PreToolUse(Bash)` hook matches the literal command string, so the heredoc carrying the entry is refused at dispatch as if the quotation were a call. Four recorded instances (2026-09-26, 2026-10-04, 2026-10-05, 2026-10-09), each one while writing the entry for the violation above it. `Edit` requires a prior `Read` of the target, which is the one extra call this costs. This OVERRIDES [`${CLAUDE_PLUGIN_ROOT}/rules/ast-index.md` § Forbidden](${CLAUDE_PLUGIN_ROOT}/rules/ast-index.md#forbidden)'s general heredoc-for-prose remedy, which exists for the apostrophe hazard and does not survive contact with a hooked quotation.

## When to run `/improve`

≥3 unescalated `correction` entries, OR ≥2 unescalated `validation` entries, OR a `🌱 Stale-validation` flag from `/ai-audit`.
