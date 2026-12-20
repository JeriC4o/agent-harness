---
name: task
description: "Full spec workflow from a user description OR a ticket key: interview → spec → design → design-review → impl → verify → self-review. Steps are strictly ordered and cannot be skipped."
when_to_use: "Activate when the user asks for implementation work that needs a spec and a design before any code: a new feature, a ticket key to implement, a change spanning several files or modules. The call is PUT TO THE USER for confirmation rather than taken, and a subagent asking for it is refused outright — the `skill-gate` hook decides both, and neither decision is absolute: it fails open where `jq` is unavailable, and the confirmation is a permission `ask`, which a project that allow-lists the `Skill` tool would let through unprompted. Treat both as the rule rather than as a wall. SKIP for a reported defect or regression (that is /bugfix), for questions and codebase exploration, and for a one-line change the user has already specified."
argument-hint: "[TICKET-KEY | task description]"
allowed-tools: Bash(git diff:*), Bash(git rev-parse:*), Bash(git checkout:*), Bash(git branch:*), Bash(git stash:*), Bash(git status:*), Bash(git log:*), Bash(git mv:*), Bash(gh pr view:*), Bash(ls:*), Bash(grep:*)
---

Full workflow for a task. Steps execute **strictly in sequence** — proceeding to N+1 before N is complete is FORBIDDEN.

> **Commits.** A step that changes a shared file commits it by name, without asking, before it is marked done ([why](${CLAUDE_PLUGIN_ROOT}/docs/workflow.md#each-step-commits-what-it-wrote)); `git push` and `gh pr create` are asked. From implementation on, each mark of a step that committed names the id its own commit printed, in a completion line or a decisions-log entry. Hooks: [reference.md § Commits and hooks](reference.md#commits-and-hooks).

The task may originate from either:
- a **ticket key** — `/interview` reads the ticket during Steps 1–5 if the project has a tracker reachable from this session; otherwise the key is carried as a reference only.
- a **user description** (e.g. `/task add foo to bar`) or empty (`/interview` interviews the user).

> **⚡ Compaction recovery check — read FIRST on every invocation.**
> If you are re-entering this skill after auto-compaction (summary block at top of context, or workflow context feels thin), stop before any tool call and:
>
> 1. **Locate the durable-state file via this skill's active-state probe** — run the preamble glob (`ls ai-docs/plans/*.progress.md 2>/dev/null`) and apply the validation it documents.
> 2. Once the probe identifies the correct durable-state file, read it **top-to-bottom in one pass** — every line, including older sections and the `## Decisions log`. Do not skim. Recorded `current_step` is where backward validation starts before implementation and a cross-check during it — never an instruction to skip the read.
> 3. **Re-enter this skill from the top of its body** — let the preamble's probe / validation / RESUME sequence route control.
>
> If the probe finds no matching durable-state file, fresh invocation.
>
> See `${CLAUDE_PLUGIN_ROOT}/skills/context-reset/SKILL.md § Compaction recovery (re-entry)` for canonical rationale.

## ⚡ First: check for active task

```bash
ls ai-docs/plans/*.progress.md 2>/dev/null
```

> **Re-entry-after-compaction case (lost-arguments path).** If `$ARGUMENTS` is empty (lost to compaction) AND the glob finds a match with `**entry_args:**` recorded, treat recorded `entry_args` as the canonical entry reference. `⚡ Second` and `⚡ Third` preambles MUST NOT fire on the lost-arguments path. Only `⚡ First` may route.

**If found → validate the match BEFORE jumping to RESUME** (gate — do NOT skip): branch matches `git branch --show-current`, spec file exists, and the work has not merged — the review surface decides, the default branch's history only under `merge-commit` when the surface cannot say; work that never left the machine passes unasked. If validation fails, surface to user with **delete / park / RESUME anyway** options. Only after validation passes, run the **RESUME flow** — from `## Next action`, or, with no `**base_commit:**`, from the recorded step, validated backwards.

Validation checks (stale-merge + wrong-branch) and the RESUME-flow steps: [reference.md § ⚡ First — validation sequence (detail)](reference.md#-first--validation-sequence-detail).

---

## ⚡ Second: bare-ticket activation of a matching deferred spec

Fires only when `$ARGUMENTS` is **non-empty** and looks like a ticket key (`^[A-Z][A-Z0-9]+-\d+$`). Scan `ai-docs/plans/deferred/*.spec.md` for `**Tracked in:** <KEY>`. Zero matches → fall through to **⚡ Second-bis** (below). Exactly one match → move spec + design + progress into `ai-docs/plans/`, surface ACs for confirmation, jump to Step 6. Multiple matches → surface to user. Full sequence: [reference.md § ⚡ Second — bare-ticket activation sequence (full)](reference.md#-second--bare-ticket-activation-sequence-full).

---

## ⚡ Second-bis: bare-ticket re-entry of an active (planned-but-unstarted) spec

Fires when `$ARGUMENTS` is a ticket key AND `⚡ First` / `⚡ Second` found nothing: spec + design committed to the **active** `ai-docs/plans/` dir, and no `.progress.md`. Detect it BEFORE falling through to a fresh interview:

```bash
grep -rl "Tracked in:.*$ARGUMENTS" ai-docs/plans/*.spec.md 2>/dev/null
```

A hit (confirm the sibling `*.design.md` exists too) → surface to the user and do **NOT** re-interview: an earlier-shape design goes to Step 7, a new-shape one to Step 6 for a new design, review, freeze and confirmation — its working plan was local and is gone. Only after this scan comes up empty is a fresh interview (Steps 1–5) correct.

---

### Step 0: Branch gate (FIRST action — before Steps 1–5)

Run `git branch --show-current`. If it is the default branch (`main`), run `git checkout -b <TICKET-KEY>-<slug> main` **now**, before invoking `/interview`. Derive `<slug>` from the ticket title (or task description) — do not wait for the spec filename, which does not exist yet. If a DIFFERENT ticket's branch is checked out, pass the `main` base explicitly (same command) so the new branch does not inherit its commits; verify with `git rev-parse HEAD main` (equal ids = clean). `git checkout -b` carries uncommitted and untracked work across, so branching here costs nothing and branching late risks a dirty default branch.

> AGENTS.md AXIOM 1 binds on **any file edit**, and Steps 1–5 write `*.spec.md` + `*.state.md`. Branching at Step 8 is too late — "the skill says Step 8" is not a licence.

### Steps 1–5: Spec creation (delegated to `/interview`)

`/task` does not duplicate the interview workflow — treat Steps 1–5 as a single delegated phase. If a saved spec already exists under `ai-docs/plans/`, confirm with the user and skip to Step 6. Otherwise invoke `Skill(skill="interview", args="$ARGUMENTS")` (handles entry-mode detection, scope confirmation, clarifying rounds, ticket resolution, spec writing). Spec-only runs move the spec to `ai-docs/plans/deferred/` and stop. Detail: [reference.md § Steps 1–5 — spec creation delegation (detail)](reference.md#steps-15--spec-creation-delegation-detail).

**Before Step 6:** confirm the spec exists at `ai-docs/plans/YYYY-MM-DD-name.spec.md` and the user has approved its `## Acceptance Criteria`.

### Step 6: Design author

First action: confirm the spec exists, and create `ai-docs/plans/YYYY-MM-DD-name.progress.md` when none exists ([schema](${CLAUDE_PLUGIN_ROOT}/docs/templates/progress-format.md)) with every header field but `**base_commit:**`, which Step 8 writes. A record that exists stands — after an ITERATE or a "no" it is neither recreated nor cleared. **Until Step 8, mark a step done in `**current_step:**` only after its outputs are written and, where shared, committed, recording the head in `**step_commit:**`** ([reference.md § Re-entry before implementation](reference.md#re-entry-before-implementation)). Spawn `design`:

```
Agent(subagent_type="general-purpose", prompt="
  Read ${CLAUDE_PLUGIN_ROOT}/agents/design.md and follow it.
  Spec: ai-docs/plans/YYYY-MM-DD-name.spec.md
  Progress: ai-docs/plans/YYYY-MM-DD-name.progress.md
  Research the codebase; write the design and the working plan.
")
```

**After return — verify the file exists** (`ls ai-docs/plans/*.design.md` → `YYYY-MM-DD-name.design.md`). The design author owns the `Write`; if the design text appeared in the response but no file landed on disk, **stop and RE-RUN `design`, the design author** — do NOT transcribe its text output into the file using `Write` / `Edit` yourself (AGENTS.md AXIOM: orchestrator never writes `*.design.md`). Once it is on disk, commit the design with its declared links — and its accepted findings when it has any — by name, then mark `Step 6 — design written`.

### Step 7: Design review

**First, both convergence halves — then the review, which reads both.** Two calls, each its own: `${CLAUDE_PLUGIN_ROOT}/scripts/check-plan-convergence.sh <spec_path> <design_path>`, read by its per-class roster and counts rather than its exit status; and a spawn of the contradiction reader (`${CLAUDE_PLUGIN_ROOT}/agents/contradiction-reader.md`), whose output is a report and never a verdict. A cannot-run from either is not a pass. **Neither half is optional and neither runs after the review:** a model's reading may never be the only check standing. Both results go into the review spawn. Spawn prompt, what its report must carry, and what blocks on what: [reference.md § Step 7 — the two convergence halves (detail)](reference.md#step-7--the-two-convergence-halves-detail).

```
Agent(subagent_type="general-purpose", prompt="
  Read ${CLAUDE_PLUGIN_ROOT}/agents/design-review.md and follow it.
  Design: ai-docs/plans/YYYY-MM-DD-name.design.md
  Spec: ai-docs/plans/YYYY-MM-DD-name.spec.md
  Progress: ai-docs/plans/YYYY-MM-DD-name.progress.md
")
```

Verdict: GO / ITERATE / STOP.

- **GO** → **transcribe the verdict's `note` / `minor` rows and recommendation bullets, verbatim, as a new table of the progress file's `## Design-review notes` FIRST** (`(none)` when there are none) — [why, and its shape](${CLAUDE_PLUGIN_ROOT}/docs/templates/progress-format.md#design-review-notes). **Then the notes are worked in:** the design author works them into the design or the working plan; you find each there — one you cannot find goes back first — commit the design's change, then fill each row's last column. **Then the freeze, notes or `(none)`:** the design author's approval-stamp pass, the design confirmed on disk to differ from the head by that line alone, the freeze committed carrying it with the trailer `Plan-Freeze: <spec-base>` ([why](${CLAUDE_PLUGIN_ROOT}/docs/workflow.md#the-plan-freeze)), marked; then, on a new-shape design, the one confirmation question, whose "yes" Step 8 waits for. Sequence and spawn: [reference.md § Step 7 — the freeze](reference.md#step-7--the-freeze).
- **ITERATE** → write its issues verbatim under `## Design-review issues (Round N)`, then back to Step 6 (max 3 rounds); a genuine-conflict row first takes the *Spec Amendment recipe*'s remedy question, and Step 6 follows the user's pick. **A round whose findings are only about the DOCUMENT's accuracy is not a reason to spend one**, and repeated ones are a size signal: fix them as text and split rather than iterate (`${CLAUDE_PLUGIN_ROOT}/agents/design-review.md` § Rules). At the cap with a genuine DESIGN blocker still open the verdict stays ITERATE and the exhausted cap is surfaced to the user — a burned cap ends the loop, not the gate, and fixes applied after it still get one verification pass.
- **STOP** → fundamental flaw with the approach. Surface verdict + `Issues` table; do not start Step 8.

### Design Amendment (re-entrant — triggered from Step 8 or Step 11)

**From Step 11, when a self-review finding's divergence BREAKS the agreed approach; from Step 8, when a group's divergence breaks it and the user approves the rebuild** — nothing restarts on its own account. On either entry: stop the step, surface to user for approval, spawn `design`, the design author, to apply the amendment (NEVER edit `*.design.md` inline), re-run Step 7 (max 3 rounds). On GO → its freeze and, on a new-shape design, the confirmation, then resume. **A transport-level drop is not a returned amendment**: Step 8's backoff clause governs, and the write is verified on disk before the round counts as spent. **Deviating from the design without either triggering Design Amendment or — for a divergence that does not break the agreed approach — having it corrected in place — FORBIDDEN.** Full recipe (spawn-prompts, ITERATE/STOP handling): [reference.md § Design Amendment recipe (re-entrant — triggered from Step 8 or Step 11)](reference.md#design-amendment-recipe-re-entrant--triggered-from-step-8-or-step-11).

### Spec Amendment recipe

If a self-review or reviewer-comment fix requires editing `ai-docs/plans/*.spec.md` (active, or the task's own in `done/`): stop the step, surface to user for approval, re-invoke `spec-writer` to apply the amendment (NEVER `Edit` `*.spec.md` inline). Detection: mechanical at the top of every fix round — `git diff` includes a `*.spec.md` path → trigger fires regardless of how small the doc edit appears. A declared-link report naming a possible spec amendment enters the recipe too, and its design-complying answer returns to the design author's pass that raised it.

**After the amendment, ONE question decides the route — does it change the AGREED APPROACH?** Yes re-runs Step 6 → Step 7, whose GO takes a new freeze and confirmation; no takes neither — no review round and no freeze, because a changed requirement is not a divergence — and the amended pair is re-read, each genuine finding routed by the side that is wrong, a design item the amendment made false corrected directly, and on a new-shape design each criterion it added or changed placed in a subtask while a group is still to run ([reference.md § Spec Amendment recipe](reference.md#spec-amendment-recipe-re-entrant--triggered-from-a-step-7-verdict), step 5).

Full recipe (spawn-prompts, and why no interview state file is involved): [reference.md § Spec Amendment recipe](reference.md#spec-amendment-recipe-re-entrant--triggered-from-a-step-7-verdict).

> The amendment TRIGGER is mechanical and mandatory **once the route is the amendment** (above) — "one line", "AC text unchanged", and "docs-only" are not mitigating inputs, and the soft verb below governs only the review's DEPTH, never whether the recipe fires. **What decides the ROUTE is a different question and sits upstream of this sentence: does the divergence break the agreed approach?** A non-breaking one is corrected in place and never reaches this trigger; a breaking one reaches it, and then nothing mitigates it.

---

### Step 8: Implementation

> First action: verify spec + design + GO verdict exist, that `${CLAUDE_PLUGIN_ROOT}/scripts/plan-freeze.sh find <design>` names a freeze — a could-not-compute stops it — that on a new-shape design `**confirmation:**` is `yes` naming that freeze, AND that every row of the last table in the progress file's `## Design-review notes` has its last column filled — **read the notes there, never from the response text**. A section absent on a task that reached Step 7 is a stop, not a clean pass. "Applied in code later" ≠ "resolved in the design or the working plan".
>
> Transport-level drop: [reference.md § Step 8](reference.md#step-8--transport-drop-backoff).

- **Confirm the Step-0 branch** — `git branch --show-current` must show `<TICKET-KEY>-<slug>`, not `main`. If Step 0 was skipped (resumed or legacy run), create it now off the default branch: `git checkout -b <TICKET-KEY>-<slug> main`. The gate is **any file edit** — the writes in Steps 1–7 already counted (AXIOM 1).
- **Before any `git commit`:** confirm the branch is not the default one and, while the Learning Log is on, check `git status` for `ai-docs/learnings.md` **and** `ai-docs/learnings/` (a first-write per-branch entry file is untracked, and `git status` collapses it to one `ai-docs/learnings/` line). Hook behaviour: [reference.md § Commits and hooks](reference.md#commits-and-hooks).
- Write `**base_commit:**` (`git rev-parse HEAD`, after the confirmed freeze) in place of `**step_commit:**`; create the progress file first only when none exists, for a task begun before Step 6 created it ([reference.md § Step 8 — progress-file creation template (detail)](reference.md#step-8--progress-file-creation-template-detail)).
- After each subtask:
  1. `%BUILD_CMD% <module-path>` — PASS; the touched-scope checks, selection stated ([`${CLAUDE_PLUGIN_ROOT}/docs/check-scope.md`](${CLAUDE_PLUGIN_ROOT}/docs/check-scope.md)); `%FORMAT_CMD%` on changed files. **Then commit the subtask** by name, without asking.
  2. **Update `.progress.md`:** rewrite `**current_step:**` to `Step 8 — subtask N of M complete`; rewrite `**last_passed_gate:**` (`<gate command> | <UTC ts> | <git rev-parse HEAD> | <tree digest>`); **rewrite `## Next action` to the move actually next and write the closed subtask's `## Completed subtasks` line**, naming the id that commit printed — not the branch head, which a group running beside it may have moved (its box, on an earlier-shape record); append a `## Decisions log` bullet for any non-trivial choice (prefixed `Step 8 subtask N:`). **Every later *Write progress* in this skill names only its own `current_step` value — the other three are owed there too** ([why](${CLAUDE_PLUGIN_ROOT}/docs/templates/progress-format.md#next-action)).
  3. **Every-group handoff (binding).** During Step 8 the orchestrator NEVER executes subtask code in its own context — every group (including the first, including M=1) fans out through `/context-reset` at the start of each group per the working plan's groups (an earlier-shape design: its handoff plan). Rationale: [reference.md § Every-group handoff (rationale)](reference.md#every-group-handoff-rationale).
- Unknown API → read sources → search the codebase (`${CLAUDE_PLUGIN_ROOT}/rules/ast-index.md`) → ask user. Don't guess.
- Bug report during impl → activate `/bugfix`, then return.
- **Implementation diverges from the frozen design → the group records it; nothing restarts on its own account.** The group writes each divergence to the decisions log — the design item by its heading, and what shipped — and on its hand-back you ask one question: does it break the agreed approach? No → once the group's code is written, spawn `design`, the design author, for its in-place correction once, given those entries; commit it alone, then mark `Step 8 — group <X> corrected`, rewrite `## Next action`, and append a decisions-log entry naming the group and the commit. Yes → stop and surface; on approval, *Design Amendment* above. [Why](${CLAUDE_PLUGIN_ROOT}/docs/workflow.md#the-implementation-step-corrects-after-each-group).

### Step 9: Verify

Gates (all must PASS): `%BUILD_CMD% <module-path>`; the touched-scope checks per Step 8 (all green — and read the result per [`${CLAUDE_PLUGIN_ROOT}/docs/workflow.md § Reading a test result`](${CLAUDE_PLUGIN_ROOT}/docs/workflow.md#reading-a-test-result), not by exit code); `%FORMAT_CMD%` to format THEN `%LINT_CMD%` as the gate — must exit clean (the formatter is NOT the gate; see [`${CLAUDE_PLUGIN_ROOT}/docs/code-style.md § Linter posture`](${CLAUDE_PLUGIN_ROOT}/docs/code-style.md#linter-posture)). **If the change alters a published interface, or what a component requires of its collaborators, run the gate over its DEPENDENTS too** — both break a file the diff never touched and a module-scoped gate sees neither; find them by searching for the CHANGED name, not the new one. **For changed `.sh` files: `shellcheck <file>`.** Then the per-AC coverage table. On ALL PASS → Step 9.5. Full list: [reference.md § Step 9 — verify list (full)](reference.md#step-9--verify-list-full).

**Write progress:** rewrite `**current_step:**` to `Step 9 — Verify (ALL PASS)`; rewrite `**last_passed_gate:**`; append a `## Decisions log` bullet.

### Step 9.5: Update documentation

Update content files only — **do not move spec/design to `done/` yet** (Step 12). Touch `ai-docs/context.md` (new entity / open question) as applicable. Detail: [reference.md § Step 9.5 — documentation update (detail)](reference.md#step-95--documentation-update-detail). Commit what it changed, then **write progress:** rewrite `**current_step:**` to `Step 9.5 — docs updated`; append a `## Decisions log` bullet naming the commit.

### Step 10: Self-review loop (max 3 rounds)

> **If a session directive forbids spawning Subagents and the user has not asked for one**, surface the conflict HERE rather than pushing with the gate silently omitted or spawning in defiance of it: name the step, say what an inline pass does and does not cover, and let the user choose. A gate that did not run is reported as **skipped**, never as passed ([`${CLAUDE_PLUGIN_ROOT}/docs/agents-method.md` § Workflow](${CLAUDE_PLUGIN_ROOT}/docs/agents-method.md#workflow), same row; recipe in `/bugfix` Step 1).

Spawn `self-review`:

```
Agent(subagent_type="general-purpose", prompt="
  Read ${CLAUDE_PLUGIN_ROOT}/agents/self-review.md and follow it.
  Spec: ai-docs/plans/YYYY-MM-DD-name.spec.md
  Design: ai-docs/plans/YYYY-MM-DD-name.design.md
  Progress: ai-docs/plans/YYYY-MM-DD-name.progress.md
")
```

- **On APPROVE:** proceed to Step 12. The progress file is gitignored and **stays in the working tree** (deleted only by `/pr-merged`) — do NOT `rm` it here. Write progress: `**current_step:**` = `Step 10 — self-review APPROVE (Round N)`.
- **On REJECT:** proceed to Step 11, then loop back here. Write progress: `**current_step:**` = `Step 10 — self-review REJECT (Round N), addressing findings`.
- **After round 3 with REJECT:** surface remaining `⬜ Open` findings to the user and ask how to proceed. **Fixes made after the cap is burned still get one review pass**, exactly as post-push fixes do — a burned cap ends the loop, not the gate. **If the user authorises finalising with findings still open, write `**current_step:**` = `Step 10 — cap burned, user authorised finalise (Round N)` and list those findings in a `## Decisions log` bullet.** That value is the only other thing Step 12's gate admits, and it exists so the override is a recorded fact rather than an inference from the orchestrator having reached the commit step; without it a burned cap could not reach Step 12 at all.

### Step 11: Review fixes

> **AXIOM — A finding is routed by its SUBJECT, not by the remedy chosen for it. Classify BEFORE choosing a fix.**
> Two independent arms; check **A first**.
>
> **Arm A — the finding's subject.** Ask one question: **would closing this finding leave a sentence in a `*.spec.md` / `*.design.md` untrue?** If yes, the amendment trigger fires **even when the fix lands entirely in code**. A spec sentence merely broader than what shipped stays true; only a genuine conflict under the base principles counts.
>
> **Arm B — the fix's target.** The proposed fix would edit a `*.spec.md` / `*.design.md` under `ai-docs/plans/` (active, or the task's own in `done/`).
>
> **A plan another task archived in `done/` is that task's history:** neither arm fires on it, a fix never edits it, and a finding whose closing would touch it is fixed in the work's own files.
>
> | Arm A or B names a… | Action |
> |---|---|
> | `*.design.md` under `ai-docs/plans/` whose divergence **breaks the agreed approach**, or another active plan's design | **Stop.** Trigger Design Amendment — surface, update design, re-run Step 7 (max 3 rounds), then resume Step 11. Mark originating finding `✅ Fixed (design amended)`. |
> | `*.spec.md` under `ai-docs/plans/` | **Stop.** Trigger Spec Amendment — surface, update spec, take the route its one question names, then resume Step 11. Mark `✅ Fixed (spec amended)`. |
> | The task's own design, and the divergence does **not** break the agreed approach | **No stop, and no re-run.** The plan row carries `correction: <what shipped instead>` with the sentence quoted in its Arm A cell; the code fix lands in the round and the round's one in-place correction then rewrites the item. Mark `✅ Fixed (corrected in place)`. |
> | Neither arm fires — no artefact claim at stake, fix touches only source / build manifests / non-`ai-docs/plans/` `*.md` | Normal Step 11 code-fix path — hand it to the review-fix round below, which plans, gates and applies it. The orchestrator itself never edits. |
>
> **CLOSING GATE — a finding that fired Arm A may not be marked `✅ Fixed` until the cited sentence has been RE-READ in its file and either (a) confirmed true of the post-fix state, or (b) amended.** Record which.
>
> **Why Arm A exists, and the shape that defeats a diff-keyed table:** [the procedure page](${CLAUDE_PLUGIN_ROOT}/docs/review-fix-round.md#rationale-moved-out-of-the-always-loaded-step-text).

> **AXIOM — The review-fix round (binding).** The orchestrator NEVER applies a review fix in its own context — **every** round carrying at least one `⬜ Open` finding (including a round whose one finding is a single-line `nit`) runs every step, with no size-based or severity-based carve-out and no per-round discretion to skip them:
>
> `baseline` (orchestrator, 1 call) → **plan** (`fix-scout`, fresh context, fills the stub's table) → `plan` gate (orchestrator, 1 call) → **apply** (`fix-apply`, fresh context, `fix` rows only) → **the post-apply micro-loop** (below) → **correct** (`design`, fresh context, **once** per round carrying a `correction:` row, and skipped when none does).
>
> **The in-place correction runs AFTER the micro-loop, before the round's review, and the order is load-bearing:** a correction describes code that exists. One invocation corrects every item the round's rows name. Why: [the procedure page](${CLAUDE_PLUGIN_ROOT}/docs/review-fix-round.md#rationale-moved-out-of-the-always-loaded-step-text).
>
> Both gate calls are `"${CLAUDE_SKILL_DIR}"/scripts/check-fix-plan.sh <verb> <progress-file>`. **Read the `decision=` token, not the exit status** — one status covers five decisions:
>
> | `decision=` | Orchestrator's next move |
> |---|---|
> | `PASS` | spawn `fix-apply`. |
> | `REFUSE` | hand the verdict back to `fix-scout` for a rewrite; max 3 rounds, then surface to the user. |
> | `ROUTE-SPEC` / `ROUTE-DESIGN` | **Stop.** The Arm A / Arm B table above owns it; no fix agent runs this round. |
> | `ESCALATE` | surface to the user with the declared total and the threshold the verdict carries. |
>
> **Three acts never leave the orchestrator:** the user's consent on any escalation or on a `major` / `blocker` objection, routing into a Spec or Design Amendment, and confirming the write landed (mtime + `grep`) once `fix-apply` or the correction returns.
>
> **The post-apply micro-loop. Unconditional: after the apply, before the full review pass, every round.**
>
> 1. `check-fix-plan.sh applied <progress-file>` — act on its `reason=unplanned-file` token and account for every path on an `excluded-in-round` line; one you cannot account for is a finding.
> 2. **ONE bounded question** on exactly three inputs — the plan section, the applied change, item 1's unplanned files — answering exactly `MATCH` or `DIVERGE` plus a reason.
> 3. **On `DIVERGE`** re-spawn `fix-apply` with the divergence named and nothing new; **cap three attempts**, one `- attempt N — …` bullet each in the plan section, never starting with `|`.
> 4. **On a burned cap** surface to the user in the fixed shape, recommending exactly one of `re-fix` / `amend-the-plan` / `accept`.
> 5. **The full review pass runs either way** — a burned cap ends the LOOP, not the gate.
>
> **Then record the loop, once:** `check-fix-plan.sh record <progress-file> <iterations> <cost_tool_calls> <answer>`, all three required. **Each step's detail is binding and lives on [`${CLAUDE_PLUGIN_ROOT}/docs/review-fix-round.md`](${CLAUDE_PLUGIN_ROOT}/docs/review-fix-round.md) — read it before running the loop.**
>
> Spawn prompts, the plan format, the reason-token vocabulary and the narrative behind each step: [`${CLAUDE_PLUGIN_ROOT}/docs/review-fix-round.md`](${CLAUDE_PLUGIN_ROOT}/docs/review-fix-round.md).

Every `⬜ Open` finding in the latest `## Self-Review (Round N)` section carries **at least one** row in the round's plan, each with one disposition from the closed six — `fix`, `object: <reason>`, `resolved: <reason>`, `amendment: spec`, `amendment: design`, `correction: <what shipped instead>` — and a finding may hold several rows when its remedy spans several files. The gate refuses a plan that omits a finding, and one that raises a row the review never raised. Statuses are marked only after the applied diff has been gated.

After all findings resolved, run gates (`%BUILD_CMD%`, the touched-scope checks over the round's touched paths as Step 8 selects them, `%FORMAT_CMD%` to format then `%LINT_CMD%` as the gate), commit the round — its fix and its correction in one commit, by name — then:

1. Update `.progress.md`.
2. **Resolve fixed review threads (unconditional)** per `${CLAUDE_PLUGIN_ROOT}/docs/workflow.md § PR review comment resolution`.
3. **Write progress:** rewrite `**current_step:**` to `Step 11 — review fixes complete (Round N)`; append a decisions-log entry naming the round's commit. Return to Step 10.

### Step 12: Finalise docs, the closing commit

1. **Step-skip gate.** Read `**current_step:**`. MUST be `Step 10 — self-review APPROVE (Round N)` or `Step 10 — cap burned, user authorised finalise (Round N)`. Else **stop**, surface the gap, loop back to the missing step. No "too simple" exemption. **`Step 11 — review fixes complete (Round N)` is NOT admissible and used to be** — it means fixes were applied and the review has not been re-run over them, which is why Step 11 ends by returning to Step 10. Why: [reference.md § Step 12](reference.md#step-12--full-run-digest-compare-failure-route).
2. **Confirm `.progress.md` is NOT staged.** Gitignored (`ai-docs/plans/**/*.progress.md`); should not appear in `git status`. If accidentally tracked, unstage.
3. Confirm the branch is not the default one. Otherwise stop and apply recovery ([`${CLAUDE_PLUGIN_ROOT}/docs/workflow.md § Recovery`](${CLAUDE_PLUGIN_ROOT}/docs/workflow.md#recovery-from-accidental-edits-on-the-default-branch)).
4. **Move plan files:** `git mv` spec/design — and the task's `.accepted.md` (or earlier `.excuses.md`) and `.links.md` records, if any — to `ai-docs/plans/done/`.
5. `%BUILD_CMD% <module-path>` — sanity build before staging.
6. **The single full run:** `%FULL_CHECK_CMD%` once; its record goes into `**last_passed_gate:**`, digest included. Immediately before the closing commit, compare that digest with `${CLAUDE_PLUGIN_ROOT}/scripts/tree-digest.sh` — a difference owes the run again. On a failure: [reference.md § Step 12](reference.md#step-12--full-run-digest-compare-failure-route).
7. **The closing commit**, without asking: stage by name what is still uncommitted — the move into `done/`, `ai-docs/learnings/` if this task wrote an entry (`ai-docs/learnings.md` only if the archive itself changed), `ai-docs/context.md` if touched. When the project uses ticket keys, the `<TICKET-KEY>:` title prefix is mandatory. Stats lines belong in the commit body, NOT the PR body.
8. **Write progress:** rewrite `**current_step:**` to `Step 12 — closing commit made`; append a `## Decisions log` bullet naming the commit.
9. **End the iteration** ([`${CLAUDE_PLUGIN_ROOT}/docs/workflow.md § The ticket and the PR description at the end of an iteration`](${CLAUDE_PLUGIN_ROOT}/docs/workflow.md#the-ticket-and-the-pr-description-at-the-end-of-an-iteration)). Ask for the push (`git push -u origin <branch>`); once it has run, read the ticket — a correction is put to the user and applied only on acceptance — and write the PR description from the whole task. On the first pass ask to open the PR (`gh pr create --title "<TICKET-KEY>: <header>" --body-file <file>`; [template](reference.md#step-12--pr-body-template-detail)) and capture the PR number; with one already open, rewrite its description in place (`gh pr edit --body-file <file>`), shown to the user first. **Record it into the progress file's `**PR:** #<id>` field the moment the PR exists** — a later fix round reads that line first, and without it the PR has to be re-derived from the branch (`/pr-merged` works from the branch name and does not read it). Pass the body via `--body-file` when it contains characters a shell would mangle ([`${CLAUDE_PLUGIN_ROOT}/docs/workflow.md § Hook false-positive guard`](${CLAUDE_PLUGIN_ROOT}/docs/workflow.md#hook-false-positive-guard--body-content-matching-any-pretooluse-bash-regex)).

**Reviewer comments and CI failures arrive after Step 12** — handle them as a post-push fix round per [`${CLAUDE_PLUGIN_ROOT}/docs/workflow.md § Post-push fix commits get self-review too`](${CLAUDE_PLUGIN_ROOT}/docs/workflow.md#post-push-fix-commits-get-self-review-too). Do not re-enter `/task` for routine reviewer feedback; architectural-rework requests are the exception.

---

## Gate checklist

Each gate is enforced inline as the **First action** of its step; the consolidated per-step recap table lives in [reference.md § Gate checklist](reference.md#gate-checklist).

## Patterns

Validated approaches `/task` should keep applying (carrot signals; soft verbs) — a pointer list, never a second statement of a rule: [reference.md § Patterns](reference.md#patterns). The heading stays here because other skills reference it.

## FORBIDDEN

Skipping Step 7 design-review; skipping Step 10 self-review on "too simple" tasks; writing code before confirmed spec (Steps 1–5); declaring done without Step 9; editing on the default branch without recovery; silently implementing a design deviation (must trigger Design Amendment). Expanded list: [reference.md § FORBIDDEN](reference.md#forbidden).

---

**Reference:** [`reference.md`](reference.md) — per-section detail (linked inline above).
