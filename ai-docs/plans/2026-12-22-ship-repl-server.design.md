# Design: Ship the REPL server with the plugin

**Ticket:** GH-164
**Date:** 2026-12-27
**Spec:** ai-docs/plans/2026-12-22-ship-repl-server.spec.md

## Approach

The working server moves from the prototype branch into a top-level `repl/` folder: `repl/server/` holds
what a build is made from, `repl/checks/` the release pipeline's checks, and beside them sit the launcher
`repl/launch.sh`, the pin `repl/release.pin` and a README. The abandoned first prototype is not brought
over. The pipeline's definition stays where GitHub requires it, under `.github/workflows/`.

**No sandbox.** The server and the programs it starts run without an operating-system sandbox, on every
platform, so Linux needs nothing installed for it. The prototype's sandbox code, its start-up probe, its
AppArmor script and the pipeline's sandbox cases are not brought over; the server's self-check, which the
session-start check asks, reports only a build that is incomplete. The README says the REPL is not a
security boundary and points to #234, the sandbox over the whole agent.

The plugin's manifest declares the server, started through the launcher. The session-start check is one
more session-start entry in the plugin's file of automatic steps, running the launcher's prepare mode in
every project, as the server runs in every project.

`HARNESS_REPL_OFF=1` is the off switch: the launcher answers with no tools and no text before it looks for
a build, and the prepare mode prints nothing. Set in Claude Code's settings, the variable reaches both
processes: measured on Claude Code 2.1.352, a server and a session-start hook both saw one set only in the
settings' `env`. Every message saying the REPL is unavailable names the off switch.

**What the REPL refuses of version control and posting.** The prototype's rule, `deny_reason` in
`prototypes/rust-repl/src/policy.rs` on the prototype branch, refuses every push and every command that
posts to a pull request or an issue, and reads only the first word as the program and the second as the
subcommand. The rules are rewritten to refuse four acts and let every other push and posting run:

- a commit on the default branch, judged by the branch checked out in the folder the command works in, the
  one `-C` names included; and a push whose target is the default branch — each branch it names or, when
  it names none, the branch git itself says the current one pushes to. A push of another branch, or of a
  tag, runs from any branch;
- a commit or a push that skips the repository's own hooks: `--no-verify`, `-n` on a commit, or a hooks
  folder set for that one command;
- a commit message carrying a co-author trailer, given on the command line, in the file it names, or on
  the input the REPL passes it;
- merging a pull request: `gh pr merge`, and gh's general API call aimed at the merge endpoint or at a
  merge mutation.

The subcommand is found after the global options, and git's and gh's own aliases are expanded as they would
expand them. The default branch stays what the prototype took it for: main, master and the branch the
clone's origin/HEAD names. A commit means the commit command, as for the plugin's check on shell commands;
other commands that write history on the default branch run, since a push to it is refused. Whether the
person is asked before a push or a posting is left to the agent's own rules and Claude Code's permission
mode: the REPL cannot read the mode.

**Every spelling of the program.** The REPL judges the program it is asked to start by the last part of
its path, so `/usr/bin/git` is git, and looks through a launcher that takes a program and its arguments as
its own, such as `env`, `nice` or `timeout`; a refused act then starts nothing. It reads only the command
it starts. What that program goes on to start, by name or by full path, is not judged — from a shell
given a command string, an interpreter, a script, a git alias that runs a shell command — nor is a program
that changes the
repository or calls GitHub without git or gh. The plugin's checks on shell commands miss the same routes,
and a full path as well. This is the known limit the requirements record.

**The tool description** keeps inviting the model to use the REPL in place of the shell. Its list of what
is refused becomes exactly the requirements' list — the four acts above, a write outside the project or
into its version-control folder, and a read of a file whose name marks it as holding credentials. It says
that every other push and posting runs, and no longer sends the model to the shell for a step that must
ask.

These changes reach the build, so repl-v0.3.0 is not pinned: a new build is published from this branch.

The release pipeline publishes nothing until, on every platform, its checks pass against the new build,
using the launcher of the same commit: each refusal is shown, a refused command bare, by full path and
through `env`, and each push and posting the rules let through is shown running. The pin records the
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
  D --> S[server, no sandbox]
  S -->|judges the command, then starts| PR[program]
  T[tag repl-v*] --> R[pipeline: build, check, publish]
  R -->|commit, checksums| PIN[release.pin]
  PIN --> C[pin check in the check list]
```

The check that every tracked file is read or excluded by name gains an exclusion for the folder and the
pipeline's definition; the release check counts the folder as shipped; the install check requires the server
and the session-start entry in the installed inventory. The pages describing the plugin follow.

## Key decisions

- A new build — rejected: pinning repl-v0.3.0, which refuses every push and all posting, so it refuses what
  must now run, lets a hook skip spelled `-n` through, and starts its sandbox.
- The REPL judges the command it starts, looking through launchers — rejected: a git and a gh of its own
  first on the search path of every program it starts, which catches only calls by name, costs a program
  start per call and leaves full paths, aliases and other programs open; rejected: refusing a shell or an
  interpreter whose command string names git or gh, which would refuse a push of another branch that must
  run.
- A push is judged by its target — rejected: by the branch checked out, as the plugin's check on shell
  commands judges it, which refuses a push of another branch made from the default branch, one that must
  run, and lets a push aimed at the default branch from another branch through.
- The pin names a commit — a hand-written value must name a real commit whose sources match; rejected: a
  stored digest, which nothing ties to a build.
- The pipeline's checks are outside the compared set — editing a check needs no release.
- The session-start entry joins the existing file of automatic steps — every suite over it covers the entry;
  rejected: a file of the REPL's own, which no suite reads.
- The server is declared inside the manifest — rejected: a root `.mcp.json`, which would also register it as
  this repository's own server.
- One glossary entry, "REPL", covering the off switch; the session-start entry is named by its hook id, as
  every hook is — the glossary has 265 characters before the size rule's early warning (measured:
  `bash scripts/check-instruction-size.sh` reports `headroom=265`).

## Risks

- A fix to the server or the launcher after the tag needs another build, pin and tag push: the build is
  packed and checked on macOS first, and tagging is the last step.
- A launcher outside the REPL's list passes a refused command: the list holds the common ones, and the rest
  falls in the known limit the README states.
- `ai-docs/context.md` has 486 characters before the early warning (measured with `wc -m`: 34,514 against
  35,000): its rows are rewritten, not extended.
- The README's list of automatic steps blind to the REPL's calls goes stale when a hook is added; #232
  removes the gap.

## Use cases

- `repl/launch.sh` — starts the server: fetches and checks the pinned build, waits for a running download,
  or answers with no tools and the reason; at session start it fetches a missing build, asks the server
  whether the build is complete, and says what is missing.
- The server — runs or resets the agent's scripts; refuses the listed actions before any program starts or
  any file is touched.
- `repl/release.pin` — the build to fetch, its checksums, its commit.
- The release pipeline — on a tag, pushed as any push is under Claude Code's permission mode: builds,
  checks, publishes, names the commit.
- The pin check — in the check list: refuses a pin out of step with the server's version or missing a
  checksum, and sources or launcher differing from the pinned commit.
- The off switch — set by a person in Claude Code's settings: switches the REPL off for every session those
  settings cover.

## Collisions

None.

## Open questions

- Intel Macs are checked only under translation on Apple silicon; whether that suffices is known only once
  someone runs it on an Intel Mac, and the answer changes no part of the approach.
