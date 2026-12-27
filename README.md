# agent-harness

Multiagentic workflow harness — a Claude Code **plugin** carrying a spec workflow for each task, a reactive
bugfix loop, skeptical review subagents, and enforcement hooks. Install it once, use it in every project;
each project keeps its own context.

Everything in the plugin is **tool-neutral**: git + GitHub for VCS and review, `%PLACEHOLDER%` tokens for
the build, test, format and lint commands each project fills in.

## The REPL

The plugin adds an MCP server, `repl`, whose tool runs TypeScript the agent writes: type-checked before it
runs, with its variables kept from one call to the next, starting programs with no shell in between. What a
reader should know before installing:

- **It is on for every user.** To switch it off, set `HARNESS_REPL_OFF` to `1` in the `env` section of
  Claude Code's settings (`~/.claude/settings.json`, or `.claude/settings.json` in the project): the server
  then connects with no tool, nothing is downloaded, and the session-start check says nothing.
- **It is not a security boundary.** The programs it starts are not confined, as programs started from the
  shell are not. Its refusals read only the command it starts, so a deliberate detour passes them — among
  them a launcher that runs git or gh in a folder of its own choosing, git's low-level commands that write
  to a remote, `gh api` and `gh repo sync`. A sandbox over the whole agent is
  [#234](https://github.com/JeriC4o/agent-harness/issues/234).
- **It works on macOS and Linux**, arm64 and x64 each. **It does not work on Windows.**
- **The first session downloads a build**, about 13 MB, from the GitHub release the plugin pins, checks its
  SHA-256 and keeps it in the plugin's data folder; later sessions make no request. When a session starts, a
  check makes sure the build is there and complete: it prints nothing when it is, and otherwise says what is
  missing, what cures it, and how to switch the REPL off.
- **Programs started inside the REPL can reach the network**; limiting that is
  [#229](https://github.com/JeriC4o/agent-harness/issues/229).
- **Claude Code's file permission rules do not apply inside the REPL; its own limits do.** Its file
  functions refuse a write outside the project or into its `.git` folder, and a read of a file whose name
  marks it as holding credentials (`.env`, `.env.*`, `secrets.json`, `*.keys`, a path containing
  `Secrets`). The programs it starts are not held to these limits.
- **Its state is in `/mcp`**, where a server that started before its download finished is reconnected.

### What it refuses of version control and posting

Five acts are refused with their reason before any program starts:

1. a commit on the default branch, judged by the branch checked out, and a push naming the default branch
   among the branches it updates;
2. a push that does not name every branch and tag it updates: one naming no branch, pushing every branch,
   every tag or a mirror, giving a pattern or git's matching form `:`, or naming the branch checked out only
   as `HEAD` or `@`. A push that names its branches counts as one of these when git's settings decide what
   it updates: a push mapping for the remote (`remote.<name>.push`) or `push.default=upstream`, unless each
   branch is named with its destination, as `feat:feat`; and `push.followTags`, `push.recurseSubmodules` or
   `submodule.recurse`, unless switched off for the push. Such a push is refused in every permission mode,
   auto mode included, and is made only with the person's permission, outside the REPL;
3. a commit or a push that skips the repository's own hooks;
4. a commit message carrying a `Co-authored-by` trailer;
5. merging a pull request.

The refusals judge git's and gh's everyday commands that commit, push or merge, in every spelling git and
gh accept — an option shortened to a unique prefix, options before the subcommand, an alias — whether the
program is named bare, by its full path or after a launcher such as `env`, `nice` or `timeout`. Every word
naming git or gh is judged, so a command that only carries such words is too: `echo git push origin main`
is refused as that push would be.

**The default branch** is the one the `Default branch` row of the project's `AGENTS.md` § VCS names.
Without that row: in a project the plugin does not manage — one with neither an `AGENTS.md` nor an
`ai-docs/` folder — no branch is judged; elsewhere the branch `origin/HEAD` names is taken, and where there
is none either, the commit or push runs and the answer says no default branch is known and how to name one.

**Every other push and posting runs**: a push that names every branch and tag it updates, none of them the
default branch, and opening, editing, commenting on, reviewing, closing and reopening a pull request or an
issue.

**Claude Code's permission rules for shell commands do not reach the commands the REPL starts.** Claude
Code approves the REPL as one tool, not command by command: once its tool is allowed, such a push and those
postings run without Claude Code asking. Whether the agent asks the person first is the agent's own rules
and the permission mode. A push that does not name every branch and tag it updates is refused in every
mode, auto mode included, and is made only with the person's permission. Among the commands the refusals
judge, what keeps the default branch safe is that a commit or push on it, a push that does not name what it
updates, and the merge are refused; against every route, the known ones included, a branch on the hosting
service is kept by the service's own protection of it, where switched on.

### The plugin's automatic steps the REPL's calls pass by

The plugin's automatic steps on shell calls (`Bash`) and on file edits (`Edit|Write`, `Write|Edit`) in
[`hooks/hooks.json`](hooks/hooks.json) do not act on the REPL's calls; the steps on every tool call, the
loop detector's, do. [#232](https://github.com/JeriC4o/agent-harness/issues/232) closes the gap. Until then:

| Automatic step | On a shell call or a file edit | In the REPL |
|---|---|---|
| `branch-protection` | refuses a commit or push on the default branch | refused on its own (act 1) |
| `co-authored-by` | refuses a co-author trailer in a commit message | refused on its own (act 4) |
| `plain-words`, a post | reads text for a person before a posting command runs | no counterpart: what the REPL posts to the review surface or the tracker is posted unread |
| broad `find` / `grep -r` over `$HOME` | refuses the search | no counterpart |
| `config-search-gate` | refuses a search whose file filter can match deployed configuration | no counterpart |
| `diff-range-guard` | refuses a branch comparison that would come back empty | no counterpart |
| `result-masking` | refuses a check's failure hidden behind another command | no counterpart |
| `auto-stage-learnings` | reports Learning Log changes when a commit runs | no counterpart |
| `gate-record` | records a check's run with the state of the files it ran on | no counterpart |
| the plan-invariants guard | asks before some edits of the pages that make a plan section required | no counterpart |
| `propagation-rule-reminder` | names the files that change together with the one edited | no counterpart |
| `archive-protection-reminder` | says a new Learning Log entry comes back out while the log is off | no counterpart |
| `learnings-append-check` | says the same after the edit | no counterpart |
| `sh-syntax-check` | refuses a written shell script that no longer parses | no counterpart |

How the REPL is built, released and pinned: [`repl/README.md`](repl/README.md).

## Install

One-time, per machine:

```bash
/plugin marketplace add JeriC4o/agent-harness
/plugin install harness@agent-harness
```

Skills are namespaced by plugin, so they are invoked as `/harness:task`, `/harness:bugfix`, and so on.

Choose the scope deliberately:

| Scope | Command | Use when |
|---|---|---|
| User | `claude plugin install harness@agent-harness --scope user` | You work across many repos. Hooks that presuppose a harness profile no-op in repos without one, so this is safe. |
| Project | `claude plugin install harness@agent-harness --scope project` | You want the choice committed in `.claude/settings.json` so your team inherits it. |

To pin a version instead of tracking `main`: `/plugin marketplace add JeriC4o/agent-harness@v0.1.0`.

**Requires:** `git`, `gh` (authenticated — `gh auth login`), and `jq`.

## Set up a project

Run once per repo, from the repo root:

```
/harness:harness-init
```

It scaffolds the **profile half** — `AGENTS.md`, `ai-docs/context.md`, the plans/learnings directories,
`.claude/settings.json`, and a `.gitignore` block — then walks you through resolving the commands the
workflow needs, and registers the project in `~/.claude/harness/registry.json`.

Three things it does deliberately:

- **It never overwrites an existing file.** Re-running it on an already-set-up repo is an upgrade, not a
  reset: your hand-edited `AGENTS.md` survives, and a flag you omit does not wipe a value it recorded earlier.
- **It makes you *run* each command before recording it.** A `%BUILD_CMD%` that was guessed and never
  executed is the exact defect the review agents reject, so the setup refuses to invent one.
- **`--scope local` opts a repo out** of any future cross-project learning sweep — use it for client work.

Then fill in what only you know: the overview paragraph and the domain entities in `ai-docs/context.md`.
Leave the rest as placeholders; `/harness:task` appends entities as it discovers them, which beats a cold guess.

**Declare how you merge.** The `Merge style` row of `AGENTS.md` § VCS says how a human merges a pull
request: `squash`, the default the setup writes, or `merge-commit`, which keeps every commit. No row, or any
other value, reads as `squash`. It matters in one place: when a task starts on a leftover progress file
and the hosting site cannot say whether that work merged, `merge-commit` lets the default branch's history
answer, and `squash` has you asked.

**Declare what posts.** The plain-words check reads what the agent writes to you — a question before you
see it, a pull request's description, an issue text or a comment before it is posted, and the chat when a
turn ends — for harness names you would have to look up, and has the agent say the same thing in plain
words. Which commands post text is the `Posting commands` row of `AGENTS.md` § VCS: the setup writes the
`gh` commands that create, edit, comment on, review, close or reopen a pull request or an issue, each text
flag in its long and its short spelling; list your own if you post elsewhere, or write `none`. Without the
row — a project set up before it existed has none — posts go unchecked, and you are told so once a session.

**Commits need no prompt; pushes do.** A workflow commits on the task branch without asking, and asks
before pushing or opening a pull request. The scaffolded `.claude/settings.json` lets committing and
staging named files run without a permission prompt; staging or committing everything at once still
prompts wherever its ask list names the spelling. The host applies a project's own allow entries only once
you have trusted the workspace. A project set up by an earlier version keeps the host's prompt before each
commit until its own settings allow committing and staging named files — the setup never overwrites that
file.

Prefer to do it by hand? Copy `templates/project/` into the repo root, replace `%PROJECT_NAME%`, fill the
`§ Build & Test` table in `AGENTS.md`, and append `gitignore.snippet` to your `.gitignore`.

## Daily use

| You want to… | Run |
|---|---|
| Build a feature properly | `/harness:task <ticket-key or description>` — interview → spec → design → review → implement → verify → self-review → commit |
| Fix something broken | `/harness:bugfix <what is wrong>` — reproduces and writes a failing test *before* touching the fix |
| Plan without building | `/harness:interview` — produces a spec, parks it in `ai-docs/plans/deferred/` |
| Review a whole branch | `/harness:project-review` |
| Clean up after a merge | `/harness:pr-merged` — from the merged branch |
| Check the profile is still sound | `/harness:ai-audit project` — placeholders, dead commands, registry, gitignore |
| Turn repeated corrections into rules | `/harness:improve` — switched off for now |
| Audit the instruction files themselves | `/harness:ai-audit` |
| See where a session's tokens went | `scripts/trace-tokens.sh <session.jsonl>` — per-turn and per-skill spend |
| Find out why a run went in circles | `/harness:inspect` — loops, gates re-run with nothing changed, review rounds that burned their cap |
| Check the ticket tail is not outrunning delivery | `scripts/backlog-metrics.sh` — tickets opened per PR merged, and whether they arrive in bursts or as a drip |
| Report a harness defect from the project that hit it | `/harness:report-defect` — drafts a report, runs it through the redaction gate, and files it upstream only after you approve the text |

What accumulates in the repo as you work: specs and designs in `ai-docs/plans/` (moved to `done/` on
completion). **The learning log is switched off**: agents no longer record their mistakes in
`ai-docs/learnings/`, and no rule is made from the records already there. They stay where they are.

### Where the tokens went

```bash
${CLAUDE_PLUGIN_ROOT}/scripts/trace-tokens.sh "$(ls -t ~/.claude/projects/*/*.jsonl | head -1)" --top 10
```

Reads a session transcript and reports spend per turn and per skill. **Three numbers, never one:**
`fresh` (input + output) is what the work cost; `cache_read` is context re-read volume, which is a
*loop* signal rather than a cost signal — on a real session it ran 150M against 580k fresh, so
summing them into a single "tokens" figure buries everything actionable; `cache_creation` is what was
paid to fill the cache.

Two things it does that reading the transcript naively does not. It **deduplicates by `message.id`** —
one API message is written as several JSONL lines, one per content block, and every line repeats the
full usage object (measured: 1,021 lines for 558 messages, a ~45% overcount). And it reads
**`<session-id>/subagents/*.jsonl`**, which is where subagent spend actually lives; the session file
itself is 100% `isSidechain: false`, so a tracer that reads only it reports subagent cost as zero —
making a turn that spawned five agents look cheap exactly when it was expensive.

The unit is a **turn**, not an inferred "workflow stage". Both stage models were tried against a real
session and both failed: ending a skill's span at the next human turn dumped 95% of spend into
"(no skill)", because the user answering `/task`'s own questions ended the stage; ending it at the next
skill invocation instead let one skill absorb 392 messages of unrelated later work. A turn boundary is
the one thing here that is not a guess. Skill labels come from the runtime's own attribution, which is
exact but sparse, so the untagged remainder of the *same turn* is reported separately as `carried` —
an inference is never printed as a measurement.

It emits counts, skill names, timestamps and agent ids only — never transcript content.

### Why a run went in circles

```bash
/harness:inspect            # or: /harness:inspect <session.jsonl>
```

Reads a finished session and reports where the **harness** misbehaved — as opposed to `/harness:ai-audit`,
which reads what the instructions *say*, and `self-review`, which reads a diff. A rule can be perfectly
written, perfectly propagated, and still send the agent round in circles; that defect is invisible to both
and visible here.

`scripts/session-events.sh` reduces the transcript to an event stream — tool name, one-way argument
fingerprint, turn, skill, error flag — so the `inspector` agent starts from a few hundred lines instead of
thousands. It then reads the run itself where those lines point: whether a repetition was a loop or a retry
depends on what happened in between, and that is in the transcript rather than in the counts.

`scripts/loop-metrics.sh --for <session.jsonl>` adds the other half — what the live loop cascade saw and
decided *while the session ran*. Without it the inspector re-derives everything from scratch and cannot tell
a detector hit from a detector miss, which is the only feedback the thresholds ever get. It is also a wider
view: the ledger records calls made inside spawned agents, whose transcripts the reduction pass never opens.
Its `gates` block counts the gate record's two signals for the session: a check re-run over an unchanged
tree, and one check answering both ways about one unchanged artefact.

`scripts/human-findings.sh` counts what a person raised after the automated review passed — each comment
posted on the pull request and each fix commit pushed after it opened. Version bumps and merge commits are
excluded, and so is a commit made by the since-removed last step of a task, which a pull request merged
before that step was retired may still carry. Push times come from the hosting site's push-activity record, never from commit
dates, and a pull request older than that record's reach is reported as not computable rather than as
zero. `/harness:inspect` runs it for the session's branch; it also runs on demand:

```bash
${CLAUDE_PLUGIN_ROOT}/scripts/human-findings.sh --pr <n>
${CLAUDE_PLUGIN_ROOT}/scripts/human-findings.sh --merged --limit 30   # tally; says when it is partial
```

It needs `gh` and the `**Version-bump paths:**` line in `ai-docs/context.md`.

**Loop-shaped is not loop.** Every repetition signature carries a *time* qualifier (the repeats fall inside
one window); `repeated-tool-call` also carries a *state* qualifier (no `Edit`/`Write` in between — re-running
a gate after changing a file is the workflow working). Every repetition row reports which qualifiers
actually ran on it and at what threshold, so a reader never has to assume — the depth, deferral and
step-regression signatures carry no such fields, because no qualifier beyond their own detection rule
applies to them. Thresholds were calibrated against real sessions rather than guessed: the depth factor
defaults to 5× the median turn because 3× flagged one turn in five, which is a list nobody reads.

Two things it will tell you that a quieter tool would not. **A signature that could not run says so** — the
`current_step` checks need progress-file writes, and a session without them reports `unavailable`, never a
silent zero, because a silent zero is indistinguishable from clean. And **the inspector proposes, it never
edits**: each confirmed defect comes with a proposed fix, and an approved one goes into a ticket or through
`/harness:report-defect`. Fixing the rule in the same breath as judging it is grading your own work.

### Is the backlog growing faster than the work ships

```bash
${CLAUDE_PLUGIN_ROOT}/scripts/backlog-metrics.sh
```

An agent that cannot make a task converge has a cheap way out: file a ticket and move on. Deferring costs
less than admitting the thing did not work, so the tail grows.

The difficulty is that **a growing backlog is also what a healthy project start looks like** — scope
genuinely expands as the work is understood. Growth alone therefore means nothing, so four signals are
reported rather than one score:

| Signal | Deferral | Healthy scope growth |
|---|---|---|
| **ratio** — tickets opened per PR merged | sustained above 1 | below 1 |
| **cadence** — bursts vs drip | filed one at a time, during implementation | filed together, in a planning pass |
| **age** — median age of the open tail | only climbs | churns |
| **volume** — opened vs closed | opened only | both move |

The session-side companion is `deferral-candidate` in `/harness:inspect`, which flags a ticket filed from
inside a turn that had already gone round and round. This script sees whether that has become the habit.

It prints no verdict and no score. Deferral is a **shape over time**, and a single run is a snapshot that
cannot tell parking work from week one of a project — every run says so in its own output.

## Update

Moving an installed copy to a newer version takes **two** commands, in this order:

```bash
claude plugin marketplace update agent-harness
claude plugin update harness@agent-harness
```

The first refreshes this machine's local copy of the marketplace catalog; the second is the one that
moves the installed copy.

**`claude plugin install` is not an upgrade path.** Against an existing installation it short-circuits,
prints `✔ Plugin "harness@agent-harness" is already installed (scope: user)`, and exits 0 — a success
message with the installed copy untouched. `claude plugin marketplace update` on its own refreshes catalog
metadata and nothing else. Run together they read like an upgrade and are not one.

`update` applies to the scope you installed into and defaults to `user`. If you installed with
`--scope project`, pass `--scope project` here too.

**Then start a *new* session.** Two different things get called "restarting", and only one of them
picks up a new plugin version:

| What you do | What it picks up |
|---|---|
| Resume a session (`claude --resume`) | your **project profile** — `AGENTS.md`, `ai-docs/` — re-read on resume |
| Start a **new** session | the **plugin** — skills, agents and hooks, at the newly installed version |

A resumed session keeps the plugin version it started with, however many times it re-reads your project
files. `claude plugin list` reports the new version as soon as the update lands — but that is a statement
about the cache on disk, not about the session you are sitting in. The only confirmation that a session
is running the new version is that the session was started after the update.

Your project profile is untouched by an update — it lives in your repo, not in the plugin. If a new
harness version adds template files, `/harness:harness-init` picks them up on a re-run without disturbing
anything you have edited.


## The split: method vs profile

| | Ships with the plugin | Supplied by each project |
|---|---|---|
| **What** | How to work: workflow steps, review checklists, search discipline, Learning Log contract | What is true here: build commands, language, domain entities, permissions |
| **Where** | `docs/`, `skills/`, `agents/`, `rules/`, `hooks/` | `AGENTS.md`, `ai-docs/context.md` |
| **Referenced as** | `${CLAUDE_PLUGIN_ROOT}/docs/…` | repo-relative `ai-docs/…` |

That second row is the whole trick. Method paths are absolute-by-variable, so they resolve wherever the
plugin is installed; data paths are repo-relative, so they resolve against **whichever project is open**.
A globally-installed skill writing `ai-docs/learnings/<user>-<branch>.md` therefore writes into the
current project — **per-project learning is a property of the addressing, not a feature to build.**

## Layout

```text
.claude-plugin/
  plugin.json              manifest
  marketplace.json         this repo as its own marketplace
skills/<name>/SKILL.md     the 9 workflows below
agents/<name>.md           the 8 subagents
rules/ast-index.md         code-search hierarchy, inherited verbatim by subagents
hooks/hooks.json           the hook registrations (hooks/lib/ holds the shared guard)
repl/                      the REPL server: launcher, build pin, sources and release checks
scripts/                   utility scripts shared by more than one skill
docs/
  agents-method.md         the method rule surface, read at session start
  workflow.md              git/GitHub command map, PR shape, reading a test result
  code-style.md            language-neutral code style
  doc-convention.md        when a doc-comment is written, and its shape
  templates/               canonical .progress.md and Learning Log entry formats
templates/project/         what a consuming project gets scaffolded with
ai-docs/                   this repo's own profile + plan/learning data
.github/workflows/         the REPL's release pipeline
```

## Workflows

| Skill | What it does |
|---|---|
| `/harness:task` | The full loop: interview → spec → design → design-review → implement → verify → self-review → commit. Steps are strictly ordered. |
| `/harness:bugfix` | Reactive: trace → root cause → failing test → fix → self-review. Test before fix, always. |
| `/harness:interview` | Requirements interview that produces the spec. Invoked by `/harness:task`, or standalone for spec-only work. |
| `/harness:context-reset` | Group handoff for large tasks, and the compaction-recovery protocol every orchestrator re-enters through. |
| `/harness:project-review` | Whole-repository review: findings table → fix loop → self-review until APPROVE. |
| `/harness:pr-merged` | Post-merge cleanup: switch to the default branch, pull, drop the branch's progress files, delete the branch. |
| `/harness:improve` | **Switched off: says so and stops.** When on: folds merged learning files into the archive, finds repeating corrections, proposes rule escalations — and drafts promotion candidates for lessons that are about the method. |
| `/harness:improve-global` | **Switched off: says so and stops.** When on, run in the harness repo: sweeps candidates across every registered project and promotes a rule once ≥2 of them hit it. |
| `/harness:ai-audit [global\|project]` | Audits an instruction surface: `global` checks the harness method files; `project` checks your profile — unresolved placeholders, commands that do not resolve, registry coherence, candidate hygiene, gitignore coverage. Detects the surface if you omit it. |
| `/harness:harness-init` | Scaffolds the project profile and registers the repo. Run once per project; idempotent. |
| `/harness:report-defect` | Files a defect in the *harness* from the project that hit it: drafts a report into `ai-docs/feedback/`, runs it through `check-candidate.sh --mode report`, shows it to you, and only then files it against the repository named in the installed manifest — so a fork files against itself. A local ledger stops the same defect being filed twice. |
| `/harness:inspect` | Reads a finished session and reports where the harness wasted effort — loops, gates re-run without a state change, review rounds that burned their cap. Proposes fixes; never edits an instruction file. |

Subagents, all ten: `spec-writer`, `design`, `design-review`, `self-review`, `review-findings`,
`self-improve`, `learnings-escalation-audit`, `inspector`, `fix-scout`, `fix-apply`. Re-derive with
`ls agents/*.md` rather than trusting this line — the install smoke gate asserts the installed list covers
every agent the tree ships, so a stale count here is invisible to it.

### What `/harness:task` actually looks like

The table above calls it a loop with ordered steps, which is true and hides the shape. It is **two nested
loops plus re-entrant amendment paths**, and the paths are where a human decides. Each step that writes a
file the pull request carries commits it, without asking, before it is marked done; under a squash merge
that step history stays on the branch and in the pull request, and the default branch receives one commit.

```mermaid
flowchart TD
    S0["Step 0 · branch"] --> S15["Steps 1-5 · interview → spec"]
    S15 --> S6["Step 6 · design<br/>the design, for you to review<br/>the working plan, for the agents"]
    S6 --> S7{"Step 7 · design-review"}
    S7 -->|"ITERATE · cap 3"| S6
    S7 -->|STOP| OUT1["surface the verdict · do not start work"]
    S7 -->|"GO + notes"| WB["notes written back INTO the design<br/>or the working plan"]
    WB --> FZ["plan freeze<br/>the design's approval stamp,<br/>committed with a Plan-Freeze trailer"]
    FZ --> Q["one question: push the plan,<br/>confirm the approach"]
    Q --> ANS{"you read the design<br/>and answer"}
    ANS -.->|"no, with the reason"| S6
    ANS -->|yes| S8["Step 8 · implement<br/>one agent per group from the working plan,<br/>each entered through /harness:context-reset"]
    S8 --> S9["Step 9 · verify<br/>gates + a covering check per criterion"]
    S9 --> S95["Step 9.5 · documentation"]
    S95 --> S10{"Step 10 · self-review"}
    S10 -->|APPROVE| S12["Step 12 · plans to done/<br/>gates → commit → push → PR"]
    S10 -->|"REJECT · cap 3"| S11["Step 11 · fix round"]
    S11 --> S10

    S8 -.->|"divergence does NOT<br/>break the approach"| CIP["design corrected in place<br/>after the group's code exists"]
    CIP -.-> S8
    S8 -.->|"divergence breaks the approach,<br/>user approves the rebuild"| AMD["design amendment"]
    S11 -.->|"design sentence: breaks the approach,<br/>or another plan's design"| AMD
    AMD -.-> S6
    S11 -.->|"finding's subject is<br/>a spec sentence"| AMS["spec amendment<br/>author approves it"]
    AMS -.->|"approach changed"| S6
    AMS -.->|"approach unchanged"| S11
```

Four things the one-line description leaves out.

**The design is written for you; the working plan is not.** The design carries the approach, the key
decisions with the alternatives they rejected, a diagram, the risks and what the change builds, aimed at
5,000 characters. The subtasks, their order and the files each one edits go into the task's local progress
file and are never committed. After review approves, the plan is frozen in a commit of its own; then one
question asks to push it and confirm the approach (with no remote, only to confirm), links the design and
states its measured length. Implementation waits for your "yes"; a "no" with a reason sends the approach
back to be redesigned, and the refused freeze stays in the branch's history. A task begun before this
split keeps the shape it started in.

**A cap bounds the loop, not the gate.** `ITERATE` and `REJECT` each stop at three rounds. When a cap burns,
the open findings go to the author and the loop ends — but fixes made afterwards still get one review pass.
So three rounds means "three rounds, then a human decides, then one more pass", never "stop checking".

**The dotted edges are the only places the flow turns.** A divergence from the frozen design that keeps the
agreed approach is corrected in the design in place, and nobody is asked; one that breaks it, and a finding
whose subject is a sentence in the spec, stop for a human decision. A finding is routed by its **subject**,
not by where its fix would land — choosing the remedy first is what defeats that routing.

**Step 11 is not a step.** It is a sequence of steps with a mechanical check in the middle, and the
orchestrator never applies a fix in its own context:

```mermaid
flowchart LR
    B["round baseline"] --> P["fix-scout writes<br/>the round's plan"]
    P --> G{"fix-plan check"}
    G -->|REFUSE| P
    G -->|ESCALATE| AU["author decides<br/>on the declared size"]
    AU --> G
    G -->|"ROUTE-SPEC<br/>ROUTE-DESIGN"| AM["amendment<br/>no fix agent runs"]
    G -->|PASS| AP["fix-apply<br/>fix rows only"]
    AP --> ML["micro-loop · mechanical check,<br/>one bounded question, record"]
    ML -->|DIVERGE| AP
    ML -->|MATCH| C["design corrected in place<br/>once per round, skipped when<br/>no row asks for a correction"]
    C --> R["back to the review pass"]
```

The correction runs **after** the apply and the micro-loop because it describes code that exists — written
first, it would be false again one re-fix later. One pass corrects every design item the round's
`correction:` rows name, and the round's review then rules on that change against the plan's freeze.

## Releasing

The plugin cache is keyed by **version**, so an installed copy only refreshes when
`.claude-plugin/plugin.json` carries a version it has not seen. A fix shipped without a bump reaches
nobody — `/plugin marketplace update` will refresh the marketplace metadata, report success, and leave the
old installed copy in place.

**Bump the patch version in the same PR as any change to plugin-loaded content** — `skills/`, `agents/`,
`rules/`, `hooks/`, `docs/`, `scripts/`, `templates/`, `repl/`. A change confined to `README.md` or `ai-docs/`
(this repo's own profile) does not ship to consumers and needs no bump.

`scripts/check-release.sh` holds a branch to this. It reads what the branch changed from its fork point —
the newest commit it shares with the default branch — to the working tree, so the default branch moving on
never needs a rebase, and a new file not yet added counts unless git ignores it. It requires the version to
be above the one on the default branch's tip, each dot-separated field compared as a number. The default
branch is the one `AGENTS.md` § VCS names. A shallow clone, a base the clone lacks, and a remote whose
record of its default branch names another branch are each a could-not-run naming the command that cures
it, never a pass; so is a missing `jq` when there are versions to compare.

Consumers update with the procedure in [§ Update](README.md#update): `claude plugin update`, then a new session.

## Developing the harness itself

This repo consumes its own method file directly ([`docs/agents-method.md`](docs/agents-method.md)) rather
than through an install, so edits take effect without reinstalling. To exercise it as a real plugin:

```bash
claude --plugin-dir /Users/jc/projects/agent-harness
```

The check list builds nothing; the REPL server is built only by its release pipeline
([`repl/README.md`](repl/README.md)). `bash scripts/run-checks.sh` runs the whole pre-commit check list in one call and
reports a verdict per member, counting a member that could not run apart from one that failed, and ends
with findings over could-not-run over clean (exit 1, 2, 0); it derives the suite list from the tree and cross-checks it against the
list `AGENTS.md` names — in both directions, for the test suites and for every structural check that
section spells as a script invocation — so a script-backed gate can be neither documented and never
wired in, nor wired in and never documented. The
gate is eleven structural checks — JSON manifests parse, every relative link and
anchor resolves, every `${CLAUDE_PLUGIN_ROOT}` path exists, `bash -n` on every script, this README
documents an update procedure that actually updates, the propagation reminder's path patterns still agree
with the Propagation Rule table they are derived from, and the base principles of a spec and a design are
intact with nothing in the instruction corpus contradicting one or adding a required element, and the
shipped method files name no project's stack while no file carries another codebase's identifiers,
every file that loads whole at agent start keeps its size headroom, and no shipped file nor this README
uses a name the glossary lists as replaced or retired, and the pinned REPL build is the one made from
the REPL's sources here — plus
three
delivery gates:
`scripts/test-install-smoke.sh` installs the working tree into a throwaway config and requires the plugin
to actually load, `scripts/check-release.sh` refuses a branch that changed shipped content without
raising the version above the default branch's, and `scripts/test-upgrade-smoke.sh` runs this README's own update commands against a
lowered install and requires the installed copy to move. See [`AGENTS.md` § Build & Test](AGENTS.md#build--test).

Inside a work loop the runner takes `--only <member>[,<member>…]`, naming members as `--list` prints them:
it runs just those, prints the selection, and says the full list was not run. Which members a change
selects is the touched-scope rule in [`docs/check-scope.md`](docs/check-scope.md); the full list runs once,
unnarrowed, after review approves.

## Design notes

- **Fail-loud rules, soft patterns.** Prohibitions are AXIOMs with a trigger table; validated approaches
  are `## Patterns` blocks with soft verbs. [`docs/agent-writing-style.md`](docs/agent-writing-style.md)
  is the style contract for both.
- **One writer per artefact.** The orchestrator never writes `*.spec.md` / `*.design.md`, or the working
  plan in the progress file — the owning subagent does. Violating that is how transcribed-instead-of-written docs drift.
- **Durable state survives compaction.** Every orchestrator carries a compaction-recovery callout at the
  top of its body and a `.progress.md` on disk, so a truncated session re-enters where it left off.
- **The Learning Log is append-only, and per project — and switched off for now.** When on, corrections go to
  `ai-docs/learnings/<user>-<branch>.md` in the project they happened in. Escalating a lesson into the
  *harness* — where it would change behaviour for every project — is deliberately a separate act: the
  lesson must first be abstracted into a **promotion candidate** that passes a mechanical redaction gate
  (no repo name, ticket key, entity, path or URL), and `/harness:improve-global` promotes it only once
  **two distinct projects** have hit the same thing. The sweep reads candidates and nothing else, so the
  boundary is a file selector rather than an instruction to be careful.
- **Hooks catch what prose cannot.** Branch protection, gate-masking (`| tail` on a test run), learnings
  auto-staging, propagation reminders, the plain-words check on what the agent writes to you — see
  [`hooks/hooks.json`](hooks/hooks.json). Hooks that presuppose
  a harness profile are guarded and no-op elsewhere; hooks that encode pure method (do not mask a gate,
  do not scan `$HOME`) hold in every repo by design.

## Roadmap

The build-out is complete: the method/profile split, plugin packaging, project bootstrap, cross-project
learning, the audit's two surfaces, hook guards, and three delivery gates.

**Next, in this order and for this reason** — each earlier item makes the next one measurable rather than
intuitive:

| # | Issue | Why it comes when it does |
|---|---|---|
| 1 | [`GH-13`](../../issues/13) — trace token spend per workflow stage | **Shipped** as `scripts/trace-tokens.sh`. Produces the cost signal the inspector needs. |
| 2 | [`GH-14`](../../issues/14) — inspector subagent for workflow loops | **Shipped** as `/harness:inspect` (`scripts/session-events.sh` + the `inspector` agent). Reports where the *harness* misbehaved: loops, gates re-run with nothing changed, caps burned without converging. |
| 3 | [`GH-15`](../../issues/15) — vector/RAG index over code | **Filed with a recommendation against building it as stated**, and a smaller reframe that keeps the value. Deliberately last: `GH-14`'s job is spotting where search actually wasted turns, which turns this from an intuition into a measurement. |

Validation work, waiting on real use rather than on code:
[`GH-10`](../../issues/10) (the ≥2-projects threshold has never met a real corpus) and
[`GH-11`](../../issues/11) (`/harness:improve` Step 5b has never produced a candidate on a real log).

## License

Copyright 2026 JeriC4o. Licensed under the Apache License, Version 2.0; the full text is in
[`LICENSE`](LICENSE).
