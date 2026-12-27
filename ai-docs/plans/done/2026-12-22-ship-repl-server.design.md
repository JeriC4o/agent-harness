# Design: Ship the REPL server with the plugin

**Ticket:** GH-164
**Date:** 2026-12-27
**Spec:** ai-docs/plans/2026-12-22-ship-repl-server.spec.md
**Approved:** 1st approval, design review round 3, 2026-12-27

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
a build, and the prepare mode stops on it at the same point, printing nothing, so neither downloads
anything. Set in Claude Code's settings, the variable reaches both processes: measured on Claude Code
2.1.352, a server and a session-start hook both saw one set only in the settings' `env`. Every message
saying the REPL is unavailable names the off switch.

**What the REPL refuses of version control and posting.** The prototype's rule, `deny_reason` in
`prototypes/rust-repl/src/policy.rs` on the prototype branch, refuses every push and every command that
posts to a pull request or an issue, and reads only the first word as the program and the second as the
subcommand. The rules are rewritten to refuse five acts and let every other push and posting run:

- a commit on the default branch, judged by the branch checked out; and a push that names the default
  branch among the branches it updates, in any spelling git reads as that branch — `heads/main` updated
  `main` as `main` did, measured with git 2.55.0. A push naming only other branches, or tags, runs from
  any branch;
- a push that does not name every branch and tag it updates, in every permission mode, auto mode
  included: one naming no branch, bare or with the remote alone; one taking every branch, every tag or a
  mirror; one giving a pattern or git's matching form `:`; one giving the branch checked out as `HEAD` or
  `@`. Its reason says such a push is made only with the person's permission; the REPL cannot see that
  permission, so it runs none, and a permitted one is made outside it. A push that is also another refused
  act, skipping the repository's hooks or naming the default branch, gets that act's reason instead;
- a commit or a push that skips the repository's own hooks: by `--no-verify`, `-n` on a commit, or a
  hooks folder other than the one git reads for the repository without the command's own settings;
- a commit message carrying a co-author trailer, in any message git commits without an editor: given on
  the command line, in a file or on the input the REPL passes it; added as a trailer under any name git's
  configuration maps to it; kept from a commit the command reuses; or a template, which git commits
  unedited only beside `--allow-empty-message` with no message of the command's own, and otherwise
  refuses unedited or ignores beside one (measured with git 2.55.0);
- merging a pull request with gh's merge command.

**Every spelling git and gh accept.** An option the rules read, git's, gh's or env's, is matched in each
spelling its program accepts: a long option by any unique prefix of its name, against git's own list of a
subcommand's options; short options alone, clustered or with the value attached. The subcommand is found
after the global options; a word there the rules do not know is skipped, not taken as the end of the
command. Aliases are expanded as git and gh expand them, and a misspelt subcommand git's autocorrection
would run is refused. Settings, the hooks folder, a template's name set in git's settings and a reused
message are read through git's own lookup, under the command's own options and environment. The REPL reads
a message file or a template itself: `-` as a message file, and `/dev/stdin` under any of its names, are
the input the REPL passes git; a template named `-` is the file of that name at the top of the work tree,
where git reads it; any other relative name is read from the folder git runs the command in; and a file
that cannot be read as an ordinary file, such as a pipe or a missing file, refuses the commit, since a
trailer in it cannot be ruled out. Git reads a relative name at the top of the work tree in two cases the
REPL does not follow: a template set in git's settings, and a file named by a command run from outside the
work tree through `--git-dir` and `--work-tree`. There the REPL reads another file than git does, or
refuses one git commits; a trailer passes only when two files share the name and the one git reads
carries it, a deliberate detour. A commit means the commit command, as for the plugin's check on shell
commands.

**Git's settings that redirect a push that names its branches** make it one that does not name what it
updates. Measured with git 2.55.0 from a feature branch: under a push mapping (`remote.<name>.push`), or
under `push.default=upstream` with the branch's upstream on `main`, a push naming `feat` alone updated
`main`; `push.followTags` added a tag the push did not name; `submodule.recurse` ran a push in each
submodule. Naming each destination, as `feat:feat`, clears the first two; the last two are cleared only by
switching them off. The other settings measured change nothing the rules judge: git refuses a mirror
setting beside a named branch, and `--prune`, the other `push.default` modes and a push address leave a
named branch as named.

**The default branch** is no name written into the code; the prototype's main, master and origin/HEAD go.
It is the branch the `Default branch` row of the project's `AGENTS.md` names, read as the plugin's own
checks read it. Where that row is missing or unreadable, the REPL does what the plugin's check on shell
commands does then: in a project the plugin does not manage, one with neither an `AGENTS.md` nor an
`ai-docs/` folder, it judges no branch; otherwise it takes the branch origin/HEAD names, and where that
names none either, the commit or push runs and the REPL's answer says no default branch is known and how to
name one. The rules only ask whether a branch is protected, so #236, which makes protected branches a
project setting, can widen the row's one branch to a list without touching them.

**The repository judged.** Every lookup is made in the repository the REPL can know the command changes:
the one git finds from the folder the REPL starts it in, moved by env's or git's `-C`, or the one
`--git-dir` or `GIT_DIR` names. `--work-tree` and `GIT_WORK_TREE` move the work tree, not the repository,
so the `Default branch` row is read both at the top of the work tree git uses and in the checkout holding
the repository, and a branch either row names is protected: the row and the branch always come from the
same repository.

**Every spelling of the program, with no list of launchers.** Each word of the command whose last path part
is git or gh begins a command the REPL judges — the first word, `/usr/bin/git`, or the git after `env`,
`nice`, `ionice` or any other program that takes a program and its arguments — and the whole command is
refused, starting nothing, when any of them is a refused act. env's options and the `NAME=value` words
before git change the folder and the environment judged, as they change git's. What a person may not
expect: a command that only carries such words, such as `echo git push origin main`, is refused as that
push would be; a word git or gh takes as the value of one of its own options, as in `git -C vendor/git`,
starts none.

**What is not judged** — the known limit the requirements record. The REPL reads only the command it
starts. What that program goes on to start, by name or by full path, is not judged — from a shell given a
command string, an interpreter, a script, a git alias that runs a shell command, an editor git starts —
nor is a program that changes the repository or calls GitHub without git or gh. Nor is the folder a
launcher picks for git or gh, such as find's `-execdir` or nsenter's `--wd`: the command is judged in the
folder the REPL can know, so a commit it makes in a checkout of the default branch elsewhere runs; nor are
words a launcher adds itself, such as xargs's input. Nor are git's and gh's other commands that reach a
branch: git's low-level commands that write to a remote without its push command, such as `send-pack`,
gh's general call to GitHub's API, and gh's repo sync. What other commands write on the local default
branch leaves the machine by a push the rules judge or by one of these routes. The plugin's checks on shell
commands miss most of the same routes, and a full path besides; they catch only a commit or a push written
out by name in the shell command's text after a space or a separator.

**Asking first.** Claude Code approves the REPL as one tool, not command by command: once its tool is
allowed, a push naming every branch and tag it updates, none of them the default, and the postings the REPL
lets through run without Claude Code asking. Whether the agent asks the person first is its own rules and
the permission mode, and the REPL cannot read the mode. Among the commands the refusals judge, what keeps
the default branch safe is that a commit or push on it, a push that does not name what it updates, and the
merge, are refused; against every route, the known ones included, what holds for a branch on the hosting
service is the service's own protection of it, where switched on. The README says so, that a push not
naming what it updates is made only with the person's permission in every mode, and that Claude Code's
rules for shell commands do not reach the commands the REPL starts.

**The tool description** keeps inviting the model to use the REPL in place of the shell. Its list of what
is refused becomes exactly the requirements' list — the five acts above, with the reason a push not naming
what it updates is refused, a write outside the project or into its version-control folder, and a read of a
file whose name marks it as holding credentials. It says that every other push and posting runs.

These changes reach the build, so repl-v0.3.0 is not pinned: a new build is published from this branch.

The release pipeline publishes nothing until, on every platform, its checks pass against the new build,
using the launcher of the same commit: each refusal is shown in every form of naming its program the rules
cover, through a launcher no list names among them, and each push and posting the rules let through is
shown running. The pin records the build's version, address, a checksum per platform and the commit it was
built from. A new check-list member compares the server's sources and the launcher at that commit with the
working tree and refuses any difference, so neither changes without a new build.

```mermaid
flowchart LR
  CC[Claude Code] -->|starts the server| L[launch.sh]
  CC -->|session start| P[launch.sh --prepare]
  L -->|off switch set| N[no tools, no text]
  P -->|off switch set| Q[prints nothing]
  L -->|build missing| D[download, compare checksum]
  P -->|build missing| D
  D --> S[server, no sandbox]
  S -->|reads the Default branch row| AG[project AGENTS.md]
  S -->|judges every git or gh word, then starts| PR[program]
  RV[review of the finished change] -->|approves| T[tag repl-v*]
  T --> R[pipeline: build, check, publish]
  R -->|commit, checksums| PIN[release.pin]
  PIN --> C[pin check in the check list]
```

The check that every tracked file is read or excluded by name gains an exclusion for the folder and the
pipeline's definition; the release check counts the folder as shipped; the install check requires the server
in the installed plugin's listing, and the session-start entry in the installed file of automatic steps, with
the launcher executable in the installed copy: the listing names the events automatic steps run on, not their
commands. The pages describing the plugin follow.

## Key decisions

- A new build — rejected: pinning repl-v0.3.0, which refuses every push and all posting, so it refuses what
  must now run, lets a hook skip spelled `-n` through, and starts its sandbox.
- Every word naming git or gh is judged — rejected: a list of launchers to look through, which lets a
  refused command through any launcher outside it, while the requirements name a kind of launcher, not a
  list; rejected: a git and a gh of its own first on the search path of every program it starts, which
  catches only calls by name and costs a program start per call; rejected: refusing a shell or an
  interpreter whose command string names git or gh, which would refuse a push of another branch that must
  run.
- The protected branch comes from the project's `Default branch` row — the owner's rule: no branch name in
  the code, the project's own setting names it; rejected: main, master and origin/HEAD, as the prototype
  took them; rejected: the server running the plugin's own reader of that row, since the REPL runs none of
  the plugin's scripts, and a change to that script would change the REPL without a new build.
- A push is judged by the branches and tags it names — rejected: by the branch checked out, as the plugin's
  check on shell commands judges it, which refuses a push of another branch made from the default branch,
  one that must run, and lets a push naming the default branch from another branch through; rejected:
  working out where git's settings send each push, a second copy of git's rules to keep in step with every
  release of git, where a push whose command does not say what it updates is refused anyway.
- The pin names a commit — a hand-written value must name a real commit whose sources match; rejected: a
  stored digest, which nothing ties to a build.
- The pipeline's checks are outside the compared set — editing a check needs no release; rejected: the
  checks inside it, so that every edit to a check would need a new build.
- The session-start entry joins the existing file of automatic steps — every suite over it covers the entry;
  rejected: a file of the REPL's own, which no suite reads.
- The server is declared inside the manifest — rejected: a root `.mcp.json`, which would also register it as
  this repository's own server.
- Options matched against git's own list, settings read through git's own lookup — rejected: a list of
  the spellings each refusal reads, which every review found incomplete; rejected: judging git's low-level
  remote writes, gh's general API call, its merge endpoint included, and gh's repo sync, which the
  requirements leave as known routes.
- One glossary entry, "REPL", covering the off switch; the session-start check is accounted for by its
  entry in the hook inventory, where the requirements put it; the launcher, the build and the pin are
  described by what they are, and one a page names as a term gets an entry, with room made in the glossary
  (265 characters before the size rule's early warning, measured: `bash scripts/check-instruction-size.sh`
  reports `headroom=265`); rejected: entries for those three as terms the pages then have to use.

## Risks

- A fix to the server or the launcher after the tag needs another build, pin and tag push: the tag is
  pushed only once the review of the finished change has approved every change to the server, the launcher
  and the pipeline, with the build packed on macOS passing its checks; only the pin follows the tag, with
  the pin check joining the check list once there is a pin for it to pass, and both are reviewed on their
  own before the branch is pushed.
- The pipeline's definition sits under `.github/workflows/`, not in the REPL's own folder, where the
  requirements' list of that folder's contents puts it: GitHub starts a pipeline on a pushed tag only from
  there, and the requirements publish a build only through a pipeline started by a pushed tag.
- The refusal of a push on the default branch departs from the requirements' row on what the REPL refuses,
  which calls it a refusal the plugin's check on shell commands shares: that check judges a push by the
  branch checked out, the REPL by the branches the push names. From the default branch a push naming
  another branch is refused from the shell and runs in the REPL; from another branch a push naming the
  default branch runs from the shell and is refused in the REPL. The same row requires it, refusing no push
  that names every branch and tag it updates when none is the default branch, as does the refusal
  criterion, which lets such a push run.
- `ai-docs/context.md`, this repository's project context page, loaded whole at every agent start, had 486
  characters before the early warning (measured with `wc -m`: 34,514 against 35,000): it gains Layout rows
  for the REPL's folder and its pipeline, and its rows on language, build, CI and the language profile grow
  to say what the REPL adds, paid for by rewriting the `hooks/hooks.json` row without its counts, so the page
  stays under the early warning.
- The README's list of automatic steps blind to the REPL's calls goes stale when a hook is added; #232
  removes the gap.

## Use cases

- `repl/launch.sh` — starts the server: fetches and checks the pinned build, waits for a running download,
  or answers with no tools and the reason; at session start it fetches a missing build, asks the server
  whether the build is complete, and says what is missing.
- The server — runs or resets the agent's scripts; refuses the listed actions before any program starts or
  any file is touched; tells the agent that a push not naming what it updates needs the person's
  permission; says, beside a commit or push it lets run, when no default branch is known.
- `repl/release.pin` — the build to fetch, its checksums, its commit.
- The release pipeline — on a tag pushed after the review of the finished change, under the agent's own
  rules and Claude Code's permission mode: builds, checks, publishes, names the commit.
- The pin check — in the check list: refuses a pin out of step with the server's version or missing a
  checksum, and sources or launcher differing from the pinned commit.
- The off switch — set by a person in Claude Code's settings: switches the REPL off for every session those
  settings cover.

## Collisions

- A second reader of the `Default branch` row of a project's `AGENTS.md`, beside the plugin's own,
  `hooks/lib/default-branch.sh`: it is written into the server, since the REPL runs none of the plugin's
  scripts, and follows the same reading. The two are kept in step by hand until #231 gives the plugin's
  checks and the REPL one shared library of rules.
- Where the row names a branch, the plugin's check on shell commands also guards the branch origin/HEAD
  names, and the REPL does not: in a clone whose origin/HEAD names another branch than the row, a commit
  on that branch is refused from the shell and runs in the REPL.
- The REPL reads the row at the two places the approach names; the plugin's check on shell commands reads it
  at the top of the folder the shell runs in, so a command pointing git at another checkout is judged
  against different rows by the two.

## Open questions

- Intel Macs are checked only under translation on Apple silicon; whether that suffices is known only once
  someone runs it on an Intel Mac, and the answer changes no part of the approach.
