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
The prototype's operating-system sandbox is not carried over (Out of scope).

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
  pinned build is present, and tells the person and the model what is missing.
- *The REPL's own refusals* — what the REPL refuses inside its own process, before any program starts or
  any file is touched (AC3): its rules on the programs it starts, the limits on where its file functions
  write, and the file names it will not read. Its rules on programs read the command the REPL starts, not
  what that program does once started (Out of scope).
- *The off switch* — one environment variable, set in Claude Code's settings, that switches the REPL off
  for every session those settings apply to.
- *The plugin's automatic steps* — what the plugin runs on its own around the agent's actions: before or
  after a shell call or a file edit, at a session's start, at a turn's end.

**What this task delivers.**

1. **The REPL ships with the plugin, on for every user.** Installing or updating the plugin by the
   documented procedure gives a session the REPL on macOS and Linux, with no setting to switch on and
   nothing else to install.
2. **The REPL's own tool description invites the model to use it in place of the shell**, as it does on
   the prototype branch, and lists what the REPL refuses exactly as AC3 does.
3. **The off switch.** A person who does not want the REPL, or on whose machine it cannot run, turns it
   off with one setting; the REPL then offers nothing, fetches nothing and says nothing (AC19).
4. **No sandbox of its own.** The REPL runs, and runs the programs it starts, without an operating-system
   sandbox, on every platform, so Linux needs nothing installed beyond the plugin. Of the prototype's
   controls it keeps its own refusals (AC3); it gains the off switch, which the prototype did not have.
   It is not a security boundary, and the README says so (AC14).
5. **The REPL lives in a permanent place in the plugin.** The folder for prototypes is gone; the abandoned
   first prototype is deleted; the server, its launcher, its pin, its release pipeline and its tests sit in
   a folder of their own.
6. **The behaviour the prototype showed is kept, and now holds as an obligation** — the type check, the
   refusals, less a push that names every branch and tag it updates, none of them the default branch, and
   every posting command other than a merge, which the REPL no longer refuses (AC3), the server that never fails its start, the session-start
   messages, the checksum on every download (criteria below). The prototype's sandbox is not kept (Out of
   scope).
7. **What the prototype verified only beside the abandoned first prototype keeps being verified.** The
   refusals the REPL's own description promises are exercised against each build before it is published,
   so deleting the first prototype removes no check of the shipped server.
8. **What the plugin ships for the REPL stays tied to what was tested**: the pinned build to the sources
   the plugin carries, and the launcher to the checks run with that build (AC12).
9. **The plugin's own checks pass and see the new parts**: every check that accounts for the whole tree
   accounts for the REPL's files; the install check confirms the server and the session-start check load.
10. **The plugin's own pages describe what it now is**: the README for a person installing it, including
    which of the plugin's automatic steps do not see the REPL's calls, how to switch the REPL off, and
    that the REPL is not a security boundary; this repository's profile (its language profile and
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
- **The REPL's own operating-system sandbox.** The prototype ran the server and every program it starts
  under the system's own confinement on macOS and under bubblewrap on Linux. This task ships none of it:
  no confinement of the programs the REPL starts, which run as programs started from the shell do; nothing
  to install for it on Linux; no setting to switch it off; no message about it. The criteria that stated
  its confinement, its states and its messages — AC4, AC5 and AC9 — are withdrawn with it, and their ids
  are not reused.
- **Stopping a deliberate detour around the REPL's refusals.** Those refusals read only the command the
  REPL itself starts, and judge git's and gh's everyday commands that commit, push or merge, such as git's
  commit and push and gh's merge of a pull request. They judge them in every spelling git and gh themselves
  accept for those commands — an option abbreviated to any unique prefix of its name, and options placed
  before the subcommand — with git or gh named bare, by full path or started through a launcher that takes
  a program and its arguments, such as env, nice or timeout, judged in the folder the REPL can know the
  program runs in. Whatever the started program runs from inside itself
  passes them, since that outer program is all they see: a shell, an interpreter or a script that runs git
  or gh by name, as a shell given a command string that commits without the repository's own hooks does; a
  program that runs git or gh by full path; a git alias that runs a shell command; and a program that
  changes the repository or calls GitHub without git or gh. A launcher that runs git or gh in a folder of
  its own choosing passes them too, such as find running a program in the folder of each file it finds, or
  nsenter given a working folder: the REPL cannot know which repository such a command acts on, so a
  commit it makes in a checkout of the default branch elsewhere is judged in the REPL's own folder. Git's
  and gh's other commands that reach a branch pass them as well, as that launcher does, since the REPL
  cannot know every way a program can reach a branch: git's low-level commands that write to a remote
  without git's push command, such as send-pack; gh's general call to GitHub's API, which can update a
  branch, merge branches or commit a file; and gh's repo sync. The plugin's checks on shell commands miss
  most of the same routes, and git named by full path besides. The one part they catch is a commit or push
  written out by name in the shell command's own text after a space or a separator such as ;, & or |, as
  in a shell given a command string that runs another command and then commits, judged by the branch
  checked out in the folder the shell runs in. What holds against every route, for a branch on the hosting
  service, is that service's own protection of the branch where it is switched on: no spelling of a
  command on the agent's machine gets past it. Closing the routes belongs to #234: a sandbox over the
  whole agent, plus GitHub's own branch rules.
- **Releasing the plugin itself from CI** (#194) and **keeping hook cases as data run in CI** (#227).

## Deferred

- Network allowlist for programs the REPL starts | needs a local proxy, a step of its own | #229 exists
- Instructions on when the model uses the REPL instead of the shell | owner's decision: a later task | separate ticket needed: yes
- The plugin's automatic steps acting on the REPL's calls as on shell calls and file edits, the reading of text before it is posted included | owner's decision: ship with the gap described in the README, close it in a later task | #232 exists
- Stopping a forbidden act whatever program does it: a sandbox over the whole agent, plus GitHub's own branch rules | owner's decision: a separate subject, of which a prototype exists for macOS | #234 exists

## Key decisions

| Question | Decision |
|---|---|
| Ticket | Run as a full task under #164; the pull request closes #164 and #228; no new ticket. Owner, before round 1. |
| On by default? | On for every user, no opt-in setting. Owner, before round 1. |
| Wait for the network allowlist (#229)? | No. Owner, before round 1. |
| Windows | Out of scope; the README states the REPL does not work there. Owner, before round 1. |
| Instructions on when to use the REPL | A later task. Owner, before round 1. |
| The REPL's tool description, and what the plugin's automatic steps see of REPL calls | The tool description keeps inviting the model to use the REPL in place of the shell. The automatic steps that act only on shell calls or file edits — such as the reminder about files that change together, the syntax check of a written shell script, the record of check runs, the guard on searching deployed settings, the guard on a branch comparison that would come back empty, and the reading of text written for a person before it is posted — do not see REPL calls; the REPL refuses some of the same things on its own, such as a commit or push on the default branch (AC3). The README lists each such step and what the REPL refuses in its place; a later task closes the gap. Owner, round 1. |
| What the REPL refuses of version control and posting | What the plugin's checks on shell commands refuse as well — a commit or a push on the default branch, and a commit message carrying a co-author trailer — plus three refusals of its own: a commit or push that skips the repository's own hooks, which the owner was told of and kept; merging a pull request, which stays the owner's act; and a push that does not name every branch and tag it updates (the row below), which #236 brings to the plugin's check on shell commands. It refuses no push that names every branch and tag it updates, none of them the default branch, and no other posting: opening, editing, commenting on, reviewing, closing and reopening a pull request or an issue all run. In Claude Code's auto mode the agent pushes, opens pull requests and creates and edits issues on its own, and a refusal in the REPL breaks that flow. Claude Code approves the REPL as one tool, not command by command, so once the REPL's tool is allowed, a push naming branches other than the default and the postings it lets through run without Claude Code asking, unlike the same command run from the shell, which Claude Code asks about when its settings do not allow it. Whether the agent asks the person first is decided by the agent's own rules and the permission mode; the REPL cannot read the mode and decides nothing about it. The safety is that a commit or push on the default branch, a push that does not name what it updates, and the merge, are refused. What the REPL posts is not read before posting (Out of scope; #232). This replaces the prototype's refusal of every push and every posting command. Owner, round 4, 2026-12-27; that a push to a task branch through the REPL runs without Claude Code asking, outside auto mode too, accepted by the owner, round 6, 2026-12-27: a push to a feature branch needs no confirmation, and the default branch is kept safe by refusing a push to it and the merge. |
| A push that does not name what it updates | Refused in the REPL, in every permission mode, auto mode included: a push naming no branch, bare or naming only the remote; a push of every branch, of every tag, or a mirror of the repository; and a push whose branches are given as a pattern. Such a push updates what git's own configuration or the local branches decide, the default branch among them, and nothing in the command says which. Its reason tells the agent that such a push is made only with the person's permission, in every mode, auto mode included. The REPL cannot know whether the person gave that permission, so it runs none; a permitted one is made outside the REPL. A push that names every branch and tag it updates stays as it was: refused when it updates the default branch, run otherwise. The branch checked out, given by the word git has for it rather than by its name, counts as not named, since the command alone does not say which branch it is (agent's reading of the owner's rule). Owner, round 7, 2026-12-27, translated: "better to forbid the agent an anonymous push"; on a push of every branch or a mirror: "forbid that too — such a push should happen only with the user's permission, even in auto mode". The owner also made such a push an exception to the rule that in auto mode every approval from the person moves to the pull request's review (#235), recorded there and on #236, which makes the protected branches — the default, hotfix and release branches — a project setting. |
| A way to switch the REPL off | One environment variable set in Claude Code's settings switches the REPL off entirely: the server still connects, with no tools, and the session-start check shows the person nothing and tells the model nothing; one line in the README names it. Owner, round 1. |
| What else the off switch stops, and where a person learns of it | A switched-off REPL also downloads nothing and makes no network request. Every session-start message saying the REPL is unavailable names the off switch, so a person who cannot remove the cause learns how to silence the message. Agent. |
| Does the REPL ship its own operating-system sandbox? | No. Nothing but a sandbox over the whole agent stops a direct call of a program, and that is a separate subject (#234, of which a prototype exists for macOS); the REPL's own sandbox was part of the early experiment, not the answer. What stays of the prototype's controls: the REPL's own refusals of AC3, its own file limits among them. The off switch, which the prototype did not have, is new in this task. The README says the REPL is not a security boundary and points to #234. Owner, round 5, 2026-12-27, replacing round 2's decisions on a setting that switched the sandbox off, on that setting beside the off switch and on what a message about a sandbox that cannot be built offers, and the agent's decisions on the setting's name and on a bubblewrap too old to forbid nested user namespaces. |
| What the REPL's refusals cannot see | Recorded as a known limit (Out of scope): they read the command the REPL starts, and only a sandbox over the whole agent stops a direct call (#234). Owner, round 5, 2026-12-27. A launcher that runs git or gh in a folder of its own choosing is among those routes: the REPL cannot know which repository such a command acts on, so it judges the launched program in the folder it can know, and a launcher picking its own folder passes. Agent, in auto mode, 2026-12-27, routing a finding of the approach's second review to the requirements, under the owner's standing view that detours belong to the sandbox over the whole agent (#234). Where the line falls: the refusals judge git's and gh's everyday commands that commit, push or merge, such as git's commit and push and gh's merge of a pull request, in every spelling git and gh themselves accept for those commands — an option abbreviated to any unique prefix of its name, and options placed before the subcommand. Git's low-level commands that write to a remote without git's push command, such as send-pack, gh's general call to GitHub's API, which can update a branch, merge branches or commit a file, and gh's repo sync are not judged: like the launcher picking its own folder, they are routes that pass the refusals, since the REPL cannot know every way a program can reach a branch. For a branch on the hosting service, the service's own protection of it, where switched on, holds against every route. Every refusal the owner decided stands as it was. Agent, in auto mode (#235), 2026-12-27, under the same standing view: each review of the approach found new spellings of a refused act, and a stated line replaces a list that grew every round. |
| Where the REPL lives | A top-level folder of its own, named for the REPL; the design names it. The folder for prototypes is removed. Agent. |
| The abandoned first prototype | Deleted. The behaviour cases that only it carried and that the REPL's tool description promises are kept as checks run against each build before it is published (Scope item 7). Agent. |
| Version raise | A patch raise, as the profile's rule for shipped content requires. Agent. |
| Where the session-start check is registered | The design's call — the plugin's one file of automatic steps or a file of the REPL's own — with one requirement either way: the hook inventory lists it and the install check sees it load. Agent. |
| Who downloads the build on first use | Whichever of the server's start and the session-start check comes first downloads; the other waits for it; later sessions make no request. This departs from #228's wording that the server's start only runs a build already present: Claude Code starts the server at the same moment as the session's start steps, and on the prototype branch the server was measured starting first. #228's intent holds — the server's start never fails, and when the download lands after the server gave up waiting, the person is told to reconnect it. Agent. |
| Can the published build repl-v0.3.0 be pinned as it stands? | Only if AC12 holds for it: it was built from prototype commit 4ad0023 (its release notes say so), so it qualifies exactly when the sources move without a change that reaches the build, and the launcher this task ships beside it, with the off switch this task adds, passes AC11's checks with it. The design checks this; otherwise a new build is published. Agent. |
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
- **The type checker shipped inside each build is under Apache-2.0**: its licence and notice travel
  unchanged inside every archive.
- **A build is published only by the repository's release pipeline, started by a tag pushed to the
  repository.** That tag's push names the tag, so it is a push like any other that names what it updates:
  whether the owner is asked first is the agent's own rules and Claude Code's permission mode, so in auto
  mode the agent makes it on its own and outside auto mode it asks the owner first. The merge stays the
  owner's act.
- **The off switch must reach both the server's start and the session-start check** from wherever Claude
  Code's settings put it; the person sets it once, not once per process.
- **Method pages name no language** (the profile's two-surfaces rule). No page under the method's folders
  gains text naming the REPL's language; the README, the profile pages and the REPL's own folder may.
- **Shipped content raises the plugin's version**, or the install cache never delivers it.

## Acceptance Criteria

| # | Criterion |
|---|-----------|
| AC1 | On macOS (Apple silicon and Intel) and on Linux (x64 and arm64, on glibc- and musl-based systems), with the off switch not set, a session started after installing the plugin, or after updating an existing install by the README's documented procedure, has the REPL's two operations, with no step by the person and nothing installed beyond the plugin. |
| AC2 | A script with a type error runs none of its code — nothing it would write is written, no program it would start starts — and the error is reported with its line. A script that type-checks runs, returns the value of its last expression, and what it declares stays available, with its types, to later scripts until the REPL is reset. |
| AC3 | Inside the REPL, each of these is refused with its reason before any program starts or any file is touched: a commit or a push on the default branch; a push that does not name every branch and tag it updates — one naming no branch, one pushing every branch, every tag or a mirror of the repository, one giving its branches as a pattern — in every permission mode, auto mode included, with a reason telling the agent that such a push is made only with the person's permission; a commit or push that skips the repository's own hooks; a commit message carrying a co-author trailer; merging a pull request; a write outside the project or into its version-control folder; a read of a file whose name marks it as holding credentials. Each refusal of a command judges git's and gh's everyday commands that commit, push or merge, in every spelling git and gh themselves accept for those commands — an option abbreviated to any unique prefix of its name, options placed before the subcommand — and holds whether the command names its program bare, by its full path, or through a launcher that takes a program and its arguments and starts it, such as env, nice or timeout, and is judged in the folder the REPL can know the program runs in; a shell or an interpreter given a command string is not such a launcher, nor is a launcher that picks the folder the program runs in, and git's and gh's other commands that reach a branch — git's low-level commands that write to a remote without its push command, gh's general call to GitHub's API, gh's repo sync — are not judged (Out of scope). Nothing else that pushes or posts is refused: a push that names every branch and tag it updates, none of them the default branch, and opening, editing, commenting on, reviewing, closing or reopening a pull request or an issue, run. Once the REPL's tool is allowed, these run without Claude Code asking, since Claude Code approves the REPL as one tool and not command by command; whether the agent asks the person first is left to the agent's own rules and the permission mode. What keeps the default branch safe is that a commit or push on it, a push that does not name what it updates, and the merge, are refused. |
| AC6 | The REPL's server never shows as failed. When the build cannot be had or the platform has no build, the server still connects, offers no tools, and gives the reason; the next session tries again. With the off switch set, the server connects with no tools and gives no reason (AC19). The rest of the plugin works as before in every one of these cases. |
| AC7 | On a machine with no pinned build in the plugin's data folder and the off switch not set, the first session downloads it once, whichever of the server's start and the session-start check comes first, while the other waits; later sessions make no network request for it. When the download lands after the server gave up waiting, the person is told at that session's start to reconnect the server. |
| AC8 | A downloaded build is unpacked and run only when its checksum equals the one pinned for that platform. When the download fails or the checksum differs, the person sees at that session's start a message naming the address and the reason, the model is given the same notice, and the next session tries again. |
| AC10 | Where everything is in place, the session-start check shows the person nothing and tells the model nothing. The time it adds to a session's start is measured on the platforms available to the task and stated in the pull request. |
| AC11 | No build is published until, on every platform it is published for: each failure in AC8 has been planted and its message required to appear; and each refusal in AC3 has been shown on that build, a refused command in every form of naming its program AC3 lists, and each push and posting command AC3 lets through shown not refused — so none of these can pass because nothing was tested. |
| AC12 | What the plugin ships for the REPL at a version is what was tested together: the pinned build was made from the server sources the plugin carries at that version, and the launcher it carries has passed AC11's checks and the off switch of AC19 with that build. A change to the server's sources or to the launcher that has not been through this is refused by the plugin's own checks. |
| AC13 | Every automatic step and every skill the plugin loaded before still loads; the plugin's install check additionally confirms that the REPL's server and its session-start check load, and fails when either is missing. |
| AC14 | The README tells a reader, before installing: that the REPL is on for every user, and how to switch it off; that the REPL is not a security boundary — the programs it starts are not confined, as programs started from the shell are not, and its refusals read only the command it starts, so a deliberate detour passes them — with a pointer to #234, the sandbox over the whole agent; which systems it works on, and that it does not work on Windows; that the first session downloads a build; that programs started inside the REPL can reach the network; that Claude Code's own file permission rules do not apply inside the REPL while its own limits do; that Claude Code's permission rules for shell commands do not reach the commands the REPL starts: once the REPL's tool is allowed, a push that names every branch and tag it updates, none of them the default branch, and the posting commands the REPL lets through run without Claude Code asking, whether the agent asks the person first is the agent's own rules and the permission mode, a push that does not name every branch and tag it updates is refused in every mode, auto mode included, and is made only with the person's permission, and what keeps the default branch safe is that a commit or push on it, a push that does not name what it updates, and the merge, are refused; each of the plugin's automatic steps that acts on shell calls or file edits and does not act on the REPL's calls, with what the REPL refuses on its own in its place — among them the reading of text written for a person before it is posted, so what the REPL posts to the review surface or the tracker is posted unread; and where to see its state. |
| AC15 | The plugin's whole check list passes on the final tree, and every check that accounts for the whole tree accounts for each of the REPL's files, as examined or as excluded by name with a reason. |
| AC16 | The abandoned first prototype and the folder for prototypes are absent from the tree. |
| AC17 | Each new concept this change adds that the plugin's own files name has its glossary entry, and the session-start check has its entry in the hook inventory. |
| AC18 | In an interactive Claude Code session with the plugin installed from this change, the list of servers shows the REPL's server connected with its two operations. |
| AC19 | With the off switch set in Claude Code's settings, a session's REPL server connects with no tools; nothing is downloaded and no network request is made for the build; and the session-start check shows the person nothing and tells the model nothing, on every platform, whatever is missing. With it unset, the REPL behaves as AC1–AC10 state. Every session-start message saying the REPL is unavailable in that session names the off switch. |

## Open questions

- **Intel Macs are checked only under translation on Apple silicon**, in the release pipeline, never on
  Intel hardware. Whether that suffices cannot be known before someone runs it on an Intel Mac; the answer
  changes no part of the approach.
