# Rust REPL prototype (GH-164)

The same tool as [`../bun-repl`](../bun-repl/README.md), written in Rust so it can ship as one binary per
platform: the agent writes TypeScript, the server is a native program. A prototype on a branch: it is not
part of the plugin and is not shipped.

## How a call runs

1. **Parse** with oxc. A syntax error is reported as such and nothing runs.
2. **Type check** with TypeScript 7 (`tsc`, the native compiler), strict, with `noUncheckedIndexedAccess`.
   A type error is reported with its line and code, and **nothing in the call runs** — a `write` before
   the error does not happen. Each accepted call is kept as a module that exports its top-level names; the
   next call imports them, so a variable or type declared earlier is checked with its type later.
3. **Strip types** with oxc; top-level `const` and `let` become `var`, so they stay on the global object
   for the next call.
4. **Run** in QuickJS (rquickjs). The context holds only the helpers: no `process`, no `fetch`, no
   `require`, no module loader. A helper's constructor reaches nothing, because there is no host realm.

The helpers (`$`, `run`, `read`, `write`, `edit`, `exists`, `glob`, `files`, `grep`, `log`, `cd`, `pwd`,
`env`, `sleep`) are the Bun prototype's, with the same output format. Their types are
[`src/api.d.ts`](src/api.d.ts). Every rule — which programs may start, which paths may be read or written,
the time limit — is checked in Rust ([`src/natives.rs`](src/natives.rs), [`src/policy.rs`](src/policy.rs));
[`src/prelude.js`](src/prelude.js) only parses templates and shapes results, so nothing a script changes
in it can switch a rule off.

The OS sandbox is still needed: QuickJS confines the script, not the programs `$` starts. `mcp.json` runs
the server under `srt` with the Bun prototype's settings.

## Build and try

```sh
cd prototypes/rust-repl && cargo build --release && cd ../..
cd prototypes/bun-repl && npm install && cd ../..     # srt, and TypeScript 7's tsc binary
claude --mcp-config prototypes/rust-repl/mcp.json
```

Environment: `REPL_ROOT` (default: the current directory), `REPL_TSC` (the `tsc` binary; default: `tsc`
beside the server), `REPL_WORK_DIR` (where the type check keeps its files; must be writable under the
sandbox, so `mcp.json` puts it in `.git/harness-repl`).

## Tests

The cases live in the Bun prototype's folder and run over MCP against either server:

```sh
cd prototypes/bun-repl
REPL_SERVER=rust ./node_modules/.bin/bun test cases.test.ts
REPL_SERVER=rust ./node_modules/.bin/bun test sandbox.test.ts
REPL_SERVER=rust BUN_REPL_CONTROL_NO_SRT=1 ./node_modules/.bin/bun test sandbox.test.ts  # two tests must FAIL
```

Without `srt`, the write through a host constructor stays stopped (there is no host to reach); the write
by a launched program and the request to a host off the list get through. That is what shows the sandbox
tests measure the sandbox and not the engine.

## Known limits

- The type check costs about 19 ms per call on macOS (Apple silicon): `tsc` starts fresh each time.
  TypeScript 7.1's programmatic API could keep it warm; not tried.
- The type check's folder is not removed when the server exits.
- `sleep` blocks the engine; there are no timers and no concurrent promises across programs.
- Only macOS was measured. The `tsc` binary and its `lib.*.d.ts` files come from the
  `@typescript/typescript-<os>-<arch>` npm package (Apache-2.0); shipping them means carrying its `LICENSE`
  and `NOTICE.txt` unchanged.
