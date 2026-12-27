# Design: Ship the REPL server with the plugin

**Ticket:** GH-164
**Date:** 2026-12-27
**Spec:** ai-docs/plans/2026-12-22-ship-repl-server.spec.md

## Approach

The working server moves from the prototype branch into a top-level `repl/` folder: `repl/server/` holds
what a build is made from, `repl/checks/` the release pipeline's checks, and beside them sit the launcher
`repl/launch.sh`, the pin `repl/release.pin` and a README. The abandoned first prototype is not brought
over. The pipeline's definition stays where GitHub requires it, under `.github/workflows/`.

The plugin's manifest declares the server, started through the launcher. The session-start check is one
more session-start entry in the plugin's file of automatic steps, running the launcher's prepare mode in
every project, as the server runs in every project.

Two environment variables. `HARNESS_REPL_OFF=1` is the off switch: the launcher answers with no tools and no
text before it looks for a build, and the prepare mode prints nothing. `HARNESS_REPL_NO_SANDBOX=1` is the
sandbox setting: the server starts no sandbox, the person is shown nothing, and the model is told at every
session start. Set in Claude Code's settings, a variable reaches both processes: measured on Claude Code
2.1.352, a server and a session-start hook both saw one set only in the settings' `env`. Every message
saying the REPL is unavailable names the off switch; one about a sandbox that cannot be built also names
the sandbox setting and, where the cause is known, the missing piece.

The server's rules on the programs it starts are tightened. The prototype's rule, `deny_reason` in
`prototypes/rust-repl/src/policy.rs` on the prototype branch, takes the second word as the subcommand, so
`git -C <dir> push` and `gh -R <repo> pr create` run, and `git commit -n` skips the hooks unrefused. The
rules find the subcommand after the global options, judge the branch in the folder the command names, treat
`-n` as skipping the hooks, and read a commit message from the file it names. That changes the build, so
repl-v0.3.0 is not pinned: a new build is published from this branch.

The release pipeline publishes nothing until, on every platform, its checks pass against the new build with
the sandbox on and with the sandbox setting set, using the launcher of the same commit. The pin records the
build's version, address, a checksum per platform and the commit it was built from. A new check-list member
compares the server's sources and the launcher at that commit with the working tree and refuses any
difference, so neither changes without a new build.

```mermaid
flowchart LR
  CC[Claude Code] -->|starts the server| L[launch.sh]
  CC -->|session start| P[launch.sh --prepare]
  L -->|off switch set| N[no tools, no text]
  L -->|build missing| D[download, compare checksum]
  P --> D
  D --> S[server inside its sandbox]
  T[tag repl-v*] --> R[pipeline: build, check, publish]
  R -->|commit, checksums| PIN[release.pin]
  PIN --> C[pin check in the check list]
```

The check that every tracked file is read or excluded by name gains an exclusion for the folder and the
pipeline's definition; the release check counts the folder as shipped; the install check requires the server
and the session-start entry in the installed inventory. The pages describing the plugin follow.

## Key decisions

- A new build — rejected: pinning repl-v0.3.0, on which the push and hook-skipping refusals fail.
- The pin names a commit — a hand-written value must name a real commit whose sources match; rejected: a
  stored digest, which nothing ties to a build.
- The pipeline's checks are outside the compared set — editing a check needs no release.
- The session-start entry joins the existing file of automatic steps — every suite over it covers the entry;
  rejected: a file of the REPL's own, which no suite reads.
- The server is declared inside the manifest — rejected: a root `.mcp.json`, which would also register it as
  this repository's own server.
- One glossary entry, "REPL", covering both settings; the session-start entry is named by its hook id, as
  every hook is — the glossary has 265 characters before the size rule's early warning (measured:
  `bash scripts/check-instruction-size.sh` reports `headroom=265`).

## Risks

- A fix to the server or the launcher after the tag needs another build, pin and owner-confirmed tag push:
  the build is packed and checked on macOS first, and tagging is the last step.
- `ai-docs/context.md` has 486 characters before the early warning (measured with `wc -m`: 34,514 against
  35,000): its rows are rewritten, not extended.
- The README's list of automatic steps blind to the REPL's calls goes stale when a hook is added; #232
  removes the gap.

## Use cases

- `repl/launch.sh` — starts the server: fetches and checks the pinned build, waits for a running download,
  or answers with no tools and the reason; at session start it fetches a missing build, asks whether the
  sandbox can run, and says what is missing.
- The server — runs or resets the agent's scripts, refuses the listed actions, confines what it starts.
- `repl/release.pin` — the build to fetch, its checksums, its commit.
- The release pipeline — on the owner's tag: builds, checks, publishes, names the commit.
- The pin check — in the check list: refuses a pin out of step with the server's version or missing a
  checksum, and sources or launcher differing from the pinned commit.
- The two settings — set by a person in Claude Code's settings.

## Collisions

None.

## Open questions

- Intel Macs are checked only under translation on Apple silicon; whether that suffices is known only once
  someone runs it on an Intel Mac, and the answer changes no part of the approach.
