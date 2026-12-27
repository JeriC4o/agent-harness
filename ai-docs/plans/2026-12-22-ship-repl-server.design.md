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
its path, so `/usr/bin/git` is git, and looks through a launcher that hands the rest of the line to another
program, such as `env`, `nice` or `timeout`; a refused act then starts nothing. For what those programs
start in turn — a shell given a command string, another language's interpreter, a build tool, a script —
every program the REPL starts finds, first on its search path, a folder of the REPL's own in which `git` and
`gh` are the server's own program under those names. Started under such a name, it applies the same rules
in the folder it was started in, and either prints the reason and exits with a failure, which the REPL
returns as the starting program's error, or runs the real program. So `bash -c "git commit --no-verify"`
and a script pushing to the default branch are refused, the refused git never starting, while
`bash -c "git push origin feature"` runs.

Two routes stay open. One is git or gh reached past the search path: by its full path from inside another
program, or through a git alias that runs a shell command, for which git puts its own program folder ahead
of the REPL's — a folder that, in Homebrew's git on macOS, holds a git of its own. The other is a program that changes the repository or calls
the review surface without git or gh. Closing them would need the sandbox, and the sandbox setting
switches the sandbox off while the refusals must hold with it set; refusing the programs that start them
would refuse pushes and posting that must run. Each is a deliberate way round the
rules rather than a habitual spelling. The plugin's checks on shell commands read only the command's text
and miss the same routes, and a full path as well.

**The tool description** keeps inviting the model to use the REPL in place of the shell. Its list of what
is refused becomes exactly the requirements' list — the four acts above, a write outside the project or
into its version-control folder, and a read of a file whose name marks it as holding credentials. It says
that every other push and posting runs, and no longer sends the model to the shell for a step that must
ask.

These changes reach the build, so repl-v0.3.0 is not pinned: a new build is published from this branch.

The release pipeline publishes nothing until, on every platform, its checks pass against the new build with
the sandbox on and with the sandbox setting set, using the launcher of the same commit; among them, each
refusal is shown, and each push and posting the rules let through is shown running. The pin records the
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
  S -->|judges, then starts| PR[program]
  PR -->|git or gh by name| G[guard: same rules, then the real program]
  T[tag repl-v*] --> R[pipeline: build, check, publish]
  R -->|commit, checksums| PIN[release.pin]
  PIN --> C[pin check in the check list]
```

The check that every tracked file is read or excluded by name gains an exclusion for the folder and the
pipeline's definition; the release check counts the folder as shipped; the install check requires the server
and the session-start entry in the installed inventory. The pages describing the plugin follow.

## Key decisions

- A new build — rejected: pinning repl-v0.3.0, which refuses every push and all posting, so it refuses what
  must now run, and lets a hook skip spelled `-n` through.
- The REPL reads the program it starts and guards git and gh on the search path of what that program starts
  — rejected: refusing a shell or an interpreter whose command string names git or gh, which would refuse a
  push of another branch that must run and still miss scripts and build tools; rejected: leaving it to the
  sandbox, which the sandbox setting switches off.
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
- One glossary entry, "REPL", covering both settings; the session-start entry is named by its hook id, as
  every hook is — the glossary has 265 characters before the size rule's early warning (measured:
  `bash scripts/check-instruction-size.sh` reports `headroom=265`).

## Risks

- A fix to the server or the launcher after the tag needs another build, pin and tag push: the build is
  packed and checked on macOS first, and tagging is the last step.
- Each git or gh call from a program the REPL starts costs one more program start, and a commit, a push or
  an alias also asks git about the branch, the target or the alias, so a script calling git in a loop pays
  it per call: the guard asks nothing for any other command and hands over to the real program at once.
- `ai-docs/context.md` has 486 characters before the early warning (measured with `wc -m`: 34,514 against
  35,000): its rows are rewritten, not extended.
- The README's list of automatic steps blind to the REPL's calls goes stale when a hook is added; #232
  removes the gap.

## Use cases

- `repl/launch.sh` — starts the server: fetches and checks the pinned build, waits for a running download,
  or answers with no tools and the reason; at session start it fetches a missing build, asks whether the
  sandbox can run, and says what is missing.
- The server — runs or resets the agent's scripts, refuses the listed actions, confines what it starts.
- The guard for git and gh — started by name in place of git or gh by any program a REPL script starts:
  refuses the listed actions with the reason; otherwise runs the real program with the same arguments.
- `repl/release.pin` — the build to fetch, its checksums, its commit.
- The release pipeline — on a tag, pushed as any push is under Claude Code's permission mode: builds,
  checks, publishes, names the commit.
- The pin check — in the check list: refuses a pin out of step with the server's version or missing a
  checksum, and sources or launcher differing from the pinned commit.
- The two settings — set by a person in Claude Code's settings.

## Collisions

None.

## Open questions

- Intel Macs are checked only under translation on Apple silicon; whether that suffices is known only once
  someone runs it on an Intel Mac, and the answer changes no part of the approach.
