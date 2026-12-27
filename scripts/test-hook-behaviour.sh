#!/usr/bin/env bash
#
# Behavioural tests for hooks/hooks.json: every command is RUN, and what it
# emits is read.
#
# Run: bash scripts/test-hook-behaviour.sh
#
# WHY THIS SUITE EXISTS. The manifest's human-readable messages carried the
# literal string ${CLAUDE_PLUGIN_ROOT} in EVERY delivery ever measured, because
# they sat inside single-quoted printf formats where no shell expands anything.
# No delivery count is fixed here on purpose: the corpus it would come from
# keeps growing until the fixed version is installed, so any figure written
# down is stale the day after. Worse, the corpus CONTAMINATES ITSELF when
# measured: grepping the transcripts writes the grep into the transcripts, and
# the count was observed moving 83 -> 86 inside one review. If you re-derive
# one anyway, note that the obvious grep OVER-COUNTS -- matching
# "REQUIRED SESSION START: read " gave 90 hits against 81 actual deliveries,
# the other 9 being review commands and tool results quoting the string.
# Nothing ran a hook and read its output, so nothing could see it.
#
# COMMANDS ARE SELECTED BY THE MANIFEST TRIPLE -- event, matcher, index within
# the matcher's group -- passed as THREE values and never joined, because a
# matcher contains a pipe (Edit|Write) and any delimiter-joined key is
# ambiguous. statusMessage cannot serve: two of its values are duplicated and
# both duplicate pairs are byte-identical commands, so four of the nineteen are
# indistinguishable by output, message and basename alike.
#
# EVERY COMMAND NEEDS ITS OWN TRIGGER. Measured: 18 of 19 emit zero bytes on a
# generic payload, so an absence-only assertion is satisfied equally by a hook
# that ran and did nothing and by one that never ran. The trigger table below
# is therefore a deliverable, not scaffolding.
#
# STDOUT AND STDERR ARE CAPTURED SEPARATELY. A refusal speaks on stderr at exit
# 2; everything else a hook says has to be ONE JSON object on stdout, because
# Claude Code discards stderr from a hook that exits 0 (GH-197). The absence
# assertion runs over the concatenation, the jq markers over stdout alone, and
# every jq marker first requires stdout to hold exactly one object -- a second
# object, or text before it, turns the whole of stdout into plain text.
#
# A HOOK THAT ERRORS LOOKS EXACTLY LIKE A HOOK THAT FIRED, so no assertion here
# is "output is non-empty". A path-pattern probe in this task reported all twelve paths
# firing, negative control included, because the extracted command file did not
# exist and every run printed an error to stderr.

set -uo pipefail

HERE=$(cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(cd -- "${HERE}/.." && pwd -P)
HOOKS="${ROOT}/hooks/hooks.json"
PASS=0; FAIL=0; CANNOT=0
ok()  { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; }
cannot() { CANNOT=$((CANNOT+1)); printf '  COULD NOT RUN %s\n' "$1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want [$3], got [$2])"; fi; }

WORK=$(mktemp -d); trap 'chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT INT TERM
OUT="${WORK}/out"; ERR="${WORK}/err"
# The loop hooks keep notices for an agent's next tool call under the temp dir,
# keyed by session id. Pointed into the work tree so a run of this suite neither
# leaves notices behind nor drains ones an earlier run left.
export TMPDIR="${WORK}/tmp"; mkdir -p "$TMPDIR"

cmd_of(){ # <event> <matcher> <index>
  jq -r --arg e "$1" --arg m "$2" --argjson i "$3" \
    '.hooks[$e][] | select((.matcher // "-") == $m) | .hooks[$i].command' "$HOOKS"
}

# Several messages open with a deliberate blank line so an advisory stands clear
# of the tool output above it; anchoring on byte 0 would make every marker a
# property of that blank line instead.
first_line(){ awk 'NF{print; exit}' "$1"; }

# Delivery, GH-197: at exit 0 the host reads stdout as JSON only when it is ONE
# object and nothing else. Two objects, or text before one, is plain text.
one_object(){ # <label>  -- reads $OUT
  if [ "$(jq -s 'length' "$OUT" 2>/dev/null)" = 1 ] && [ "$(jq -r 'type' "$OUT" 2>/dev/null)" = object ]; then
    ok "$1: stdout is exactly one JSON object"; return 0
  fi
  bad "$1: stdout is not exactly one JSON object: [$(head -c 200 "$OUT")]"; return 1
}
prefixed(){ # <label> <text> <marker>
  case "$2" in
    "$3"*) ok "$1" ;;
    *) bad "$1 ([${2:0:160}] does not start with [$3])" ;;
  esac
}

anchored(){ # <label> <file> <marker>
  got=$(first_line "$2")
  case "$got" in
    "$3"*) ok "$1" ;;
    *) bad "$1 (first line [${got}] does not start with [$3])" ;;
  esac
}

# AC4b. The granularity is an ARGUMENT, so an address-level claim cannot be
# discharged by a command-level witness: a marker proves the command fired and
# says nothing about any substring of what it printed. `address` therefore
# requires a witness that is itself an absolute path.
witness_ok(){ # <granularity> <witness>
  case "$1" in
    command) [ -n "$2" ] ;;
    address) case "$2" in /*) return 0 ;; *) return 1 ;; esac ;;
    *) return 1 ;;
  esac
}
assert_at(){ # <granularity> <label> <witness> <expected-prefix> <expected-suffix>
  if ! witness_ok "$1" "$3"; then
    bad "$2 -- a ${1}-level claim was offered a witness that cannot support it: [$3]"; return 1
  fi
  case "$3" in
    "$4"*) ;;
    *) bad "$2 (witness [$3] does not begin with [$4])"; return 1 ;;
  esac
  case "$3" in
    *"$5") ok "$2" ;;
    *) bad "$2 (witness [$3] does not end with [$5])"; return 1 ;;
  esac
}

# ---------------------------------------------------------------------------
# Fixtures. Every one asserts its own precondition before anything is asserted
# about behaviour -- a suite running as root would find a chmod 000 file
# readable and measure nothing at all.
# ---------------------------------------------------------------------------

# AC11b. Built under /tmp rather than under $TMPDIR, because /tmp is a symlink
# to private/tmp on this platform and real transcripts carry the /private/tmp
# spelling. A fixture anywhere else makes the realpath-divergence case a
# simulation; here the divergent pair is real.
PROJ=$(mktemp -d /tmp/gh75-hookbeh.XXXXXX)
PROJ_PHYS=$(cd "$PROJ" && pwd -P)
MARKERLESS=$(mktemp -d)

setup_project(){
  git -C "$PROJ" init -q -b main
  git -C "$PROJ" -c user.email=t@t -c user.name=t commit -q --allow-empty -m base
  mkdir -p "$PROJ/ai-docs/learnings" "$PROJ/docs" "$PROJ/scripts" \
           "$PROJ/.claude/skills/deploy" "$PROJ/agents" "$PROJ/rules" \
           "$PROJ/my-agents" "$PROJ/sub-agents" "$PROJ/src/docs" \
           "$PROJ/node_modules/x/docs" "$PROJ/vendor/scripts"
  printf '## VCS\n\n| Setting | Value |\n|---|---|\n| Default branch | `main` |\n' > "$PROJ/AGENTS.md"
  : > "$PROJ/.claude/skills/deploy/SKILL.md"
  # The deployed-config search guard reads its gated file class from the
  # project profile rather than carrying one. A fixture with no declaration
  # would make that hook a silent no-op and its trigger row unfalsifiable.
  printf '**Deployed-config globs:** `*.deployed.conf`\n' > "$PROJ/ai-docs/context.md"
  : > "$PROJ/svc.deployed.conf"
}
setup_project

run_hook(){ # <event> <matcher> <index> <payload>  [env assignments via RUN_ENV]
  c=$(cmd_of "$1" "$2" "$3")
  [ -n "$c" ] || { bad "no command at $1|$2|$3"; return 1; }
  printf '%s' "$4" | ( cd "${RUN_CWD:-$PROJ}" && eval "${RUN_ENV:-} bash -c \"\$c\"" ) > "$OUT" 2> "$ERR"
  return 0
}

# ---------------------------------------------------------------------------
printf '\n== AC2a: the selection key is the manifest triple, and it is unique ==\n'
# ---------------------------------------------------------------------------
jq -r '.hooks | to_entries[] | .key as $ev | .value[] | (.matcher // "-") as $m
       | .hooks | to_entries[] | [$ev, $m, (.key|tostring)] | @tsv' "$HOOKS" > "${WORK}/keys.tsv"
TOTAL=$(wc -l < "${WORK}/keys.tsv" | tr -d ' ')
DISTINCT=$(sort -u "${WORK}/keys.tsv" | wc -l | tr -d ' ')
check "every hook command has a triple" "$TOTAL" "33"
check "the ${TOTAL} triples are distinct" "$DISTINCT" "$TOTAL"
SM_DISTINCT=$(jq -r '.hooks[][] | .hooks[] | .statusMessage // "<none>"' "$HOOKS" | sort -u | wc -l | tr -d ' ')
[ "$SM_DISTINCT" -lt "$TOTAL" ] \
  && ok "statusMessage is NOT a usable key (${SM_DISTINCT} distinct values over ${TOTAL} commands)" \
  || bad "statusMessage now looks unique, so the stated reason for the triple no longer holds -- re-derive before trusting either key"

# ---------------------------------------------------------------------------
# The committed trigger inventory and marker table, covering all 19.
#
# The marker is the ANCHORED LEADING FORM of the emitted text -- a full first-line
# prefix, or a jq-extracted field read from stdout -- never a bare bracket and
# never a bare `BLOCKED:`. Six commands share that prefix and three share
# `[loop-index]`; for those three the separator is the SECOND FIELD after the
# bracket, because loop-index.sh and loop-verdict.sh BOTH open their text with
# `[loop-index] ...`.
#
# Fields: event | matcher | index | trigger-id | stream | marker
# stream: out = stdout, err = stderr (a refusal at exit 2), jq = a jq field read
#         from stdout alone, ctx = additionalContext in one object whose
#         hookEventName is the event, sys = systemMessage in one object carrying
#         nothing that continues a turn, ask = an `ask` whose own reason opens
#         with the marker and whose additionalContext opens with ASK_CONTEXT,
#         none = an accepted non-emitter proved behaviourally below,
#         off = silent with the REPL's off switch set, and a systemMessage opening
#         with the marker once it is unset, so the silence is the switch's.
# ---------------------------------------------------------------------------
TABLE='SessionStart|-|0|session|jq|REQUIRED SESSION START: read
SessionStart|startup|clear|compact|0|glossary_piece|jq|Glossary of the harness, part 1 of
SessionStart|startup|clear|compact|1|glossary_piece|jq|Glossary of the harness, part 2 of
SessionStart|startup|clear|compact|2|glossary_piece|jq|Glossary of the harness, part 3 of
SessionStart|startup|clear|compact|3|glossary_piece|jq|Glossary of the harness, part 4 of
SessionStart|startup|clear|compact|4|glossary_piece|jq|Glossary of the harness, part 5 of
SessionStart|startup|resume|fork|0|repl_prepare|off|The harness plugin'\''s REPL is not available in this session
PreToolUse|Agent|0|glossary_brief|brief|The harness glossary follows.
PreToolUse|Bash|0|commit_on_default|err|BLOCKED: git commit/push on
PreToolUse|Bash|1|commit_dirty_learnings|ctx|[auto-stage-learnings]
PreToolUse|Bash|2|find_home|err|BLOCKED: broad find/bfs/grep -r over
PreToolUse|Bash|3|coauthor_trailer|err|BLOCKED: git commit message contains a Co-Authored-By trailer.
PreToolUse|Bash|4|three_dot_diff|err|BLOCKED: `git diff <base>...HEAD` on a branch with NO commits yet
PreToolUse|Bash|5|deployed_config_filter|err|BLOCKED: this content search can surface deployed-config files
PreToolUse|Bash|6|piped_gate|err|BLOCKED: a gate (build / test / lint / format / shellcheck / manifest parse) is
PreToolUse|Bash|7|plan_inv_shell|jq|CONFIRM: this command writes to a protected plan-invariants page
PreToolUse|Bash|8|plain_post|jq|[plain-words] This post was not sent
PreToolUse|AskUserQuestion|0|plain_question|jq|[plain-words] This question was not sent
PreToolUse|Edit|Write|0|member_path|ctx|[propagation-rule-reminder] You are editing
PreToolUse|Edit|Write|1|learnings_headers|ctx|[archive-protection-reminder]
PreToolUse|Edit|Write|2|plan_inv_edit|jq|CONFIRM: this edit changes a required section on a protected plan-invariants page
PreToolUse|Skill|0|skill_task_main|jq|CONFIRM: /task starts the full ordered workflow
PreToolUse|*|0|repeated_call|ask|[loop-index] this exact call (same tool, same arguments) has run
PostToolUse|Write|Edit|0|misplaced_append|ctx|[learnings-append-check]
PostToolUse|Write|Edit|1|broken_sh|err|[sh-syntax-check]
PostToolUse|Bash|0|gate_pass|jq|[gate-record] scripts/test-thing.sh exited zero; tree digest
PostToolUse|*|0|result_ok|none|
Stop|-|0|turn_verdict|sys|[loop-index] coarse repeat in the turn that just ended:
Stop|-|1|plain_turn|jq|[plain-words] Your reply this turn
SubagentStart|-|0|agent_mark|none|
SubagentStop|-|0|turn_verdict_sub|sys|[loop-index] coarse repeat in a subagent (Explore)
PostToolUseFailure|*|0|result_fail|none|
PostToolUseFailure|Bash|0|gate_fail|jq|[gate-record] scripts/test-thing.sh exited non-zero; tree digest '

# loop-index.sh says it TWICE in one object: the `ask` reason goes to the
# permission prompt, which an allow-listed call never shows, so the same sentence
# rides in additionalContext as well -- the half that reaches the agent. It
# carries a second marker of its own.
ASK_CONTEXT='[loop-index] loop: '
BP_NOTICE='[branch-protection] No default branch is known here'

LEDGER="${WORK}/loops"
GLOSSARY_FIXTURE="${WORK}/glossary.md"
{
  printf '# Glossary\n\n## Things\n\n| Canonical name | Other names | What it is | What it does | Defined at |\n|---|---|---|---|---|\n'
  i=1
  while [ "$i" -le 400 ]; do
    printf '| doohickey %s | — | A made-up thing filling one row of this page. | It takes up room. | planned |\n' "$i"
    i=$((i+1))
  done
} > "$GLOSSARY_FIXTURE"
PLAIN_FIXTURE="${WORK}/plain-glossary.md"
printf '# Glossary\n\n## Things\n\n| Canonical name | Other names | What it is | What it does | Defined at |\n|---|---|---|---|---|\n| widget ledger | "gadget book" | A made-up record. | It holds made-up rows. | planned |\n' > "$PLAIN_FIXTURE"
PLAIN_T="${WORK}/plain-turn.jsonl"
mkdir -p "${WORK}/plain-bin"
printf '#!/usr/bin/env bash\ncat > /dev/null\nprintf "NONE\\n"\n' > "${WORK}/plain-bin/claude"
chmod +x "${WORK}/plain-bin/claude"
# A bare `wc -l < missing` makes the SHELL report the redirection, which no
# `2>/dev/null` on wc can suppress; the absence is an expected state here.
ledger_rows(){ if [ -f "${LEDGER}/$1.jsonl" ]; then wc -l < "${LEDGER}/$1.jsonl" | tr -d ' '; else printf '0'; fi; }

payload_for(){ # <trigger-id>  -> prints the payload, and may prepare fixture state
  case "$1" in
    session) printf '%s' '{"hook_event_name":"SessionStart","session_id":"s0"}' ;;
    glossary_piece|repl_prepare) printf '%s' '{"hook_event_name":"SessionStart","session_id":"s0","source":"startup"}' ;;
    glossary_brief)
      jq -nc --arg p "$ROOT/agents/design.md" \
        '{tool_name:"Agent", tool_input:{subagent_type:"general-purpose", description:"d", prompt:("Read " + $p)}}' ;;
    commit_on_default)
      git -C "$PROJ" checkout -q main
      jq -nc '{tool_input:{command:"git commit -m seed"}}' ;;
    commit_dirty_learnings)
      printf 'x\n' > "$PROJ/ai-docs/learnings.md"; git -C "$PROJ" add -N ai-docs/learnings.md
      jq -nc '{tool_input:{command:"git commit -m seed"}}' ;;
    find_home) jq -nc --arg h "$HOME" '{tool_input:{command:("find " + $h)}}' ;;
    coauthor_trailer)
      jq -nc '{tool_input:{command:"git commit -m \"t\n\nCo-Authored-By: A <a@b>\""}}' ;;
    three_dot_diff)
      git -C "$PROJ" checkout -q main
      jq -nc '{tool_input:{command:"git diff main...HEAD"}}' ;;
    # The filter names the class the FIXTURE declares, and nothing else: no
    # built-in list of this suite's or the guard's carries `.deployed.conf`, so
    # a refusal here proves the guard read the project profile rather than a
    # filename it ships with.
    deployed_config_filter)
      jq -nc '{tool_input:{command:"grep -r --include=*.deployed.conf token src"}}' ;;
    piped_gate)
      jq -nc '{tool_input:{command:"bash scripts/test-thing.sh | tail -3"}}' ;;
    member_path) jq -nc --arg p "$PROJ/AGENTS.md" '{tool_input:{file_path:$p}}' ;;
    learnings_headers)
      jq -nc --arg p "$PROJ/ai-docs/learnings.md" \
        '{tool_input:{file_path:$p, content:"### one\n### two\n"}}' ;;
    # The guard resolves the edited path against CLAUDE_PROJECT_DIR, so the
    # trigger has to be a path under the fixture project rather than a bare
    # repo-relative one -- the tool payload carries absolute paths in practice.
    plan_inv_edit) learn_transcript; printf '## Risks\n' > "$PROJ/agents/design.md"
      jq -nc --arg p "$PROJ/agents/design.md" --arg t "$LEARN_T" \
        '{tool_name:"Edit", tool_input:{file_path:$p, old_string:"## Risks", new_string:"## Risks\n## Rollout"}, transcript_path:$t}' ;;
    # The plan-invariants guard fires only in learning mode, so both payloads name
    # a transcript recording a run of /improve, and the edit adds a heading.
    plan_inv_shell) learn_transcript
      jq -nc --arg t "$LEARN_T" '{tool_name:"Bash", tool_input:{command:"printf x >> agents/design.md"}, transcript_path:$t}' ;;
    skill_task_main)
      # No agent_id: the MAIN-agent branch, which must ASK rather than deny.
      # The plugin spelling is used deliberately -- the gate strips the prefix,
      # and a fixture written as bare `task` would not exercise that.
      jq -nc '{tool_name:"Skill", tool_input:{skill:"harness:task"}}' ;;
    repeated_call)
      seed_repeat s-loop
      ledger_payload s-loop Bash "echo hi" PreToolUse tu-3 ;;
    misplaced_append) seed_misplaced; jq -nc --arg p "$PROJ/ai-docs/learnings.md" '{tool_input:{file_path:$p}}' ;;
    broken_sh)
      printf 'if [ 1 ]; then\n' > "$PROJ/scripts/broken.sh"
      jq -nc --arg p "$PROJ/scripts/broken.sh" '{tool_input:{file_path:$p}}' ;;
    result_ok)   ledger_payload s-result Bash "echo hi" PostToolUse tu-r1 ;;
    result_fail) ledger_payload s-result Bash "echo hi" PostToolUseFailure tu-r2 ;;
    gate_pass) gate_payload PostToolUse tu-g1 ;;
    gate_fail) gate_payload PostToolUseFailure tu-g2 ;;
    # The session is `s-result` because the `none` branch's non-vacuity witness
    # is a DELTA on that one ledger. A canary row is still a row, so it serves
    # the same purpose -- and the live payload carries no tool_use_id, which is
    # why ledger_payload cannot build this one.
    agent_mark)
      jq -nc '{session_id:"s-result", hook_event_name:"SubagentStart",
               agent_id:"a17de311aa309cb52", agent_type:"general-purpose",
               prompt_id:"p-1", transcript_path:"/tmp/transcript.jsonl", cwd:"/tmp"}' ;;
    plain_question)
      jq -nc '{session_id:"s-plain-q", tool_name:"AskUserQuestion",
               tool_input:{questions:[{question:"Shall I update the gadget book?", header:"Next", options:[{label:"Yes", description:"Go on"}]}]}}' ;;
    plain_post)
      grep -q '^| Posting commands |' "$PROJ/AGENTS.md" \
        || printf '\n| Setting | Value |\n|---|---|\n| Posting commands | `ticketctl post --text` |\n' >> "$PROJ/AGENTS.md"
      jq -nc --arg d "$PROJ" '{session_id:"s-plain-p", cwd:$d, tool_input:{command:"ticketctl post --text \"The gadget book is ready.\""}}' ;;
    plain_turn)
      printf '%s\n' '{"type":"user","message":{"content":"Go."},"timestamp":"2999-01-01T00:00:00.000Z"}' \
        '{"type":"assistant","message":{"content":[{"type":"text","text":"The gadget book is updated."}]}}' > "$PLAIN_T"
      jq -nc --arg t "$PLAIN_T" '{session_id:"s-plain-t", hook_event_name:"Stop", transcript_path:$t, stop_hook_active:false, last_assistant_message:"The gadget book is updated."}' ;;
    turn_verdict)     seed_turn s-turn;     printf '%s' '{"session_id":"s-turn","hook_event_name":"Stop"}' ;;
    # The subagent's own calls and its own id: a turn marker is per agent, and a
    # SubagentStop with no agent_id judges nothing.
    turn_verdict_sub) seed_turn s-turn-sub sub-1
      printf '%s' '{"session_id":"s-turn-sub","hook_event_name":"SubagentStop","agent_id":"sub-1","agent_type":"Explore"}' ;;
    *) return 1 ;;
  esac
}

LEARN_T="${WORK}/learning-mode.jsonl"
learn_transcript(){
  printf '%s\n' '{"type":"user","message":{"content":"<command-message>harness:improve</command-message>\n<command-name>/harness:improve</command-name>"}}' \
    > "$LEARN_T"
}
gate_payload(){ # <event> <tool_use_id>
  jq -nc --arg e "$1" --arg u "$2" --arg d "$PROJ" \
    '{session_id:"s-gate", hook_event_name:$e, tool_name:"Bash", tool_input:{command:"bash scripts/test-thing.sh"},
      tool_use_id:$u, cwd:$d}'
}
ledger_payload(){ # <session> <tool> <command> <event> <tool_use_id> [agent_id]
  jq -nc --arg s "$1" --arg t "$2" --arg c "$3" --arg e "$4" --arg u "$5" --arg a "${6:-}" \
    '{session_id:$s, hook_event_name:$e, tool_name:$t, tool_input:{command:$c},
      tool_use_id:$u, transcript_path:"/tmp/transcript.jsonl"}
     + (if $a == "" then {} else {agent_id:$a} end)'
}
feed_pretool(){ # <payload>
  c=$(cmd_of PreToolUse '*' 0)
  # The command spells the script path through the plugin root, so without it
  # exported the seeding runs nothing and every later assertion about a seeded
  # ledger measures a hook that was never reached.
  printf '%s' "$1" \
    | ( cd "$PROJ" && CLAUDE_PLUGIN_ROOT="$ROOT" HARNESS_LOOP_DIR="$LEDGER" bash -c "$c" ) >/dev/null 2>&1
}
# Two PRIOR occurrences, so the call under test is the third and the default
# threshold of 3 is reached by the run being measured rather than by the setup.
seed_repeat(){
  feed_pretool "$(ledger_payload "$1" Bash "echo hi" PreToolUse tu-1)"
  feed_pretool "$(ledger_payload "$1" Bash "echo hi" PreToolUse tu-2)"
}
# The coarse gate needs 8 repeats of one bin inside the turn; 9 clears it.
seed_turn(){ # <session> [agent_id]
  i=1
  while [ "$i" -le 9 ]; do
    feed_pretool "$(ledger_payload "$1" Bash "ls dir${i}" PreToolUse "tv-${i}" "${2:-}")"
    i=$((i+1))
  done
}
# The check reads `git diff -U0`, so the file has to be COMMITTED with its
# headings and then grown one in the middle.
seed_misplaced(){
  L="$PROJ/ai-docs/learnings.md"
  printf '# log\n\n### one\nbody\n\n### two\nbody\n' > "$L"
  git -C "$PROJ" add ai-docs/learnings.md
  git -C "$PROJ" -c user.email=t@t -c user.name=t commit -q -m seed-learnings
  printf '# log\n\n### one\nbody\n\n### inserted\nbody\n\n### two\nbody\n' > "$L"
}

printf '\n== AC2 + AC3 + AC15b: every command runs against its own trigger ==\n'
covered=0
while IFS= read -r row; do
  [ -n "$row" ] || continue
  ev=${row%%|*}; rest=${row#*|}
  marker=${rest##*|}; rest=${rest%|*}
  stream=${rest##*|}; rest=${rest%|*}
  trig=${rest##*|}; matcher=${rest%|*}
  idx=${matcher##*|}; matcher=${matcher%|*}
  covered=$((covered+1))
  key="${ev}|${matcher}|${idx}"
  pay=$(payload_for "$trig") || { bad "${key}: no trigger defined for ${trig}"; continue; }

  RUN_ENV="HARNESS_LOOP_DIR=\"$LEDGER\" CLAUDE_PLUGIN_ROOT=\"$ROOT\" CLAUDE_PROJECT_DIR=\"$PROJ\""
  # A page long enough for every registered piece, so the last registration is
  # read against output rather than against the shipped page's current length.
  case "$trig" in glossary_*) RUN_ENV="$RUN_ENV HARNESS_GLOSSARY_PAGE=\"$GLOSSARY_FIXTURE\"" ;; esac
  # The model is a stub that finds nothing, so no real model is called and the names alone refuse.
  case "$trig" in plain_*) RUN_ENV="$RUN_ENV HARNESS_GLOSSARY_PAGE=\"$PLAIN_FIXTURE\" PATH=\"$WORK/plain-bin:\$PATH\"" ;; esac
  # The switch keeps the run silent and off the network; the data folder keeps it out of the person's cache.
  case "$trig" in repl_*) RUN_ENV="$RUN_ENV CLAUDE_PLUGIN_DATA=\"$WORK/repl-data\" HARNESS_REPL_OFF=1" ;; esac
  rows_before=$(ledger_rows s-result)
  run_hook "$ev" "$matcher" "$idx" "$pay" || continue

  case "$stream" in
    err) anchored "${key}: emits its own marker on stderr" "$ERR" "$marker" ;;
    out) anchored "${key}: emits its own marker on stdout" "$OUT" "$marker" ;;
    ctx)
      if one_object "${key}"; then
        check "${key}: the object names its own event" \
          "$(jq -r '.hookSpecificOutput.hookEventName // empty' "$OUT")" "$ev"
        prefixed "${key}: additionalContext carries its marker" \
          "$(jq -r '.hookSpecificOutput.additionalContext // empty' "$OUT")" "$marker"
      fi
      check "${key}: and nothing on stderr, which Claude Code discards at exit 0" "$(wc -c < "$ERR" | tr -d ' ')" "0" ;;
    sys)
      if one_object "${key}"; then
        prefixed "${key}: systemMessage carries its marker" "$(jq -r '.systemMessage // empty' "$OUT")" "$marker"
        # additionalContext at Stop CONTINUES the turn, and so does a decision: a
        # loop detector that kept the agent working would be the loop it reports.
        check "${key}: and carries nothing that continues the turn" \
          "$(jq -c '[has("hookSpecificOutput"), has("decision"), has("continue")]' "$OUT")" "[false,false,false]"
      fi
      check "${key}: and nothing on stderr, which Claude Code discards at exit 0" "$(wc -c < "$ERR" | tr -d ' ')" "0" ;;
    ask)
      if one_object "${key}"; then
        check "${key}: the decision is ask" "$(jq -r '.hookSpecificOutput.permissionDecision // empty' "$OUT")" "ask"
        prefixed "${key}: the ask reason carries its marker" \
          "$(jq -r '.hookSpecificOutput.permissionDecisionReason // empty' "$OUT")" "$marker"
        prefixed "${key}: and the same object's additionalContext carries the sentence for the agent" \
          "$(jq -r '.hookSpecificOutput.additionalContext // empty' "$OUT")" "$ASK_CONTEXT"
      fi
      check "${key}: and nothing on stderr, which Claude Code discards at exit 0" "$(wc -c < "$ERR" | tr -d ' ')" "0" ;;
    jq)
      one_object "${key}"
      ctx=$(jq -r '.hookSpecificOutput.additionalContext // .hookSpecificOutput.permissionDecisionReason // .reason // empty' "$OUT" 2>/dev/null)
      if [ -z "$ctx" ]; then bad "${key}: no jq-readable field on stdout alone"
      else case "$ctx" in "$marker"*) ok "${key}: the jq field carries its marker" ;;
                          *) bad "${key}: jq field [${ctx}] does not start with [${marker}]" ;; esac
      fi ;;
    brief)
      ctx=$(jq -r '.hookSpecificOutput.updatedInput.prompt // empty' "$OUT" 2>/dev/null)
      case "$ctx" in
        "Read "*"$marker"*) ok "${key}: the rewritten brief keeps the original and carries its marker" ;;
        *) bad "${key}: rewritten brief [${ctx:0:120}] lacks [${marker}]" ;;
      esac ;;
    off)
      check "${key}: silent with the off switch set" "$(( $(wc -c < "$OUT") + $(wc -c < "$ERR") ))" "0"
      check "${key}: and nothing made in the plugin's data folder" "$(ls -A "$WORK/repl-data" 2>/dev/null | wc -l | tr -d ' ')" "0"
      # A release address that resolves nowhere makes the unset run fail its download without the network.
      RUN_ENV="CLAUDE_PLUGIN_ROOT=\"$ROOT\" CLAUDE_PROJECT_DIR=\"$PROJ\" CLAUDE_PLUGIN_DATA=\"$WORK/repl-data\" REPL_RELEASE_BASE=file:///nonexistent env -u HARNESS_REPL_OFF"
      run_hook "$ev" "$matcher" "$idx" "$pay" || continue
      if one_object "${key}"; then
        prefixed "${key}: unset, its systemMessage carries the marker" "$(jq -r '.systemMessage // empty' "$OUT")" "$marker"
      fi ;;
    none)
      emitted=$(( $(wc -c < "$OUT") + $(wc -c < "$ERR") ))
      rows_after=$(ledger_rows s-result)
      # Emptiness alone is true for three distinct no-op paths, so the ledger
      # row is the non-vacuity witness. It has to be a DELTA: "the ledger has
      # rows" is already true once the first command of the pair has run, so a
      # second command that no-opped would pass that reading.
      check "${key}: accepted non-emitter emits 0 bytes" "$emitted" "0"
      check "${key}: and THIS run added exactly one ledger row, so it ran rather than no-opped" \
        "$((rows_after - rows_before))" "1" ;;
  esac

  # AC2 leg (ii), over the CONCATENATION of both streams.
  if grep -qF 'CLAUDE_PLUGIN_ROOT' "$OUT" "$ERR"; then
    bad "${key}: an unexpanded plugin-root token reached the output"
    grep -oF -m1 'CLAUDE_PLUGIN_ROOT' "$OUT" "$ERR"
  else
    ok "${key}: no unexpanded plugin-root token in either stream"
  fi
done <<EOF
$TABLE
EOF
check "the trigger table covers every command" "$covered" "$TOTAL"

printf '\n== AC15a: the markers are pairwise disjoint over the distinguishable commands ==\n'
# The two byte-identical pairs are excluded from the pair requirement and
# separated by their selection key instead; loop-index.sh contributes both of
# its texts.
MARKERS=$(printf '%s\n' "$TABLE" | awk -F'|' '{print $NF}' | grep -v '^$')
MARKERS=$(printf '%s\n%s\n%s' "$MARKERS" "$ASK_CONTEXT" "$BP_NOTICE" | sort -u)
MCOUNT=$(printf '%s\n' "$MARKERS" | wc -l | tr -d ' ')
check "distinct marker strings in the table" "$MCOUNT" "32"
clash=0
while IFS= read -r a; do
  while IFS= read -r b; do
    [ "$a" = "$b" ] && continue
    case "$a" in *"$b"*) bad "marker [$b] is a substring of [$a]"; clash=1 ;; esac
  done <<EOF2
$MARKERS
EOF2
done <<EOF3
$MARKERS
EOF3
[ "$clash" -eq 0 ] && ok "no marker is a substring of another" || true

printf '\n== AC15: a near-miss output fails the right assertion ==\n'
printf 'BLOCKED: git commit/pus on main\n' > "${WORK}/nearmiss"
got=$(first_line "${WORK}/nearmiss")
case "$got" in
  'BLOCKED: git commit/push on '*) bad "a near-miss string satisfied the anchored marker" ;;
  *) ok "the anchored marker rejects a near-miss (one character short)" ;;
esac
printf 'NOT-STALE\n' > "${WORK}/nearmiss2"
case "$(first_line "${WORK}/nearmiss2")" in
  'STALE'*) bad "an anchored match treated NOT-STALE as STALE" ;;
  *) ok "and it rejects a substring that is not a prefix" ;;
esac

# ---------------------------------------------------------------------------
printf '\n== AC6: the six root states, on an unguarded site ==\n'
# ---------------------------------------------------------------------------
# sh-syntax-check carries no harness-managed guard, so the root states can be
# read without the guard deciding the outcome first.
PRINTED(){ # the emitted reference, between "See " and the sentence end
  sed -n 's/.*See \(.*\)$/\1/p' "$ERR" | tail -1
}
BROKEN="$PROJ/scripts/broken.sh"
printf 'if [ 1 ]; then\n' > "$BROKEN"
SH_PAYLOAD=$(jq -nc --arg p "$BROKEN" '{tool_input:{file_path:$p}}')
state(){ # <env prefix> -> fills $OUT/$ERR
  RUN_ENV="$1"; run_hook PostToolUse 'Write|Edit' 1 "$SH_PAYLOAD"
}

# A plugin tree of its own, because states 4 and 5 chmod it and the real one
# must not be touched.
FAKE="${WORK}/plugin"
mkdir -p "${FAKE}/hooks/lib" "${FAKE}/rules"
cp "${ROOT}/hooks/lib/plugin-ref.sh" "${FAKE}/hooks/lib/plugin-ref.sh"
chmod 755 "${FAKE}/hooks/lib/plugin-ref.sh"
printf 'x\n' > "${FAKE}/rules/ast-index.md"

state "CLAUDE_PLUGIN_ROOT=\"$FAKE\""
S1=$(PRINTED)
assert_at address "state 1 (set, readable) prints a resolved absolute address" \
  "${S1%.}" "${FAKE}/" "rules/ast-index.md"

state "env -u CLAUDE_PLUGIN_ROOT"
S2=$(PRINTED)
case "$S2" in /*) bad "state 2 (unset) printed an absolute path" ;; *) ok "state 2 (unset) prints no absolute path" ;; esac
case "$S2" in *' /docs/'*|*' /rules/'*) bad "state 2 printed a root-relative path as an address" ;; *) ok "state 2 carries no bare /docs/ or /rules/ address" ;; esac

state 'CLAUDE_PLUGIN_ROOT='
S3=$(PRINTED)
check "state 3 (empty string) is byte-identical to state 2" "$S3" "$S2"

TGT="${FAKE}/rules/ast-index.md"
chmod 000 "$TGT"
# Run as root, a chmod 000 file stays readable: the state then cannot be built, which
# is no finding, and every leg comparing against it cannot run either.
S4_OK=0
if [ -r "$TGT" ]; then
  cannot "state 4 precondition: the target is still readable, so this state measures nothing"
else
  S4_OK=1; ok "state 4 precondition: the target is unreadable"
fi
state "CLAUDE_PLUGIN_ROOT=\"$FAKE\""
S4=$(PRINTED)
chmod 644 "$TGT"
if [ "$S4_OK" = 1 ]; then
  case "$S4" in *'read access to the plugin directory'*) ok "state 4 names the requirement" ;; *) bad "state 4 does not name the read requirement" ;; esac
  case "$S4" in *"$FAKE"*) ok "state 4 names the plugin directory" ;; *) bad "state 4 does not name the directory" ;; esac
  case "$S4" in *unset*|*'not set'*) bad "state 4 claims the variable is unset, which it is not" ;; *) ok "state 4 claims nothing about why" ;; esac
else
  cannot "state 4's three legs read that state, so they cannot run either"
fi

FAKE5="${WORK}/plugin5"
mkdir -p "${FAKE5}/hooks/lib" "${FAKE5}/rules"
cp "${ROOT}/hooks/lib/plugin-ref.sh" "${FAKE5}/hooks/lib/plugin-ref.sh"
chmod 755 "${FAKE5}/hooks/lib/plugin-ref.sh"
printf 'x\n' > "${FAKE5}/rules/ast-index.md"
chmod 000 "$FAKE5"
S5_OK=0
if [ -x "$FAKE5" ]; then
  cannot "state 5 precondition: the root is still traversable"
else
  S5_OK=1; ok "state 5 precondition: the root is not traversable"
fi
state "CLAUDE_PLUGIN_ROOT=\"$FAKE5\""
S5=$(PRINTED)
chmod 755 "$FAKE5"
if [ "$S4_OK$S5_OK" = 11 ]; then
  check "state 5 (root unreadable) is byte-identical to state 4 with its own root" \
    "${S5//"$FAKE5"/R}" "${S4//"$FAKE"/R}"
else
  cannot "state 5's comparison with state 4 needs both states built"
fi

# AC4a. The degenerate address is what an absence-only assertion cannot see.
FAKE6="${WORK}/plugin6"
mkdir -p "${FAKE6}/hooks/lib" "${FAKE6}/rules"
printf '#!/usr/bin/env bash\nexit 0\n' > "${FAKE6}/hooks/lib/plugin-ref.sh"
chmod 755 "${FAKE6}/hooks/lib/plugin-ref.sh"
printf 'x\n' > "${FAKE6}/rules/ast-index.md"
[ -z "$(bash "${FAKE6}/hooks/lib/plugin-ref.sh" rules/ast-index.md)" ] \
  && ok "state 6 precondition: the stand-in resolver exits 0 printing nothing" \
  || bad "state 6 precondition: the stand-in resolver printed something"
state "CLAUDE_PLUGIN_ROOT=\"$FAKE6\""
S6=$(PRINTED)
if [ "$S4_OK" = 1 ]; then
  check "state 6 (silent resolver) is byte-identical to state 4 with its own root" \
    "${S6//"$FAKE6"/R}" "${S4//"$FAKE"/R}"
else
  cannot "state 6's comparison with state 4 needs state 4 built"
fi
case "$S6" in '.') bad "state 6 emitted the degenerate 'See .'" ;; *) ok "state 6 emits a directory-naming address, not 'See .'" ;; esac

printf '\n== AC4a control: without the emptiness guard, state 6 degenerates ==\n'
# Degrading the OPERATOR: `||` is rebound to the ASSIGNMENT rc. Dropping the
# test but keeping the assignment would make the fallback unconditional, which
# is the vacuous shape Group A shipped once and caught.
C=$(cmd_of PostToolUse 'Write|Edit' 1)
# The pattern is passed QUOTED and the replacement BARE. Measured: an inline
# single-quoted pattern is re-expanded by bash and matches the wrong span, and a
# quoted replacement inserts its own quote characters into the command.
GUARD_PAT='2>/dev/null); [ -n "$a" ] ||'
GUARD_REPL='2>/dev/null) ||'
DEG=${C/"$GUARD_PAT"/$GUARD_REPL}
if [ "$DEG" = "$C" ]; then bad "the emptiness-guard degradation changed nothing"; else
  ok "emptiness-guard degradation applied"
  printf '%s' "$SH_PAYLOAD" | ( cd "$PROJ" && CLAUDE_PLUGIN_ROOT="$FAKE6" bash -c "$DEG" ) > "$OUT" 2> "${WORK}/deg.err"
  dg=$(sed -n 's/.*See \(.*\)$/\1/p' "${WORK}/deg.err" | tail -1)
  check "the degraded site emits the degenerate address" "$dg" "."
fi

printf '\n== AC4b: an address-level claim cannot be discharged by a command-level witness ==\n'
# The helper is the thing under test here: offering it the marker that proves
# the command fired, in place of the address, must be REJECTED rather than
# counted. Run in a subshell so the deliberate rejection does not score.
selfcheck=$( ok(){ :; }; bad(){ printf 'rejected\n'; }
  assert_at address "self-check" "[sh-syntax-check] " "/" "rules/ast-index.md" )
check "a command-level marker offered as an address witness is rejected" "$selfcheck" "rejected"
selfcheck2=$( ok(){ printf 'accepted\n'; }; bad(){ :; }
  assert_at address "self-check" "/plugin/rules/ast-index.md" "/" "rules/ast-index.md" )
check "and a real absolute address is accepted" "$selfcheck2" "accepted"
selfcheck3=$( ok(){ printf 'accepted\n'; }; bad(){ :; }
  assert_at command "self-check" "[sh-syntax-check] " "[sh-" "check] " )
check "a command-level claim IS dischargeable by a marker" "$selfcheck3" "accepted"

printf '\n== AC2 leg (ii) is load-bearing: a literal token in the output is caught ==\n'
# The original defect, reproduced: the resolved value is replaced in the printf
# ARGUMENT list by the literal token, exactly as the manifest carried it in
# every measured delivery.
TOK_PAT='"$a" >&2'
TOK_REPL="'\${CLAUDE_PLUGIN_ROOT}/rules/ast-index.md' >&2"
LEAK=${C/"$TOK_PAT"/$TOK_REPL}
if [ "$LEAK" = "$C" ]; then bad "the literal-token degradation changed nothing"; else
  ok "literal-token degradation applied"
  printf '%s' "$SH_PAYLOAD" | ( cd "$PROJ" && CLAUDE_PLUGIN_ROOT="$FAKE" bash -c "$LEAK" ) > "$OUT" 2> "$ERR"
  grep -qF 'CLAUDE_PLUGIN_ROOT' "$OUT" "$ERR" \
    && ok "and leg (ii) finds the unexpanded token, so its silence on the 19 is a measurement" \
    || bad "leg (ii) missed a literal token that IS in the output -- the absence assertion proves nothing"
fi

printf '\n== AC19 + AC20: plugin-ref.sh is reached the way production reaches it ==\n'
MODE=$(git -C "$ROOT" ls-files -s hooks/lib/plugin-ref.sh | awk '{print $1}')
check "plugin-ref.sh is committed executable" "$MODE" "100755"
"${ROOT}/hooks/lib/plugin-ref.sh" rules/ast-index.md > "${WORK}/bypath" 2>&1
check "it runs when invoked BY PATH, as the hooks invoke it" "$?" "0"
[ -s "${WORK}/bypath" ] && ok "and prints something on that path" || bad "by-path invocation printed nothing"
refs=$(jq -r '.hooks[][] | .hooks[] | .command' "$HOOKS" | grep -oF 'plugin-ref.sh' | wc -l | tr -d ' ')
pre=$(jq -r '.hooks[][] | .hooks[] | .command' "$HOOKS" | grep -oF '=$("$r"/hooks/lib/plugin-ref.sh' | wc -l | tr -d ' ')
check "every plugin-ref.sh reference is a captured call, never inlined into a format" "$pre" "$refs"

# ---------------------------------------------------------------------------
printf '\n== AC11a: the perturbed anchors ==\n'
# ---------------------------------------------------------------------------
PROP=$(cmd_of PreToolUse 'Edit|Write' 0)
# The un-normalised matcher, for the "silent before the fix" half. Both
# substitutions are asserted to have landed.
NORM_PAT='pd=$(cd "${CLAUDE_PROJECT_DIR:-$PWD}" 2>/dev/null && pwd -P)'
NORM_REPL='pd="${CLAUDE_PROJECT_DIR:-$PWD}"'
KEY_PAT='k="${kd:-$d}/$bn"'
KEY_REPL='k="$file_path"'
UNNORM=${PROP/"$NORM_PAT"/$NORM_REPL}
UNNORM=${UNNORM/"$KEY_PAT"/$KEY_REPL}
if [ "$UNNORM" = "$PROP" ]; then bad "the un-normalised variant is identical to the shipped command"; else
  ok "un-normalised variant built (both substitutions landed)"
fi

fire_prop(){ # <command> <anchor> <file_path> <cwd>
  printf '%s' "$(jq -nc --arg p "$3" '{tool_input:{file_path:$p}}')" \
    | ( cd "$4" && CLAUDE_PLUGIN_ROOT="$ROOT" CLAUDE_PROJECT_DIR="$2" bash -c "$1" ) > "$OUT" 2> "$ERR"
}
ctx_of_out(){ jq -r '.hookSpecificOutput.additionalContext // empty' "$OUT" 2>/dev/null; }
fired(){ case "$(ctx_of_out)" in '[propagation-rule-reminder] You are editing'*) return 0 ;; esac; return 1; }

fire_prop "$PROP" "${PROJ_PHYS}/" "${PROJ_PHYS}/AGENTS.md" "$PROJ_PHYS"
fired && ok "(a) trailing-slash anchor FIRES after normalisation" || bad "(a) trailing-slash anchor is silent"
fire_prop "$UNNORM" "${PROJ_PHYS}/" "${PROJ_PHYS}/AGENTS.md" "$PROJ_PHYS"
fired && bad "(a) the un-normalised matcher already fired, so normalisation is not what fixed it" \
      || ok "(a) and it was silent before normalisation"

[ "$PROJ" != "$PROJ_PHYS" ] \
  && ok "AC11b precondition: /tmp diverges from its physical spelling (${PROJ} vs ${PROJ_PHYS})" \
  || cannot "AC11b precondition: /tmp does not diverge on this machine, so case (b) cannot be measured here"
if [ "$PROJ" != "$PROJ_PHYS" ]; then
  fire_prop "$PROP" "$PROJ" "${PROJ_PHYS}/AGENTS.md" "$PROJ_PHYS"
  fired && ok "(b) a /tmp anchor against a /private/tmp path FIRES after normalisation" || bad "(b) realpath divergence is silent"
  fire_prop "$UNNORM" "$PROJ" "${PROJ_PHYS}/AGENTS.md" "$PROJ_PHYS"
  fired && bad "(b) the un-normalised matcher already fired" || ok "(b) and it was silent before normalisation"
fi

fire_prop "$PROP" "$(basename "$PROJ_PHYS")" "${PROJ_PHYS}/AGENTS.md" "$(dirname "$PROJ_PHYS")"
fired && ok "(c) a relative anchor FIRES after normalisation" || bad "(c) relative anchor is silent"
fire_prop "$UNNORM" "$(basename "$PROJ_PHYS")" "${PROJ_PHYS}/AGENTS.md" "$(dirname "$PROJ_PHYS")"
fired && bad "(c) the un-normalised matcher already fired" || ok "(c) and it was silent before normalisation"

# (d) is NOT normalisable: a subdirectory is a valid absolute directory, just
# the wrong one. Recorded as a documented invocation condition and asserted as
# a silent-verdict control rather than claimed as fixed.
fire_prop "$PROP" "${PROJ_PHYS}/docs" "${PROJ_PHYS}/AGENTS.md" "$PROJ_PHYS"
fired && bad "(d) a non-root anchor fired, which the documented invocation condition says it cannot" \
      || ok "(d) a non-root anchor is silent -- the documented invocation condition, not a fix"

printf '\n== AC11a: the unusable-anchor diagnostic, in TWO parts ==\n'
# An end-to-end assertion here fails BY DESIGN: harness-managed.sh reads the
# same anchor expression and both its markers need it traversable, so on a
# broken anchor the hook exits before the diagnostic can run.
GUARD_PREFIX='"${CLAUDE_PLUGIN_ROOT}"/hooks/lib/harness-managed.sh || exit 0; '
POSTGUARD=${PROP#"$GUARD_PREFIX"}
if [ "$POSTGUARD" = "$PROP" ]; then
  bad "the guard prefix strip changed nothing -- part 1 would silently test the shadowed path and pass for the wrong reason"
else
  ok "guard-prefix strip applied, so part 1 tests the post-guard fragment"
  DIAG='[propagation-rule-reminder] anchor unusable: '
  fire_prop "$POSTGUARD" "${PROJ_PHYS}/no-such-anchor" "${PROJ_PHYS}/AGENTS.md" "$PROJ_PHYS"
  one_object "part 1: the diagnostic" \
    && prefixed "part 1: the post-guard fragment delivers the diagnostic on an unusable anchor" "$(ctx_of_out)" "$DIAG"
  fire_prop "$POSTGUARD" "$PROJ_PHYS" "${PROJ_PHYS}/AGENTS.md" "$PROJ_PHYS"
  grep -qF "$DIAG" "$OUT" "$ERR" && bad "part 1: the diagnostic also fires on a USABLE anchor" \
                                 || ok "part 1: and stays silent on a usable anchor"
fi
fire_prop "$PROP" "${PROJ_PHYS}/no-such-anchor" "${PROJ_PHYS}/AGENTS.md" "$PROJ_PHYS"
TOTAL_BYTES=$(( $(wc -c < "$OUT") + $(wc -c < "$ERR") ))
check "part 2: the FULL command emits 0 bytes on the same anchor (the shadowing is real)" "$TOTAL_BYTES" "0"

# ---------------------------------------------------------------------------
printf '\n== AC8 + AC13: the real hook on a class the earlier path patterns matched ==\n'
# ---------------------------------------------------------------------------
PREFIX_PATTERN=$(bash "${ROOT}/scripts/check-propagation-patterns.sh" --print-prefix-pattern)
[ -n "$PREFIX_PATTERN" ] && ok "the earlier case pattern is a committed constant, read from one place" \
                         || bad "could not read the earlier pattern"
matched_before(){ CLAUDE_PLUGIN_ROOT="${WORK}/elsewhere/plugin" eval "case \"\$1\" in ${PREFIX_PATTERN}) return 0 ;; esac; return 1"; }
matched_before "${PROJ_PHYS}/.claude/skills/deploy/SKILL.md" \
  && ok "the earlier path patterns matched a project-local .claude/skills/*/SKILL.md" \
  || bad "the earlier path patterns no longer match that class, so AC13 has lost its witness"
matched_before "${PROJ_PHYS}/agents/design.md" \
  && bad "the earlier path patterns matched agents/design.md, which they could not in a consuming project" \
  || ok "and they did NOT match agents/design.md -- the dead half of the old set, reproduced"

fire_prop "$PROP" "$PROJ_PHYS" "${PROJ_PHYS}/.claude/skills/deploy/SKILL.md" "$PROJ_PHYS"
fired && ok "the REAL hook fires on .claude/skills/deploy/SKILL.md" \
      || bad "the real hook is silent on the class the tenth path pattern restored"

printf '\n== AC11: the five bound controls stay silent through the real hook ==\n'
for c in my-agents/notes.md sub-agents/x.md src/docs/readme.md node_modules/x/docs/a.md vendor/scripts/build.sh; do
  : > "${PROJ_PHYS}/${c}"
  fire_prop "$PROP" "$PROJ_PHYS" "${PROJ_PHYS}/${c}" "$PROJ_PHYS"
  fired && bad "control ${c} fired through the real hook" || ok "control ${c} is silent"
done
SIB=$(mktemp -d /tmp/gh75-sibling.XXXXXX); SIB_PHYS=$(cd "$SIB" && pwd -P)
: > "${SIB_PHYS}/AGENTS.md"
fire_prop "$PROP" "$PROJ_PHYS" "${SIB_PHYS}/AGENTS.md" "$PROJ_PHYS"
fired && bad "a sibling project's AGENTS.md fired -- the anchor is not holding" \
      || ok "a sibling project's AGENTS.md is silent"
rm -rf "$SIB"

# ---------------------------------------------------------------------------
printf '\n== AC14: a guarded hook no-ops in a marker-free directory, and says so by not firing ==\n'
# ---------------------------------------------------------------------------
GUARDED=$(jq -r '.hooks | to_entries[] | .key as $ev | .value[] | (.matcher // "-") as $m
                 | .hooks | to_entries[] | select(.value.command|test("harness-managed"))
                 | [$ev, $m, (.key|tostring)] | @tsv' "$HOOKS")
gn=$(printf '%s\n' "$GUARDED" | wc -l | tr -d ' ')
[ "$gn" -gt 0 ] && ok "${gn} commands carry the harness-managed guard" || bad "no command carries the guard"
while IFS=$(printf '\t') read -r ev matcher idx; do
  [ -n "${ev:-}" ] || continue
  key="${ev}|${matcher}|${idx}"
  # The guard reads CLAUDE_PROJECT_DIR, so the marker-free dir has to be the
  # anchor as well as the cwd or the guard would still find the real project.
  c=$(cmd_of "$ev" "$matcher" "$idx")
  pay=$(jq -nc --arg p "${MARKERLESS}/AGENTS.md" '{tool_input:{file_path:$p, command:"git commit -m x", content:"### x\n"}, hook_event_name:"SessionStart", session_id:"s-guard"}')
  printf '%s' "$pay" | ( cd "$MARKERLESS" && CLAUDE_PLUGIN_ROOT="$ROOT" CLAUDE_PROJECT_DIR="$MARKERLESS" bash -c "$c" ) > "$OUT" 2> "$ERR"
  rc=$?
  n=$(( $(wc -c < "$OUT") + $(wc -c < "$ERR") ))
  if [ "$rc" -eq 0 ] && [ "$n" -eq 0 ]; then ok "${key}: silent and rc 0 in a marker-free directory"
  else bad "${key}: emitted ${n} bytes / rc ${rc} in a marker-free directory"; fi
done <<EOF4
$GUARDED
EOF4
[ -f "${MARKERLESS}/AGENTS.md" ] && bad "the marker-free fixture is not marker-free" \
                                 || ok "the marker-free fixture carries neither marker, so the silence above is the guard"

# ---------------------------------------------------------------------------
printf '\n== AC7 + AC17: the read allowance, and the method bullets that state it ==\n'
# ---------------------------------------------------------------------------
# An address the agent may not open is no better than the literal token this
# task removed, so the allowance is part of the fix rather than paperwork.
# Everything below runs `case` against the glob as the shell sees it; `*` and
# `**` both cross slashes there, which is the behaviour the permission entry
# relies on.
TPL="${ROOT}/templates/project/.claude/settings.json"
# Everything after this reads the parsed copy, so a template that does not
# parse cannot reach the assertions as an empty allow list.
jq -e . "$TPL" > "${WORK}/tpl.json" && ok "the shipped template parses" || bad "the shipped template does not parse"
jq -r '.permissions.allow[] | select(startswith("Read(")) | select(test("plugins/cache"))' "${WORK}/tpl.json" > "${WORK}/cache-allow.txt"
n_cache=$(grep -c . "${WORK}/cache-allow.txt")
check "exactly one cache-rooted Read allowance ships in the template" "$n_cache" "1"
ENTRY=$(head -1 "${WORK}/cache-allow.txt")

# 14 version directories coexist in the live cache, so a version literal here
# would break on the next upgrade rather than at install time. The emptiness
# guard comes first because every pattern below is satisfied by an empty entry.
if [ -z "$ENTRY" ]; then bad "no cache-rooted allowance to examine -- the assertions below would be vacuous"; else
  case "$ENTRY" in
    *[0-9]*) bad "the allowance carries a version literal: [${ENTRY}]" ;;
    *) ok "the allowance carries no version literal" ;;
  esac
fi

GLOB=${ENTRY#Read(}; GLOB=${GLOB%)}
GLOB="${HOME}${GLOB#\~}"
case "$GLOB" in
  "${HOME}/"*) ok "the allowance expands to an absolute glob under \$HOME: [${GLOB}]" ;;
  *) bad "the allowance does not expand under \$HOME: [${GLOB}]" ;;
esac

# CLAUDE_PLUGIN_ROOT is accepted ONLY when it already names a cache install.
# Under this repo's own documented dev mode (`claude --plugin-dir <source
# tree>`) it names the SOURCE TREE, which no cache-rooted glob can match -- so
# taking it unconditionally turns the documented dev setup into a false RED
# (measured: 2 of these legs fail under it). Falling through reaches the glob
# loop below, which has its own loud could-not-run branch.
live_root=""
case "${CLAUDE_PLUGIN_ROOT:-}" in
  # The `*` crosses slashes, so the pattern alone gates on the path's SHAPE and
  # admits a cache-shaped directory that does not exist, or another plugin's
  # install. Measured without the readability test: a non-existent
  # .../cache/fake-market/harness/9.9.9 gave 119/0 while printing "the live
  # install root resolved" -- a false GREEN on a liveness claim the message
  # makes in words; another plugin's install reddened the two glob legs instead
  # of falling through. The `-r` test is the same precondition the glob loop
  # below already applies, so both paths now agree on what "live" means.
  "${HOME}"/.claude/plugins/cache/*)
    [ -r "${CLAUDE_PLUGIN_ROOT}/docs/agents-method.md" ] && live_root="${CLAUDE_PLUGIN_ROOT}" ;;
esac
if [ -z "$live_root" ]; then
  for m in "${HOME}"/.claude/plugins/cache/*/harness/*/docs/agents-method.md; do
    [ -r "$m" ] || continue
    live_root=$(cd -- "$(dirname -- "$m")/.." && pwd); break
  done
fi
if [ -n "$live_root" ]; then
  # Labelled "an installed root", not "the live one". The loop above breaks on
  # the first readable match of an UNORDERED glob, and the shell's order is not
  # the version order -- on a machine with several cached roots it picks the
  # lowest-sorting one, which is almost never the running version. That is
  # harmless for what this leg tests (the allowance is version-agnostic by
  # construction) but the old label claimed more than was measured.
  ok "an installed harness root resolved: ${live_root}"
  case "$live_root" in
    $GLOB) ok "the allowance matches that installed root" ;;
    *) bad "the allowance does not match the installed root [${live_root}]" ;;
  esac
  case "${live_root}/docs/agents-method.md" in
    $GLOB) ok "and it matches a method file inside that root, which is what gets read" ;;
    *) bad "the allowance does not match a method file under that root" ;;
  esac

  # Stronger than the single representative above and still fixed-count: EVERY
  # cached harness root must match, so a pass cannot depend on which one the
  # glob loop happened to reach first. No root count is written down here -- it
  # is a property of whoever's machine runs this.
  miss=""; nroots=0
  for m in "${HOME}"/.claude/plugins/cache/*/harness/*/docs/agents-method.md; do
    [ -r "$m" ] || continue
    r=$(cd -- "$(dirname -- "$m")/.." && pwd); nroots=$((nroots + 1))
    case "$r" in $GLOB) ;; *) miss="${miss} ${r}" ;; esac
  done
  if [ "$nroots" = 0 ]; then
    cannot "AC7: no cached harness root to check the allowance against"
  elif [ -n "$miss" ]; then
    bad "the allowance misses installed roots:${miss}"
  else
    ok "the allowance matches ALL ${nroots} cached harness roots"
  fi
else
  cannot "AC7's installed-root leg: no readable harness under ~/.claude/plugins/cache"
fi

# The marketplace segment is deliberately a name no marketplace here uses, so a
# pass proves the `*` is a wildcard and not a coincidence with the real one.
for v in 0.0.1 99.99.99; do
  synth="${HOME}/.claude/plugins/cache/some-marketplace/harness/${v}/docs/agents-method.md"
  case "$synth" in
    $GLOB) ok "the allowance survives an upgrade to ${v}" ;;
    *) bad "the allowance misses version ${v}: [${synth}]" ;;
  esac
done

for neg in "${HOME}/.ssh/config" "${HOME}/.claude/plugins/cache/some-marketplace/other-plugin/0.1.0/docs/x.md"; do
  case "$neg" in
    $GLOB) bad "the allowance reaches outside the harness install: [${neg}]" ;;
    *) ok "control: the allowance does not reach ${neg}" ;;
  esac
done

# A preserved control. What is degraded is the glob ITSELF: degrading a nearby
# token would leave the allowance version-agnostic and the control would pass
# while measuring nothing. Changing this invalidates AC7.
PIN_PAT='/harness/**'
PIN_REPL='/harness/0.0.1/**'
PINNED=${GLOB/"$PIN_PAT"/$PIN_REPL}
if [ "$PINNED" = "$GLOB" ]; then bad "the version-pinned degradation did not land -- the control measures nothing"; else
  ok "version-pinned degradation built"
  later="${HOME}/.claude/plugins/cache/some-marketplace/harness/99.99.99/docs/agents-method.md"
  case "$later" in
    $PINNED) bad "the version-pinned variant still matched a later version, so this control cannot fail" ;;
    *) ok "the version-pinned variant is BLIND to a later version -- the specific defect the glob avoids" ;;
  esac
fi

# The oracle for "deny byte-untouched" is an ENUMERATED committed constant.
# Not the other settings file: an identical edit to BOTH would satisfy a
# cross-file comparison while the list changed. Not `git show HEAD:` either --
# that goes vacuous the moment this change is committed, because HEAD then
# holds the new content and the leg compares it against itself. Sixteen
# enumerated entries fail whenever anyone edits the list, at any later date.
DENY_EXPECTED=$(jq -Sc . <<'DENYJSON'
[ "Edit(**/.env)",
  "Edit(**/secrets.json)",
  "Read(**/.env)",
  "Read(**/*.keys)",
  "Read(**/secrets.json)",
  "Read(**/*Secrets*)",
  "Read(**/.DS_Store)",
  "Read(**/*.log)",
  "Read(.idea/**)",
  "Read(.vscode/**)" ]
DENYJSON
)
check "the template's deny list is exactly the committed 10 entries" \
  "$(jq -Sc '.permissions.deny' "$TPL")" "$DENY_EXPECTED"

# Secondary, and REPORTED rather than asserted. The two files' deny lists were
# measured identical before this change, but the spec records that as an
# observation about a pair with no sync group -- so a failing `check` here
# would be a contract, blocking a suite in AGENTS.md check 4's list on a
# property no artefact stands behind. It prints its finding and never fails;
# the enumerated leg above is what guards the property the change was approved
# under. Make this a `check` only once the pair is a declared sync group.
if [ "$(jq -Sc '.permissions.deny' "$TPL")" = "$(jq -Sc '.permissions.deny' "${ROOT}/.claude/settings.json")" ]; then
  printf '  note the template deny list still agrees with this repo own -- observation, not asserted\n'
else
  printf '  note the template and this repo deny lists have DIVERGED -- observation, not asserted; see the spec Open observations row\n'
fi

awk '/^## Permissions$/{f=1;next} /^## /{f=0} f' "${ROOT}/docs/agents-method.md" > "${WORK}/perms.md"
[ -s "${WORK}/perms.md" ] && ok "the method's § Permissions section extracted" \
                          || bad "could not extract § Permissions from docs/agents-method.md"
grep -qF 'read access to the installed plugin directory' "${WORK}/perms.md" \
  && ok "§ Permissions names the plugin directory as read-allowed (AC7)" \
  || bad "§ Permissions carries no read-allowance bullet for the plugin directory"
grep -qF 'installed copy' "${WORK}/perms.md" \
  && grep -qF 'registry.json' "${WORK}/perms.md" \
  && ok "§ Permissions carries the source-repository boundary, naming the registry (AC17)" \
  || bad "§ Permissions carries no installed-copy boundary bullet naming registry.json"

# ---------------------------------------------------------------------------
printf '\n== the fetch a could-not-run names runs unprompted; a fetch naming a program or a refspec still asks ==\n'
# ---------------------------------------------------------------------------
# The host's matcher is modelled by the shell's glob: `Bash(P:*)` is P alone or
# P and a space, even when P carries a `*` of its own, any other `Bash(G)` is the
# glob G, and an ask rule wins over an allow rule. A refspec can write a local
# branch (`+feature:main`), so a fetch carrying a colon asks; its row ends in
# `**` because one ending in `:*` would be that literal prefix.
decide(){ # <command> <allow list> <ask list> -> ask | allow | none
  for list in "$3" "$2"; do
    while IFS= read -r rule; do
      case "$rule" in Bash\(*\)) ;; *) continue ;; esac
      g=${rule#Bash(}; g=${g%)}
      case "$g" in
        *:\*) p=${g%:\*}; case "$1" in "$p"|"$p "*) [ "$list" = "$3" ] && echo ask || echo allow; return ;; esac ;;
        *) case "$1" in $g) [ "$list" = "$3" ] && echo ask || echo allow; return ;; esac ;;
      esac
    done < "$list"
  done
  echo none
}
for sf in "${ROOT}/.claude/settings.json" "$TPL"; do
  name=${sf#"${ROOT}/"}
  if ! jq -r '.permissions.allow[]' "$sf" > "${WORK}/allow.txt" || ! jq -r '.permissions.ask[]' "$sf" > "${WORK}/ask.txt"; then
    bad "${name}: its permission lists do not parse"; continue
  fi
  for row in 'Bash(git fetch:*)' 'Bash(git remote set-branches:*)'; do
    grep -qxF -- "$row" "${WORK}/allow.txt" && ok "${name} allows ${row}" || bad "${name} does not allow ${row}"
  done
  for row in 'Bash(git fetch --upl*)' 'Bash(git fetch * --upl*)' 'Bash(git fetch *:**)'; do
    grep -qxF -- "$row" "${WORK}/ask.txt" && ok "${name} asks ${row}" || bad "${name} does not ask ${row}"
  done
  for c in 'git fetch origin main' 'git fetch --unshallow' 'git fetch --refetch --no-filter origin main' \
           'git remote set-branches --add origin main'; do
    check "${name}: [${c}] runs unprompted" "$(decide "$c" "${WORK}/allow.txt" "${WORK}/ask.txt")" "allow"
  done
  for c in 'git fetch --upload-pack=/x origin' 'git fetch --upl=/x origin' 'git fetch --upl /x origin' \
           'git fetch origin main --uploa=/x' 'git fetch -q origin --upload-pack /x' \
           'git fetch origin +feature:main' 'git fetch . HEAD:main' 'git fetch origin main:main' \
           'git fetch origin refs/heads/x:refs/heads/main'; do
    check "${name}: [${c}] asks" "$(decide "$c" "${WORK}/allow.txt" "${WORK}/ask.txt")" "ask"
  done
done
printf 'Bash(git fetch *:*)\n' > "${WORK}/ask-prefix.txt"
check "control: [Bash(git fetch *:*)] is a literal prefix, so a refspec fetch still runs unprompted" \
  "$(decide 'git fetch origin +feature:main' "${WORK}/allow.txt" "${WORK}/ask-prefix.txt")" "allow"

# The ask rows cover every spelling git takes only while --upl is the shortest
# prefix it reads as the option; a shorter one it accepted would slip past them.
FP="${WORK}/fetch-probe"
git init -q -b main "${FP}/up" && git -C "${FP}/up" -c user.email=t@t -c user.name=t commit -q --allow-empty -m s \
  && git clone -q "${FP}/up" "${FP}/wc" 2>/dev/null
if [ -d "${FP}/wc/.git" ]; then
  for o in --u --up --upl; do
    printf '#!/bin/sh\n: > "$0.ran"\nexit 1\n' > "${FP}/prog${o}"; chmod +x "${FP}/prog${o}"
    git -C "${FP}/wc" fetch "${o}=${FP}/prog${o}" origin > "${FP}/out${o}" 2>&1
  done
  for o in --u --up; do
    if grep -q 'ambiguous option' "${FP}/out${o}" && [ ! -e "${FP}/prog${o}.ran" ]; then ok "git refuses ${o} as ambiguous"
    else bad "git no longer refuses ${o} as ambiguous: widen the ask rows to it"; fi
  done
  [ -e "${FP}/prog--upl.ran" ] && ok "git runs the program --upl names" || bad "git did not run the program --upl names"
else
  cannot "the upload-pack abbreviation probe: no throwaway clone could be made"
fi


# ---------------------------------------------------------------------------
# The gate guard, leg by leg (PreToolUse|Bash index 6).
#
# Until this section existed the suite carried exactly ONE trigger for this
# hook -- `bash scripts/test-thing.sh | tail -3` -- which proves the pipe leg
# and says nothing about the other five. Two legs were then added and one
# narrowed; without a positive control per leg those are gates that cannot
# fail, which is the defect class this repository's own log documents most.
#
# Ground truth for every row below is "does the construct discard a gate
# verdict", decided from shell semantics, not from what the guard happens to
# do. The three degradation blocks at the end delete one change each and
# require the pre-change behaviour to come back.
# ---------------------------------------------------------------------------
printf '\n== the gate guard, leg by leg ==\n'

GATE_CMD=$(cmd_of PreToolUse Bash 6)
[ -n "$GATE_CMD" ] && ok "the gate guard command extracted" \
                   || bad "could not extract the gate guard at PreToolUse|Bash index 6"

gate_verdict(){ # <command-string> <hook-command> [plugin-root] [shell] -> BLOCK | pass
  jq -nc --arg c "$1" '{tool_input:{command:$c}}' > "${WORK}/gate.json"
  ( cd "$PROJ" && CLAUDE_PLUGIN_ROOT="${3:-$ROOT}" "${4:-bash}" -c "$2" ) \
    < "${WORK}/gate.json" > "${WORK}/gate.out" 2> "${WORK}/gate.err"
  if [ "$?" -eq 0 ]; then printf 'pass'; else printf 'BLOCK'; fi
}
gate_case(){ # <want> <label> <command-string>
  check "$2" "$(gate_verdict "$3" "$GATE_CMD")" "$1"
}

# --- the four legs that predate this change (regression cover) --------------
gate_case BLOCK "pipe into a pager is refused"            'bash scripts/test-x.sh | tail -3'
gate_case BLOCK "a trailing || true is refused"           'bash scripts/run-checks.sh || true'
gate_case BLOCK "output into /dev/null is refused"        'bash scripts/test-x.sh > /dev/null'
gate_case BLOCK "a gate inside a for loop is refused"     'for f in a b; do bash scripts/test-x.sh; done'

# --- new leg 1: the manifest parse is a gate -------------------------------
gate_case BLOCK "a jq -e manifest parse into /dev/null is refused" \
  'jq -e . hooks/hooks.json > /dev/null'
gate_case BLOCK "jq --exit-status counts the same"        'jq --exit-status . x.json | head -1'
gate_case pass  "bare jq, with no verdict flag, is an ordinary read" \
  'jq . hooks/hooks.json | head -20'

# --- new leg 2: two shell gates in one conjunction -------------------------
gate_case BLOCK "two shell gates joined with && are refused" \
  'bash -n x.sh && bash scripts/test-x.sh'
gate_case BLOCK "and so are two suites"                   'bash scripts/test-a.sh && bash scripts/test-b.sh'
gate_case pass  "a package-manager conjunction is NOT in scope (narrowed on purpose)" \
  'npm ci && npm test'
# This leg keys on its OWN pattern, wider than the gate set on the shell side:
# NEITHER side here is a gate for any other leg, and the conjunction is still
# refused. That is the recorded incident's exact spelling, and the claim is
# pinned here because docs/claude-tools-hierarchy.md now states it in prose.
gate_case BLOCK "two shell scripts, neither test-named, are still refused" \
  'bash -n a.sh && bash b.sh'
gate_case pass  "and a single bash -n stays untouched"  'bash -n a.sh'

# --- narrowed leg 3: direction matters for the banner ----------------------
# `gate ; banner` discards the gate rc (the chain reports the banner's 0).
# `banner ; gate` cannot discard anything: the gate is last, so its status IS
# the command status. The guard blocked both until this change.
gate_case BLOCK "a gate FOLLOWED by a banner is refused"  'bash scripts/test-x.sh; echo "=== done ==="'
gate_case BLOCK "banner between two gates is refused"     'bash scripts/test-a.sh; echo "=== b ==="; bash scripts/test-b.sh'
gate_case pass  "a banner BEFORE a single gate is allowed (gate is last)" \
  'echo "=== tests ==="; bash scripts/test-x.sh'
gate_case pass  "gate && banner is allowed (&& propagates the failure)" \
  'bash scripts/test-x.sh && echo "=== done ==="'

# --- documented carve-outs stay open --------------------------------------
gate_case pass  "a cd prefix is not a second gate"        'cd /x && bash scripts/test-x.sh'
gate_case pass  "a [ -n ] guard is not a second gate"     '[ -n "$x" ] && bash scripts/test-x.sh'
gate_case pass  "the load-bearing xargs syntax sweep is untouched" \
  "git ls-files -z '*.sh' | xargs -0 -n1 bash -n"

printf '\n== the shared vocabulary file: sourced, and failing open when it cannot be ==\n'
# The guard runs before the `.`, because a `.` that cannot open its file ends a POSIX
# shell before any `|| exit 0` is reached; nothing states which shell runs an inline
# hook, so every leg runs under sh and dash as well as bash.
check "the command carries no inline pattern of its own" "$(printf '%s' "$GATE_CMD" | grep -c "G='")" "0"
FO="${WORK}/failopen"
mkdir -p "${FO}/absent" "${FO}/unread/hooks/lib" "${FO}/empty/hooks/lib"
cp "${ROOT}/hooks/lib/gate-pattern.sh" "${FO}/unread/hooks/lib/"; chmod 000 "${FO}/unread/hooks/lib/gate-pattern.sh"
printf 'B=x\n' > "${FO}/empty/hooks/lib/gate-pattern.sh"
UNREAD_OK=1
if [ -r "${FO}/unread/hooks/lib/gate-pattern.sh" ]; then
  UNREAD_OK=0; cannot "the unreadable fixture is readable, so the unreadable-file legs below cannot run"
fi
PIPED='bash scripts/test-x.sh | tail -3'
# The shell list is read from HB_SHELLS so the runner's suite can name one that is absent.
for sh in ${HB_SHELLS:-bash sh dash}; do
  if ! command -v "$sh" >/dev/null 2>&1; then cannot "${sh} is not installed, so its four legs cannot run"; continue; fi
  check "${sh}: present, the piped gate is refused" "$(gate_verdict "$PIPED" "$GATE_CMD" "$ROOT" "$sh")" "BLOCK"
  check "${sh}: absent file fails open" "$(gate_verdict "$PIPED" "$GATE_CMD" "${FO}/absent" "$sh")" "pass"
  if [ "$UNREAD_OK" = 1 ]; then
    check "${sh}: unreadable file fails open" "$(gate_verdict "$PIPED" "$GATE_CMD" "${FO}/unread" "$sh")" "pass"
  else
    cannot "${sh}: unreadable file fails open"
  fi
  check "${sh}: a file leaving G empty fails open" "$(gate_verdict "$PIPED" "$GATE_CMD" "${FO}/empty" "$sh")" "pass"
done
chmod 644 "${FO}/unread/hooks/lib/gate-pattern.sh"

printf '\n== degradation controls: each change, deleted, brings the old behaviour back ==\n'

# (1) the jq alternative, removed from $G -- which lives in the shared vocabulary file
# the command sources, so the degradation is a plugin root of its own.
JQ_ALT='|jq[[:space:]]+(-[A-Za-z]*e[A-Za-z]*|--exit-status)[[:space:]]'
DEGROOT="${WORK}/degroot"
mkdir -p "${DEGROOT}/hooks/lib"
cp "${ROOT}/hooks/lib/plugin-ref.sh" "${DEGROOT}/hooks/lib/"
GP=$(cat "${ROOT}/hooks/lib/gate-pattern.sh")
printf '%s\n' "${GP/"$JQ_ALT"/}" > "${DEGROOT}/hooks/lib/gate-pattern.sh"
if cmp -s "${ROOT}/hooks/lib/gate-pattern.sh" "${DEGROOT}/hooks/lib/gate-pattern.sh"; then
  bad "the jq-alternative degradation changed nothing -- the control is vacuous"; else
  ok "jq-alternative degradation applied"
  check "without it the manifest parse goes unflagged again" \
    "$(gate_verdict 'jq -e . hooks/hooks.json > /dev/null' "$GATE_CMD" "$DEGROOT")" "pass"
fi

# (2) the && leg, removed entirely
AND_LEG='[ -z "$bad" ] && echo "$cmd" | grep -qE "$B[^;|]*&$B" && bad='"'"'joined to a SECOND shell gate with &&, so the first verdict is unreadable and one legitimate non-zero truncates the rest'"'"'; '
DEG_AND=${GATE_CMD/"$AND_LEG"/}
if [ "$DEG_AND" = "$GATE_CMD" ]; then bad "the &&-leg degradation changed nothing -- the control is vacuous"; else
  ok "&&-leg degradation applied"
  check "without it two joined shell gates go unflagged again" \
    "$(gate_verdict 'bash -n x.sh && bash scripts/test-x.sh' "$DEG_AND")" "pass"
fi

# (3) the banner leg, reverted to its pre-change predicate. This reproduces the
# false positive on demand, which is the only way the narrowing is falsifiable:
# with the narrow form alone, "it does not block this" is indistinguishable from
# a guard that no longer matches anything.
NEW_BANNER='grep -qE "$G.*;[[:space:]]*(echo|printf)[[:space:]]+.?==="'
OLD_BANNER='grep -qE "$G" && echo "$cmd" | grep -qE '"'"'(^|[;&])[[:space:]]*(echo|printf)[[:space:]]+.?==='"'"''
DEG_BAN=${GATE_CMD/"$NEW_BANNER"/$OLD_BANNER}
if [ "$DEG_BAN" = "$GATE_CMD" ]; then bad "the banner-leg degradation changed nothing -- the control is vacuous"; else
  ok "banner-leg degradation applied"
  check "the pre-change predicate DID refuse a banner before a single gate" \
    "$(gate_verdict 'echo "=== tests ==="; bash scripts/test-x.sh' "$DEG_BAN")" "BLOCK"
  check "and it still refuses the shape that really masks" \
    "$(gate_verdict 'bash scripts/test-x.sh; echo "=== done ==="' "$DEG_BAN")" "BLOCK"
fi


# ---------------------------------------------------------------------------
# branch-protection, by what the push TARGETS (PreToolUse|Bash index 0).
#
# The trigger table above fires this hook with a `git commit` on the default
# branch, which proves the commit half and says nothing about the push half.
# The hook refused EVERY push issued from the default branch, branch deletions
# included, although a deletion sends nothing there -- observed refusing a real
# one. Ground truth per row below is whether the command would update the
# default branch, decided from what git does, not from what the hook does.
# ---------------------------------------------------------------------------
printf '\n== branch-protection, by deletion target ==\n'

BP_CMD=$(cmd_of PreToolUse Bash 0)
[ -n "$BP_CMD" ] && ok "the branch-protection command extracted" \
                 || bad "could not extract branch-protection at PreToolUse|Bash index 0"

# Earlier sections leave the fixture on a feature branch; every row here is
# about standing on the DEFAULT branch, so assert that rather than assume it.
git -C "$PROJ" checkout -q main
check "the fixture stands on the default branch" "$(git -C "$PROJ" branch --show-current)" "main"

bp_verdict(){ # <command-string> <hook-command> -> BLOCK | pass
  jq -nc --arg c "$1" '{tool_input:{command:$c}}' > "${WORK}/bp.json"
  ( cd "$PROJ" && CLAUDE_PLUGIN_ROOT="$ROOT" bash -c "$2" ) \
    < "${WORK}/bp.json" > "${WORK}/bp.out" 2> "${WORK}/bp.err"
  if [ "$?" -eq 0 ]; then printf 'pass'; else printf 'BLOCK'; fi
}
bp_case(){ # <want> <label> <command>
  check "$2" "$(bp_verdict "$3" "$BP_CMD")" "$1"
}

# --- what the hook exists for ---------------------------------------------
bp_case BLOCK "a bare push is refused"                       'git push'
bp_case BLOCK "a push naming the default branch is refused"  'git push origin main'
bp_case BLOCK "the commit half is untouched"                 'git commit -m x'

# --- a deletion of some other branch pushes nothing here ------------------
bp_case pass  "--delete of another branch is permitted"      'git push origin --delete feature-x'
bp_case pass  "-d of another branch is permitted"            'git push origin -d feature-x'
bp_case pass  "the colon refspec form is permitted"          'git push origin :feature-x'
bp_case pass  "the flag may precede the remote"              'git push --delete origin feature-x'
bp_case pass  "a name merely CONTAINING the base is permitted" 'git push origin --delete old-main-backup'

# --- the fix must not open a bigger hole ----------------------------------
bp_case BLOCK "deleting the DEFAULT branch stays refused"    'git push origin --delete main'
bp_case BLOCK "and so does its colon form"                   'git push origin :main'
# --- a deletion token belonging to a DIFFERENT sub-command exempts nothing -
# Each row carries a REAL push to the default branch alongside a deletion token.
# The first version of this leg exempted every one of them, because the deletion
# test was evaluated over the whole command string while the push test required
# command position — so the token did not have to belong to the push at all.
# The row that used to sit here (`… --delete feature-x; git push origin main`)
# blocked only because of the literal `main`, which made it a duplicate of the
# row above and the reason this hole shipped: it never tested compoundness.
bp_case BLOCK "a local branch delete beside a bare push"     'git branch -d feature-x && git push'
bp_case BLOCK "a deletion followed by a real push"           'git push origin --delete feature-x; git push origin HEAD'
bp_case BLOCK "a commit beside a deletion"                   'git commit -m x && git push origin --delete feature-x'
bp_case BLOCK "a -d test operator beside a push"             '[ -d ai-docs ] && git push origin HEAD'
bp_case BLOCK "a colon token in an unrelated echo"           'git push origin HEAD && echo " :x"'
bp_case BLOCK "a tag delete beside a push"                   'git tag -d v1 && git push origin HEAD'
bp_case BLOCK "another program's -d flag beside a push"      'curl -d @body https://x && git push'
# A target that cannot be read off the string could BE the default branch, so
# the exemption must not apply to it.
bp_case BLOCK "a substituted deletion target"                'git push origin --delete "$(git branch --show-current)"'
bp_case BLOCK "a variable deletion target"                   'git push origin --delete "$BRANCH"'

# --- the two deletion spellings are NOT symmetric --------------------------
# `--delete` applies to every refspec, so such a push cannot also deliver a
# commit (`… --delete feature-x HEAD` fails rc=1, remote unmoved). A COLON
# refspec applies only to itself, so one rides beside a plain one: measured
# against a real bare remote, `git push origin HEAD :feature-x` printed
# `- [deleted] feature-x` AND `6c27cec..11d6751  HEAD -> main`. The colon leg
# is therefore anchored to the whole command, and these rows are what holds it
# there.
bp_case BLOCK "a colon deletion beside a plain refspec"      'git push origin HEAD :feature-x'
bp_case BLOCK "the same, in the other order"                 'git push origin :feature-x HEAD'
bp_case BLOCK "a colon deletion beside an explicit refspec"  'git push origin HEAD:refs/heads/trunk :feature-x'

# --- and the anchoring must not cost the real colon deletions -------------
bp_case pass  "a full refs/heads colon deletion"             'git push origin :refs/heads/feature-x'
bp_case pass  "a short flag before the remote"               'git push -q origin :feature-x'
bp_case pass  "a long flag before the remote"                'git push --porcelain origin :feature-x'
bp_case pass  "a colon deletion with no remote named"        'git push :feature-x'

# --- a trailing separator is not a compound ------------------------------
bp_case pass  "a trailing semicolon keeps the exemption"     'git push origin --delete feature-x;'
bp_case pass  "and so does a spaced one"                     'git push origin --delete feature-x ;'

# --- EVERY refspec a deletion: flags and extra deletions are free ----------
# These are the rows the previous version of this leg was missing, and their
# absence is why an anchored pattern that refused all of them shipped and
# passed 196 assertions. The multi-branch form is the shape #105 was FILED
# over, so a guard refusing it would have blocked its own originating command.
bp_case pass  "two deletions in one push"                    'git push origin :feature-a :feature-b'
bp_case pass  "three deletions in one push"                  'git push origin :a :b :c'
bp_case pass  "a flag before the remote, two deletions"      'git push --atomic origin :a :b'
bp_case pass  "a long flag AFTER the refspec"                'git push origin :feature-x --porcelain'
bp_case pass  "a short flag AFTER the refspec"               'git push origin :feature-x -q'
bp_case pass  "a branch deletion beside a tag deletion"      'git push origin :feature-x :refs/tags/v1'
bp_case pass  "a URL remote with a deletion"                 'git push git@github.com:u/r.git :feature-x'

# --- one non-deletion refspec anywhere disqualifies the whole command ------
bp_case BLOCK "a plain refspec alone"                        'git push origin feature-x'
bp_case BLOCK "a deletion beside a plain refspec, no remote" 'git push :a feature-x'
bp_case BLOCK "a bare push to a named remote"                'git push origin'

# --- options that move refs without being a refspec deletion --------------
# `--mirror` is the one to read twice: it deletes remote refs AND delivers
# commits in one call, so "a deletion is harmless" is most tempting and most
# wrong here. None of these is matched by either deletion leg.
bp_case BLOCK "--all"                                        'git push --all'
bp_case BLOCK "--mirror, which deletes AND pushes"           'git push --mirror'
bp_case BLOCK "--tags"                                       'git push --tags'
bp_case BLOCK "--follow-tags"                                'git push --follow-tags'
bp_case BLOCK "--force-with-lease"                           'git push --force-with-lease'
bp_case BLOCK "-u origin HEAD"                               'git push -u origin HEAD'

# --- a KNOWN LIMITATION, asserted so its absence cannot read as coverage ---
# The outer matcher wants `git` at command position and a quote is not one of
# its separators, so a push behind an inner quote is invisible to this hook.
# That is the documented indirection class — a guard matching the command
# string cannot see it — and this row exists to keep it from being mistaken
# for something the hook covers.
bp_case pass  "KNOWN LIMITATION: a push behind an inner quote is not seen" \
  'bash -c "git push origin main"'

printf '\n== degradation control: without the target test, a deletion is refused again ==\n'
# Removing the conjunct is the minimal degradation that restores the old
# behaviour, so the control measures the narrowing itself rather than the
# surrounding plumbing.
BP_PAT='[ "$del" = 0 ] && '
DEG_BP=${BP_CMD/"$BP_PAT"/}
if [ "$DEG_BP" = "$BP_CMD" ]; then bad "the branch-protection degradation changed nothing -- the control is vacuous"; else
  ok "target-test degradation applied"
  check "without it a deletion of another branch is refused again" \
    "$(bp_verdict 'git push origin --delete feature-x' "$DEG_BP")" "BLOCK"
  check "and the commit half behaves identically either way" \
    "$(bp_verdict 'git commit -m x' "$DEG_BP")" "BLOCK"
fi


printf '\n== the base name is interpolated into an ERE, so a metacharacter must not fail open ==\n'
# $base goes into a NEGATED conjunct, so a pattern that mis-parses exempts the
# deletion it exists to refuse. These three are branch names git accepts and
# ERE metacharacters at once.
meta_verdict(){ # <fixture dir> <command>
  jq -nc --arg c "$2" '{tool_input:{command:$c}}' > "${WORK}/bpm.json"
  ( cd "$1" && CLAUDE_PLUGIN_ROOT="$ROOT" bash -c "$BP_CMD" ) \
    < "${WORK}/bpm.json" > "${WORK}/bpm.out" 2> "${WORK}/bpm.err"
  if [ "$?" -eq 0 ]; then printf 'pass'; else printf 'BLOCK'; fi
}
META_DONE=0
for b in 'rel+1' 'a(b)' 'x{1'; do
  MP="${WORK}/meta-$(printf '%s' "$b" | tr -c 'A-Za-z0-9' _)"
  mkdir -p "${MP}/ai-docs"
  git -C "$MP" init -q -b "$b" 2>/dev/null
  if [ "$(git -C "$MP" branch --show-current 2>/dev/null)" != "$b" ]; then
    # NOT a `note` and not a silent `continue`: a loop that skips every fixture
    # would contribute zero assertions while the suite still reported green,
    # which is the "gate that silently narrows its own input set" hazard. The
    # count asserted after the loop is what makes the skip visible.
    bad "git would not create a branch named ${b} here, so its rows measured nothing"
    continue
  fi
  git -C "$MP" -c user.email=t@t -c user.name=t commit -q --allow-empty -m x
  git -C "$MP" update-ref "refs/remotes/origin/${b}" HEAD
  git -C "$MP" symbolic-ref refs/remotes/origin/HEAD "refs/remotes/origin/${b}"
  check "base '${b}': deleting the default branch is refused" \
    "$(meta_verdict "$MP" "git push origin --delete ${b}")" "BLOCK"
  check "base '${b}': a non-default deletion is permitted" \
    "$(meta_verdict "$MP" 'git push origin --delete feature-x')" "pass"
  # The colon leg and the escaped-base check were both edited, so the pairing
  # needs its own rows rather than inheriting the --delete ones.
  check "base '${b}': the colon spelling of a non-default deletion passes" \
    "$(meta_verdict "$MP" 'git push origin :feature-x')" "pass"
  check "base '${b}': two colon deletions pass" \
    "$(meta_verdict "$MP" 'git push origin :feature-x :other')" "pass"
  META_DONE=$((META_DONE+1))
done
check "all three metacharacter bases were actually exercised" "$META_DONE" "3"

# One control per leg, never one for the group: the metacharacter conjunct has
# its own below, and this is the escaping's. Without it the six rows above
# could pass for a reason other than the escaping.
ESC_FIX="$MP"
DEG_ESC=${BP_CMD/'${esc}'/'${base}'}
if [ "$DEG_ESC" = "$BP_CMD" ]; then bad "the escaping degradation changed nothing -- the control is vacuous"; else
  ok "escaping degradation applied"
  esc_verdict(){ # <command>
    jq -nc --arg c "$1" '{tool_input:{command:$c}}' > "${WORK}/bpe.json"
    ( cd "$ESC_FIX" && CLAUDE_PLUGIN_ROOT="$ROOT" bash -c "$DEG_ESC" ) \
      < "${WORK}/bpe.json" > "${WORK}/bpe.out" 2> "${WORK}/bpe.err"
    if [ "$?" -eq 0 ]; then printf 'pass'; else printf 'BLOCK'; fi
  }
  check "unescaped, the self-delete under a metacharacter base is exempted again" \
    "$(esc_verdict "git push origin --delete $(basename "$ESC_FIX" | sed 's/^meta-//')")" "pass"
fi

printf '\n== degradation control: without the metacharacter test, the unanchored hole returns ==\n'
# Built with printf so the single quotes inside the pattern need no escaping
# dance, and so the pattern is the one the manifest actually carries.
MC_PAT=$(printf ' && ! echo "$cmd" | grep -qE %s[;&|`$]%s' "'" "'")
DEG_MC=${BP_CMD/"$MC_PAT"/}
if [ "$DEG_MC" = "$BP_CMD" ]; then bad "the metacharacter degradation changed nothing -- the control is vacuous"; else
  ok "metacharacter-test degradation applied"
  check "without it a local delete beside a bare push is exempted again" \
    "$(bp_verdict 'git branch -d feature-x && git push' "$DEG_MC")" "pass"
  check "and a lone deletion is still permitted either way" \
    "$(bp_verdict 'git push origin --delete feature-x' "$DEG_MC")" "pass"
fi


printf '\n== degradation control: relax the colon leg and the mixed-refspec hole returns ==\n'
# The fourth leg, and the last one without a control. Positive and negative rows
# pin what the anchored alternative does TODAY; this pins that the anchoring is
# what does it, so relaxing it back to the loose form cannot pass quietly.
COLON_ANCHORED='^[[:space:]]*git[[:space:]]+push([[:space:]]+-{1,2}[A-Za-z][^[:space:]]*)*([[:space:]]+[^-:[:space:]][^[:space:]]*)?([[:space:]]+(:[^[:space:]]+|-{1,2}[A-Za-z][^[:space:]]*))*[[:space:]]+:[^[:space:]]+([[:space:]]+(:[^[:space:]]+|-{1,2}[A-Za-z][^[:space:]]*))*[[:space:]]*$'
DEG_COLON=${BP_CMD/"$COLON_ANCHORED"/'[[:space:]]:[^[:space:]]+'}
if [ "$DEG_COLON" = "$BP_CMD" ]; then bad "the colon-leg degradation changed nothing -- the control is vacuous, so the anchored literal no longer matches the manifest"; else
  ok "colon-leg degradation applied"
  check "relaxed, a colon deletion beside a plain refspec is exempted again" \
    "$(bp_verdict 'git push origin HEAD :feature-x' "$DEG_COLON")" "pass"
  check "and a lone colon deletion still passes either way" \
    "$(bp_verdict 'git push origin :feature-x' "$DEG_COLON")" "pass"
fi

printf '\n== the deployed-config search guard: the class is the project profile, not the guard ==\n'
# The trigger row above proves the guard fires on the class the fixture
# declares. These legs pin the three properties that row cannot see: the
# recorded FALSE POSITIVE it was rewritten to kill, the sanctioned way past it,
# and what an undeclared project gets. Without the silent legs the guard could
# satisfy the trigger row by refusing every search.
# THE INDEX IS THE SELECTOR. Every row of the trigger table, and every deep leg
# in this file, reaches its hook by ordinal within the matcher group -- so a
# hook removed or reordered in the Bash matcher re-points each row after it at
# the wrong command while the suite stays green. These five pin the Bash entries
# this file selects by ordinal to a token only that entry carries.
check "Bash entry 0 is still the branch guard the BP_CMD legs degrade" \
  "$(cmd_of PreToolUse Bash 0 | grep -c 'BLOCKED: git commit/push on')" "1"
check "Bash entry 4 is still the diff-range guard the trigger table's three-dot row runs" \
  "$(cmd_of PreToolUse Bash 4 | grep -c 'BLOCKED: `git diff <base>...HEAD`')" "1"
check "Bash entry 5 is still the deployed-config search guard" \
  "$(cmd_of PreToolUse Bash 5 | grep -c 'deployed-config-guard\.sh')" "1"
check "Bash entry 6 is still the result-masking guard the GATE_CMD legs degrade" \
  "$(cmd_of PreToolUse Bash 6 | grep -c 'BLOCKED: a gate')" "1"
check "Bash entry 7 is still the plan-invariants guard" \
  "$(cmd_of PreToolUse Bash 7 | grep -c 'plan-invariants-guard\.sh')" "1"

DC_IDX=5
dc_run(){ # <project-dir> <command>
  RUN_ENV="CLAUDE_PLUGIN_ROOT=\"$ROOT\" CLAUDE_PROJECT_DIR=\"$1\""
  RUN_CWD="$1"
  run_hook PreToolUse Bash "$DC_IDX" "$(jq -nc --arg c "$2" '{tool_input:{command:$c}}')"
  RUN_CWD=""
}
dc_fires(){ # <label> <project-dir> <command>
  dc_run "$2" "$3"
  if grep -qF 'BLOCKED: this content search can surface deployed-config files' "$ERR"
    then ok "$1"
    else bad "$1 -- the guard stayed silent"
  fi
}
dc_silent(){ # <label> <project-dir> <command>
  dc_run "$2" "$3"
  if [ -s "$ERR" ]
    then bad "$1 -- the guard fired: $(first_line "$ERR")"
    else ok "$1"
  fi
}

# The measured defect: the OLD spelling matched the gated filename anywhere in
# the command string, so a search whose PATTERN quoted the name was refused as
# if it were a read. No file filter here and no operand of the class.
dc_silent "a declared-class name inside the search PATTERN is not a read" \
  "$PROJ" "grep -rn 'deployed.conf is gated' docs"
dc_fires  "the same class as a file FILTER is a read" \
  "$PROJ" "grep -rn token --include=*.deployed.conf ."
dc_silent "an explicit glob exclusion of the class is the way past the gate" \
  "$PROJ" "grep -rn token --exclude=*.deployed.conf ."
dc_silent "and so is ripgrep's negated-glob spelling of the same exclusion" \
  "$PROJ" "rg -n token -g '!*.deployed.conf' ."
dc_silent "a filter naming another extension is silent" \
  "$PROJ" "grep -rn token --include=*.md ."
dc_fires  "an operand naming an EXISTING file of the class is a read" \
  "$PROJ" "grep -n token svc.deployed.conf"
dc_silent "the same operand spelling, no such file, is silent" \
  "$PROJ" "grep -n token absent.deployed.conf"
# The undeclared project gets silence, not an invented class. $MARKERLESS holds
# no ai-docs/ at all, which is also the state of a project that never scaffolded
# one.
dc_silent "a project that declares no class gets no gate rather than a guessed one" \
  "$MARKERLESS" "grep -rn token --include=*.deployed.conf ."
# A freshly scaffolded project carries the template's placeholder on that row.
# Read as a glob it would be a class matching nothing while the guard reported
# having one, so it has to read as "not yet declared" instead.
mkdir -p "${MARKERLESS}/ai-docs"
printf '**Deployed-config globs:** `%%DEPLOYED_CONFIG_GLOBS%%`\n' > "${MARKERLESS}/ai-docs/context.md"
dc_silent "an unfilled template placeholder is not a declaration" \
  "$MARKERLESS" "grep -rn token --include=*.deployed.conf ."
dc_silent "a command that is not a content search is silent whatever it names" \
  "$PROJ" "cat svc.deployed.conf"

printf '\n== the Learning Log is switched off: an added entry is named on both surfaces, anything else is silent ==\n'
off_ctx(){ # <path under the project> <old_string> <new_string>
  RUN_ENV="CLAUDE_PLUGIN_ROOT=\"$ROOT\" CLAUDE_PROJECT_DIR=\"$PROJ\""
  run_hook PreToolUse 'Edit|Write' 1 "$(jq -nc --arg p "$PROJ/$1" --arg o "$2" --arg n "$3" \
    '{tool_input:{file_path:$p, old_string:$o, new_string:$n}}')"
  ctx_of_out
}
for f in ai-docs/learnings.md ai-docs/learnings/someone-branch.md; do
  got=$(off_ctx "$f" 'tail' 'tail
### 2026-01-01 — process — x')
  case "$got" in
    '[archive-protection-reminder]'*'switched off'*'docs/agents-method.md'*) ok "an entry added to $f is told the log is switched off" ;;
    *) bad "an entry added to $f is told the log is switched off (got [$got])" ;;
  esac
  case "$got" in
    *'belong in'*) bad "and is not pointed at a place to write it" ;;
    *) ok "and is not pointed at a place to write it" ;;
  esac
  check "an edit to $f that adds no entry is silent" "$(off_ctx "$f" '**Escalated?** no' '**Escalated?** hook')" ""
done
check "a heading added to a page outside the log is silent" "$(off_ctx docs/other.md 'a' '### a')" ""
check "a heading added to the directory's contract page is silent" "$(off_ctx ai-docs/learnings/README.md 'a' '### a')" ""

says_off(){ # <name> <text>
  case "$2" in *'switched off'*) ok "$1" ;; *) bad "$1 (got [$2])" ;; esac
}
RUN_ENV="CLAUDE_PLUGIN_ROOT=\"$ROOT\" CLAUDE_PROJECT_DIR=\"$PROJ\""
run_hook PreToolUse 'Edit|Write' 1 "$(jq -nc --arg p "$PROJ/ai-docs/learnings/new-branch.md" \
  '{tool_input:{file_path:$p, content:"### 2026-01-01 — process — x\n"}}')"
says_off "a write creating a branch's entry file is told the log is switched off" "$(ctx_of_out)"
MID="$PROJ/ai-docs/learnings/mid-file.md"
printf '### one\nbody\n\n### two\nbody\n' > "$MID"
git -C "$PROJ" add ai-docs/learnings/mid-file.md
git -C "$PROJ" -c user.email=t@t -c user.name=t commit -q -m seed-mid
printf '### one\nbody\n\n### inserted\nbody\n\n### two\nbody\n' > "$MID"
run_hook PostToolUse 'Write|Edit' 0 "$(jq -nc --arg p "$MID" '{tool_input:{file_path:$p}}')"
got=$(ctx_of_out)
case "$got" in
  *[Aa]nchor*) bad "an entry added mid-file is told the log is switched off, not how to place it (got [$got])" ;;
  '[learnings-append-check]'*'switched off'*) ok "an entry added mid-file is told the log is switched off, not how to place it" ;;
  *) bad "an entry added mid-file is told the log is switched off, not how to place it (got [$got])" ;;
esac
run_hook PreToolUse Bash 1 "$(payload_for commit_dirty_learnings)"
says_off "a commit with a change under the log is told it is switched off" "$(ctx_of_out)"
if git -C "$PROJ" diff --quiet -- ai-docs/learnings.md; then
  bad "and the change is left unstaged, so no entry rides into the commit"
else
  ok "and the change is left unstaged, so no entry rides into the commit"
fi

printf '\n%s passed, %s failed, %s could not run\n' "$PASS" "$FAIL" "$CANNOT"
[ "$FAIL" -eq 0 ] || exit 1
[ "$CANNOT" -eq 0 ] || exit 2
