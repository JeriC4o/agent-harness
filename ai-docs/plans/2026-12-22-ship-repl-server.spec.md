# Ship the REPL server with the plugin

**Source:** ticket GH-164
**Date:** 2026-12-22
**Tracked in:** GH-164

## Scope

**Today.** The plugin gives the agent a shell and file edits, nothing else of its own. On a separate
prototype branch there is a working replacement for the agent's own shell scripting: a server the plugin
starts, offering the agent a tool in which it writes TypeScript that is type-checked before it runs and is
executed inside an operating-system sandbox. That branch also carries a release pipeline that builds the
server for macOS and Linux and publishes it, a launcher that downloads the pinned build on first use and
checks it, and a step at the start of each session that tells the person what is missing when the REPL
cannot run. None of it is in the default branch, so no user of the plugin has it. The prototype branch is
not merged as it stands: it keeps everything under a folder for prototypes, carries an abandoned first
prototype beside the working one, and leaves the plugin's own checks failing or blind to the new parts.

**Terms.**

- *The REPL* — the tool the plugin adds: the agent sends TypeScript, the server checks its types, runs it
  and returns the result, keeping what earlier calls declared. Its two operations are running a script and
  forgetting everything declared so far.
- *Build* — the server program for one platform, packed with the type checker it uses, as the release
  pipeline publishes it.
- *Pinned build* — the build the plugin's tree names by version and by a checksum per platform; the only
  build the plugin will run.
- *Launcher* — the part of the plugin that starts the server: it fetches the pinned build when it is
  missing, checks it, and answers on the server's behalf, with no tools and the reason, when the build
  cannot be had.
- *Session-start check* — the step the plugin runs when a session starts or resumes: it makes sure the
  pinned build is present and that its sandbox can run here, tells the person and the model what is
  missing, and tells the model when the sandbox is switched off.
- *The sandbox* — the confinement the server puts itself and every program it starts under: the system's
  own facility on macOS, bubblewrap on Linux. It is on unless the sandbox setting switches it off.
- *The REPL's own refusals* — what the REPL refuses inside its own process, before any program starts or
  any file is touched (AC3): its rules on the programs it starts, the limits on where its file functions
  write, and the file names it will not read. They do not depend on the sandbox.
- *The off switch* — one environment variable, set in Claude Code's settings, that switches the REPL off
  for every session those settings apply to.
- *The sandbox setting* — a second environment variable, set in Claude Code's settings and separate from
  the off switch, that runs the REPL without its sandbox, on every platform, for every session those
  settings apply to.
- *The plugin's automatic steps* — what the plugin runs on its own around the agent's actions: before or
  after a shell call or a file edit, at a session's start, at a turn's end.

**What this task delivers.**

1. **The REPL ships with the plugin, on for every user, with its sandbox on.** Installing or updating the
   plugin by the documented procedure gives a session the REPL on macOS and Linux, with no setting to
   switch on.
2. **The REPL's own tool description invites the model to use it in place of the shell**, as it does on
   the prototype branch, and lists what the REPL refuses exactly as AC3 does.
3. **The off switch.** A person who does not want the REPL, or cannot install what it needs, turns it off
   with one setting; the REPL then offers nothing, fetches nothing and says nothing (AC19).
4. **The sandbox setting.** A person with no bubblewrap, one who does not want the sandbox, or one already
   running Claude Code inside a container or virtual machine of their own runs the REPL without its
   sandbox with one setting, on any platform. The REPL's own refusals stay; the programs it starts are not
   confined, as programs started from the shell are not (AC5). Nothing else switches the sandbox off: where
   it is on and cannot be built, the REPL offers no tools and names the ways out (AC9).
5. **The REPL lives in a permanent place in the plugin.** The folder for prototypes is gone; the abandoned
   first prototype is deleted; the server, its launcher, its pin, its release pipeline and its tests sit in
   a folder of their own.
6. **The behaviour the prototype showed is kept, and now holds as an obligation** — the type check, the
   refusals, less a push to a branch other than the default and every posting command other than a merge,
   which the REPL no longer refuses (AC3), the confinement wherever the sandbox is on, the server that never fails its start, the
   session-start messages, the checksum on every download (criteria below).
7. **What the prototype verified only beside the abandoned first prototype keeps being verified.** The
   refusals the REPL's own description promises are exercised against each build before it is published,
   so deleting the first prototype removes no check of the shipped server.
8. **What the plugin ships for the REPL stays tied to what was tested**: the pinned build to the sources
   the plugin carries, and the launcher to the checks run with that build (AC12).
9. **The plugin's own checks pass and see the new parts**: every check that accounts for the whole tree
   accounts for the REPL's files; the install check confirms the server and the session-start check load.
10. **The plugin's own pages describe what it now is**: the README for a person installing it, including
    which of the plugin's automatic steps do not see the REPL's calls, how to switch the REPL off, and how
    to switch its sandbox off and what that removes; this repository's profile (its language profile and
    its build-and-test section) for an agent working on it; the hook inventory for the session-start
    check; the glossary for each concept this change adds that the plugin's own files name.
11. **The plugin's version is raised**, as for any change to shipped content.
12. **One-off duties.** The pull request closes #164 and #228 and carries the measurement #164 asked for in
    summary, since closing #164 is closing that question; it states the time the session-start check adds
    (AC10). If the agent cannot open an interactive Claude Code session itself, AC18 goes to the owner's
    items at the end of the task: open a session with the plugin from this branch and look at the list of
    servers.

## Out of scope

- **Limiting the network of programs the REPL starts** to a list of hosts. They reach the network freely;
  the README says so. Tracked in #229.
- **Windows.** No build, no testing; the README says the REPL does not work there.
- **Rules in the plugin's instructions telling the model when to use the REPL instead of the shell.** A
  later task. The REPL's own tool description is decided below: it keeps inviting the model to use the REPL
  in place of the shell.
- **Making the plugin's automatic steps act on the REPL's calls** as they act on shell calls and file
  edits. This task describes the gap in the README; #232 closes it. One part of the gap is accepted
  knowingly: the step that reads text written for a person before it is posted reads only shell commands,
  so whatever the REPL posts to the review surface or the tracker — a pull request, an issue, a comment, a
  review — is posted unread.
- **Changing what the REPL can do** — its helpers, its engine, its limits — beyond what shipping needs.
- **Keeping the type checker warm between calls**, a speed gain the prototype noted and did not try.
- **Pre-approving the REPL's tools** in any settings the plugin ships or writes into a project. Claude
  Code asks the person on first use, as for any tool.
- **Running the REPL without its sandbox of its own accord** where the sandbox is on and cannot be built.
  It then offers no tools and names the ways out; only the sandbox setting runs it without the sandbox.
  The owner first chose such a fallback for Linux and replaced it with the setting.
- **Releasing the plugin itself from CI** (#194) and **keeping hook cases as data run in CI** (#227).

## Deferred

- Network allowlist for programs the REPL starts | needs a local proxy, a step of its own | #229 exists
- Instructions on when the model uses the REPL instead of the shell | owner's decision: a later task | separate ticket needed: yes
- The plugin's automatic steps acting on the REPL's calls as on shell calls and file edits, the reading of text before it is posted included | owner's decision: ship with the gap described in the README, close it in a later task | #232 exists

## Key decisions

| Question | Decision |
|---|---|
| Ticket | Run as a full task under #164; the pull request closes #164 and #228; no new ticket. Owner, before round 1. |
| On by default? | On for every user, no opt-in setting. Owner, before round 1. |
| Wait for the network allowlist (#229)? | No. Owner, before round 1. |
| Windows | Out of scope; the README states the REPL does not work there. Owner, before round 1. |
| Instructions on when to use the REPL | A later task. Owner, before round 1. |
| The REPL's tool description, and what the plugin's automatic steps see of REPL calls | The tool description keeps inviting the model to use the REPL in place of the shell. The automatic steps that act only on shell calls or file edits — such as the reminder about files that change together, the syntax check of a written shell script, the record of check runs, the guard on searching deployed settings, the guard on a branch comparison that would come back empty, and the reading of text written for a person before it is posted — do not see REPL calls; the REPL refuses some of the same things on its own, such as a commit or push on the default branch (AC3). The README lists each such step and what the REPL refuses in its place; a later task closes the gap. Owner, round 1. |
| What the REPL refuses of version control and posting | What the plugin's checks on shell commands refuse as well — a commit or a push on the default branch, and a commit message carrying a co-author trailer — plus two refusals of its own: a commit or push that skips the repository's own hooks, which the owner was told of and kept, and merging a pull request, which stays the owner's act. It refuses no push to another branch and no other posting: opening, editing, commenting on, reviewing, closing and reopening a pull request or an issue all run. In Claude Code's auto mode the agent pushes, opens pull requests and creates and edits issues on its own, and a refusal in the REPL breaks that flow. Whether the person is asked first is decided by the agent's own rules and Claude Code's permission mode, as for the same command run from the shell; the REPL cannot read the mode and decides nothing about it. What the REPL posts is not read before posting (Out of scope; #232). This replaces the prototype's refusal of every push and every posting command. Owner, round 4, 2026-12-27. |
| A way to switch the REPL off | One environment variable set in Claude Code's settings switches the REPL off entirely: the server still connects, with no tools, and the session-start check shows the person nothing and tells the model nothing; one line in the README names it. Owner, round 1. |
| What else the off switch stops, and where a person learns of it | A switched-off REPL also downloads nothing and makes no network request. Every session-start message saying the REPL is unavailable names the off switch, so a person who cannot install the cure learns how to silence the message. Agent. |
| Can the sandbox be switched off? | Yes, by the sandbox setting, separate from the off switch, on every platform, macOS included. It is for a person with no bubblewrap, one who does not want the sandbox, and one already running Claude Code inside a sandbox of their own. The sandbox is on by default and nothing else switches it off. With the setting set the REPL runs; its own refusals stay; the programs it starts are not confined, as from the shell; the person is shown nothing, having chosen it; the model is told at every session. Owner, round 2, replacing their first round-2 answer, which dropped the sandbox of its own accord on Linux wherever it could not be built. |
| The off switch and the sandbox setting together | The off switch wins: with it set the REPL offers no tools and the person and the model are told nothing, whatever the sandbox setting says. Owner, round 2. |
| What a message about a sandbox that cannot be built offers | Every way out that applies: installing the missing piece — bubblewrap, or the AppArmor profile — where the cause is known; switching the sandbox off with the sandbox setting; switching the REPL off with the off switch. Owner, round 2. |
| The sandbox setting's name | The design's. The prototype's control-run variable already does what the setting does. Agent. |
| Where the REPL lives | A top-level folder of its own, named for the REPL; the design names it. The folder for prototypes is removed. Agent. |
| The abandoned first prototype | Deleted. The behaviour cases that only it carried and that the REPL's tool description promises are kept as checks run against each build before it is published (Scope item 7). Agent. |
| Version raise | A patch raise, as the profile's rule for shipped content requires. Agent. |
| Where the session-start check is registered | The design's call — the plugin's one file of automatic steps or a file of the REPL's own — with one requirement either way: the hook inventory lists it and the install check sees it load. Agent. |
| A bubblewrap too old to forbid nested user namespaces | The REPL runs and the person is warned at session start, naming the cure. Refusing would send the model back to the shell, which confines nothing; the REPL with that one hole still confines more. Agent; kept by the owner in round 2. |
| Who downloads the build on first use | Whichever of the server's start and the session-start check comes first downloads; the other waits for it; later sessions make no request. This departs from #228's wording that the server's start only runs a build already present: Claude Code starts the server at the same moment as the session's start steps, and on the prototype branch the server was measured starting first. #228's intent holds — the server's start never fails, and when the download lands after the server gave up waiting, the person is told to reconnect it. Agent. |
| Can the published build repl-v0.3.0 be pinned as it stands? | Only if AC12 holds for it: it was built from prototype commit 4ad0023 (its release notes say so), so it qualifies exactly when the sources move without a change that reaches the build, and the launcher shipped beside it, the off switch and the sandbox setting included, passes AC11's checks with it. The design checks this; otherwise a new build is published. Agent. |
| When the server's tests run | When a build is made, before it is published — not on every pull request. AC12 makes any change to the server's sources need a new build, so no source change reaches users untested. The launcher ships beside the build rather than inside it, so AC12 holds it to the same checks with the pinned build; the design chooses where they run. Agent. |
| Does the plugin's local check list build the server? | No: it needs a toolchain not every machine that edits this repository has, and a check that cannot run is worse than one honestly absent. The local list keeps the launcher's syntax and the agreement of AC12. Agent. |
| Profile pages | The language profile and the build-and-test section stop saying the repository has no compiled sources and no build; they say the server's sources are built only by the release pipeline, and that the pipeline runs its test scripts directly, outside the rule that a payload in another language is loaded by a shell script. Agent. |

## Technical constraints

- **Claude Code does not start a plugin's server again for 15 minutes after its start failed** (Claude
  Code's documentation, as cited in #228). A failed start would keep the REPL away long after its cause is
  fixed, so the server's start must never fail.
- **Claude Code gives a server's start a time limit** (its documentation; an environment setting raises
  it), so a download inside the server's start has to give up within it.
- **Claude Code starts a plugin's server and its session-start steps at the same moment** (measured on
  the prototype branch).
- **On Linux the sandbox needs bubblewrap installed**, and on Ubuntu 24.04 and later a one-time AppArmor
  profile for it; an installed bubblewrap can still be refused by its surroundings, as inside a container.
  **Bubblewrap before 0.8.0 cannot forbid a nested user namespace** (0.8.0 is the release that added that
  option, per the prototype's sandbox notes), from which a program could lift the sandbox's read-only
  mounts.
- **The type checker shipped inside each build is under Apache-2.0**: its licence and notice travel
  unchanged inside every archive.
- **A build is published only by the repository's release pipeline, started by a tag pushed to the
  repository.** That tag's push is a push like any other: it follows Claude Code's permission mode, so in
  auto mode the agent makes it on its own and outside auto mode it asks the owner first. The merge stays
  the owner's act.
- **The off switch and the sandbox setting must each reach both the server's start and the session-start
  check** from wherever Claude Code's settings put them; the person sets each once, not once per process.
- **Method pages name no language** (the profile's two-surfaces rule). No page under the method's folders
  gains text naming the REPL's language; the README, the profile pages and the REPL's own folder may.
- **Shipped content raises the plugin's version**, or the install cache never delivers it.

## Acceptance Criteria

| # | Criterion |
|---|-----------|
| AC1 | On macOS (Apple silicon and Intel) and on Linux (x64 and arm64, on glibc- and musl-based systems), with the off switch not set and either the sandbox able to run or the sandbox setting set, a session started after installing the plugin, or after updating an existing install by the README's documented procedure, has the REPL's two operations, with no step by the person beyond, on Linux, either the sandbox's prerequisites the README names or the sandbox setting. |
| AC2 | A script with a type error runs none of its code — nothing it would write is written, no program it would start starts — and the error is reported with its line. A script that type-checks runs, returns the value of its last expression, and what it declares stays available, with its types, to later scripts until the REPL is reset. |
| AC3 | Inside the REPL, with its sandbox on and with the sandbox setting set alike, each of these is refused with its reason before any program starts or any file is touched: a commit or a push on the default branch; a commit or push that skips the repository's own hooks; a commit message carrying a co-author trailer; merging a pull request; a write outside the project or into its version-control folder; a read of a file whose name marks it as holding credentials. Nothing else that pushes or posts is refused: a push to any other branch, and opening, editing, commenting on, reviewing, closing or reopening a pull request or an issue, run, and whether the person is asked first is left to the agent's own rules and Claude Code's permission mode, as for the same command run from the shell. |
| AC4 | Unless the sandbox setting is set, a program the REPL starts is confined as the REPL is: it cannot write outside the project and the REPL's own work folder, cannot write the project's environment and secrets files present when the session starts, cannot read the person's SSH, cloud, GnuPG or netrc credentials, and on Linux with a bubblewrap new enough cannot create a nested user namespace. |
| AC5 | The REPL never runs without its sandbox unless the person chose so with the sandbox setting. Where the sandbox is on and cannot be built, the REPL offers no tools and says why. With the sandbox setting set, it runs, the person is shown nothing, and the model is told at every session's start that the programs the REPL starts are not confined. Whenever it would run without its sandbox for any other reason, the person is told so at that session's start. With a bubblewrap too old to forbid nested user namespaces it runs, and the person is warned at session start with the cure. |
| AC6 | The REPL's server never shows as failed. When the build cannot be had, the platform has no build, the sandbox is on and cannot run, or the off switch is set, the server still connects, offers no tools, and gives the reason; the next session tries again. The rest of the plugin works as before in every one of these cases. |
| AC7 | On a machine with no pinned build in the plugin's data folder and the off switch not set, the first session downloads it once, whichever of the server's start and the session-start check comes first, while the other waits; later sessions make no network request for it. When the download lands after the server gave up waiting, the person is told at that session's start to reconnect the server. |
| AC8 | A downloaded build is unpacked and run only when its checksum equals the one pinned for that platform. When the download fails or the checksum differs, the person sees at that session's start a message naming the address and the reason, the model is given the same notice, and the next session tries again. |
| AC9 | Where the sandbox is on and cannot be built — on Linux without bubblewrap, on Ubuntu 24.04 or later without the AppArmor profile, where an installed bubblewrap is refused by its surroundings, as inside a container, and on macOS — the person sees at session start a message naming what is missing, or what the sandbox reported when the cause is not recognised, and every way out that applies: installing the missing piece where one is named, switching the sandbox off with the sandbox setting, and switching the REPL off with the off switch. The model is given the same notice. |
| AC10 | Where everything is in place and the sandbox setting is not set, the session-start check shows the person nothing and tells the model nothing. The time it adds to a session's start is measured on the platforms available to the task and stated in the pull request. |
| AC11 | No build is published until, on every platform it is published for: each failure in AC8, each Linux case of AC9 on Linux, and the too-old bubblewrap of AC5 have been planted and their messages required to appear; each refusal in AC3 has been shown on that build, and each push and posting command AC3 lets through shown not refused, with the sandbox on and with the sandbox setting set; each confinement in AC4 has been shown holding on that build and shown failing with the sandbox setting set; and with the sandbox setting set the REPL has been shown offering its two operations, nothing shown to the person, and the model's notice required to appear — so none of these can pass because nothing was tested. |
| AC12 | What the plugin ships for the REPL at a version is what was tested together: the pinned build was made from the server sources the plugin carries at that version, and the launcher it carries has passed AC11's checks and the off switch of AC19 with that build. A change to the server's sources or to the launcher that has not been through this is refused by the plugin's own checks. |
| AC13 | Every automatic step and every skill the plugin loaded before still loads; the plugin's install check additionally confirms that the REPL's server and its session-start check load, and fails when either is missing. |
| AC14 | The README tells a reader, before installing: that the REPL is on for every user, and how to switch it off; that its sandbox is on by default, and the sandbox setting that switches it off — that the programs the REPL starts are then not confined, that the REPL's own refusals stay, and that the off switch wins over it; which systems it works on, and that it does not work on Windows; the Linux prerequisites of the sandbox and the one-time Ubuntu 24.04 step; that the first session downloads a build; that programs started inside the REPL can reach the network; that Claude Code's own file permission rules do not apply inside the REPL while its own limits do; each of the plugin's automatic steps that acts on shell calls or file edits and does not act on the REPL's calls, with what the REPL refuses on its own in its place — among them the reading of text written for a person before it is posted, so what the REPL posts to the review surface or the tracker is posted unread; and where to see its state. |
| AC15 | The plugin's whole check list passes on the final tree, and every check that accounts for the whole tree accounts for each of the REPL's files, as examined or as excluded by name with a reason. |
| AC16 | The abandoned first prototype and the folder for prototypes are absent from the tree. |
| AC17 | Each new concept this change adds that the plugin's own files name has its glossary entry, and the session-start check has its entry in the hook inventory. |
| AC18 | In an interactive Claude Code session with the plugin installed from this change, the list of servers shows the REPL's server connected with its two operations. |
| AC19 | With the off switch set in Claude Code's settings, a session's REPL server connects with no tools; nothing is downloaded and no network request is made for the build; and the session-start check shows the person nothing and tells the model nothing, on every platform, whatever is missing and whether or not the sandbox setting is set. With it unset, the REPL behaves as AC1–AC10 state. Every session-start message saying the REPL is unavailable in that session names the off switch. |

## Open questions

- **Intel Macs are checked only under translation on Apple silicon**, in the release pipeline, never on
  Intel hardware. Whether that suffices cannot be known before someone runs it on an Intel Mac; the answer
  changes no part of the approach.
