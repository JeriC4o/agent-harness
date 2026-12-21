# Bun REPL prototype (GH-164)

A tool that lets the agent run TypeScript instead of writing shell commands, served to Claude Code over
MCP and run inside Anthropic's sandbox runtime (`srt`). A prototype on a branch: it is not part of the
plugin and is not shipped.

## What it is for

The agent's own scripting in Bash fails in ways that look like success: a pipe hides a check's exit code,
a loop keeps only the last status, quoting breaks on an apostrophe, `zsh` reads `=====` as a path lookup.
The plugin's guards exist to catch those. Here none of them can happen:

- `$` runs **one program with no shell**. An interpolated value is one argument, whatever it holds, so
  nothing needs quoting. Pipes, redirects, `;`, `&` and `$VAR` are refused with a reason, not passed on.
- A non-zero exit **throws** unless the script asks for `.nothrow()`.
- **Every program started is listed in the tool result with its exit code**, whatever the script did with
  it, so a failure cannot be hidden from the reader.
- Text work is done in TypeScript (`grep()`, `files()`, `edit()`), not in `grep`, `sed` or `awk`.

## Two layers of control

1. **Inside the REPL — policy with reasons.** No `git push`, no commit on the default branch, no
   `--no-verify`, no Co-Authored-By trailer, no `gh pr` or `gh issue` posting commands, no writes outside the
   project or into `.git`, no reads of credential files. No `fetch`, no `require`, no `import()`.
   This layer is a convenience, not a boundary: `node:vm` is not a sandbox, and a script can reach the
   host through any helper's constructor. A test asserts that escape, so nobody mistakes it for one.
2. **Around the server — the OS sandbox.** `srt` confines the server and every program it starts:
   writes only inside the project, network only to GitHub, no reads of `~/.ssh`, `~/.aws`, `~/.gnupg`,
   `~/.netrc`. See [`srt-settings.json`](srt-settings.json). This layer holds even after the escape above.

## Try it

From the repository root:

```sh
cd prototypes/bun-repl && npm install && cd ../..
claude --mcp-config prototypes/bun-repl/mcp.json
```

The tool appears as `mcp__bun-repl__run` (and `mcp__bun-repl__reset`). Ask the agent to use it for its
scripting.

## Tests

```sh
cd prototypes/bun-repl
./node_modules/.bin/bun test                                        # all tests
BUN_REPL_CONTROL_NO_SRT=1 ./node_modules/.bin/bun test sandbox.test.ts  # control: three tests must FAIL
```

`engine.test.ts` covers the REPL, `$`, the files helpers, the policy and the MCP wiring.
`cases.test.ts` runs one set of cases over MCP against this server or, with `REPL_SERVER=rust`, against
[`../rust-repl`](../rust-repl/README.md); where the two are meant to differ (the type check, the host
constructor) a case states both expectations. TypeScript 7 is a dev dependency here for that server's
type check.
`sandbox.test.ts` starts the server the way `mcp.json` does, under `srt`, and checks that a write through
the host realm, a write by a launched program and a request to a host off the list are all stopped. The
control run starts the server without `srt`; those three tests failing there is what shows they measure
the sandbox.

## Known limits

- The plugin's hooks see the `run` call, not the programs inside it. The REPL's own policy covers the
  hooks that guard git and posting; the rest of what the hooks do is not reproduced.
- A synchronous endless loop is stopped by the vm timeout; a script stuck in a program is stopped by
  killing the program at the time limit.
- Bun and `srt` are installed into this folder by `npm install`; nothing is installed globally.
- While `node_modules/` exists here, `scripts/check-references.sh` reports every Markdown file inside it:
  it lists files with `find` and does not skip what git ignores (#47). Delete the folder before running
  the repository's checks.
- macOS was measured. Linux uses bubblewrap under `srt` and has not been run.
