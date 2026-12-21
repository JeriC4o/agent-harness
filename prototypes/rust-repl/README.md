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

The OS sandbox is still needed: QuickJS confines the script, not the programs `$` starts. The server applies
it to itself ([`src/sandbox.rs`](src/sandbox.rs)): it re-runs itself inside the sandbox, and every program it
starts inherits it. On macOS that is `sandbox-exec` with a Seatbelt profile, which every Mac has. On Linux it
is bubblewrap (`bwrap`), which must be installed; without it the server starts with no tools and says why. The
whole filesystem is read-only there, `/tmp` is private, and the server's and `tsc`'s folders stay visible.
Writes go only into the project and the server's own work folder; `.env`, `.env.*` and `secrets.json` in
the project cannot be written (on Linux, only those present when the server starts); `~/.ssh`, `~/.aws`,
`~/.gnupg` and `~/.netrc` cannot be read. On Linux a program inside cannot create a nested user namespace
(`--disable-userns`, bubblewrap 0.8.0 and later), from which it could lift those read-only mounts; with an
older bubblewrap the session-start check says so and the server runs with that hole.

**Ubuntu 24.04 and later** let only trusted programs build a user namespace with privileges in it, so
bubblewrap fails there out of the box, and the server starts with no tools and says why. The one-time cure,
the same one Claude Code's own sandbox needs on these systems, is an AppArmor profile for bubblewrap alone.
[`apparmor-bwrap.sh`](apparmor-bwrap.sh) writes it to `/etc/apparmor.d/bwrap` and loads it; it ships in
the Linux archives, and the message names its path there:

```sh
sudo sh apparmor-bwrap.sh
```
**Network is not limited yet**: a list of allowed hosts needs a local proxy, which is a later step, and a
sandbox test states the gap so it turns red when the proxy lands. `REPL_NO_SANDBOX=1` starts the server
without the sandbox, for the control run only.

## Delivery

- [`package.py`](package.py) builds the server for one platform and packs it with TypeScript 7's `tsc` and
  its `lib.*.d.ts` files, whose tarball it checks against the npm registry's sha512 pinned in
  [`tsc.lock.json`](tsc.lock.json). Out comes `harness-repl-<version>-<platform>.tar.gz` (about 13 MB,
  34 MB unpacked) and a `.sha256` file. TypeScript's `LICENSE` and `NOTICE.txt` go inside. Linux builds
  are static (musl), as Linux `tsc` is, so one archive runs on glibc and musl systems alike.
- [`smoke.py`](smoke.py) starts a packed server and checks it over MCP: it answers, a typed call runs, a
  type error stops a call, a launched program runs; and the sandbox refuses a write outside the project, a
  read of a key in `~/.ssh`, a write to the project's `.env` and, on Linux, a nested user namespace.
  `--control` runs it without the sandbox, where those must fail, so they cannot pass by accident.
- [`launch.sh`](launch.sh) is what the plugin starts, twice per session: as the server
  (`mcpServers` in `.claude-plugin/plugin.json`), and as `launch.sh --prepare` when the session starts
  ([`hooks.json`](hooks.json), which the manifest's `hooks` names). On first use one of the two downloads
  the build [`release.pin`](release.pin) names, refuses it unless its SHA-256 is the pinned one, and
  unpacks it into `${CLAUDE_PLUGIN_DATA}/repl/`, which survives plugin updates. Claude Code starts both at
  the same moment (the server about 0.3 s first, measured), so a lock lets one download while the other
  waits. `REPL_RELEASE_BASE` points it at another folder or URL, for a test.
- The server never fails to start. Claude Code does not start a plugin's server again for 15 minutes
  after it failed, so a failure would keep the REPL away even after its cause is fixed. When the build
  cannot be had, `launch.sh` answers MCP itself with no tools and the reason; when the build is here but
  the sandbox cannot run, the server does the same. The next session tries again.
- `launch.sh --prepare` prints nothing when all is in place (about 25 ms on macOS, 5 ms on Linux,
  measured). Otherwise it shows the person what is missing and the cure, and tells the model, so the model
  says so instead of quietly using the shell: a download that failed, with the URL and the reason; no
  bubblewrap; AppArmor stopping it; a bubblewrap older than 0.8.0 (a warning: the REPL still runs). It
  asks the server binary for the sandbox's state with `harness-repl --check`, which builds the sandbox
  once around a start that exits at once. When the server gave up waiting for a slow download and the
  session-start script then finished it, the message says to reconnect the server from `/mcp`.
- [`prepare_test.py`](prepare_test.py) checks both starts together, as Claude Code makes them, against a
  local release with planted failures: the first session downloads once; a later one makes no request and
  shows nothing; a failed download, a wrong SHA-256, a download slower than the server may wait and a pin
  with no SHA-256 each give the right message, and the next session gets the REPL. `--sandbox no-bwrap`,
  `apparmor` and `old-bwrap` check the message on a machine where the sandbox cannot run.
- [`../../.github/workflows/repl-release.yml`](../../.github/workflows/repl-release.yml) runs these on a
  tag `repl-v<version>` for macOS arm64 and x64 (x64 checked under Rosetta) and Linux x64 and arm64, then
  publishes the four archives as a prerelease. On the Ubuntu 24.04 runners it first checks the message
  while AppArmor stops bubblewrap, then runs `apparmor-bwrap.sh` and the other checks. It runs them on
  Alpine too (without curl, so the loader uses wget), on Alpine without bubblewrap, and on Ubuntu 22.04,
  whose bubblewrap is 0.6.1.

## Build and try

```sh
cd prototypes/rust-repl && cargo build --release && cd ../..
cd prototypes/bun-repl && npm install && cd ../..     # TypeScript 7's tsc binary, and the tests
claude --mcp-config prototypes/rust-repl/mcp.json
```

Environment: `REPL_ROOT` (default: `CLAUDE_PROJECT_DIR`, which Claude Code gives a plugin's server, else
the current directory), `REPL_TSC` (the `tsc` binary; default: `tsc` beside the server), `REPL_WORK_DIR`
(where the type check keeps its files; default: a folder in the temp directory, removed on exit).

## Tests

The cases live in the Bun prototype's folder and run over MCP against either server:

```sh
cd prototypes/bun-repl
REPL_SERVER=rust ./node_modules/.bin/bun test cases.test.ts
REPL_SERVER=rust ./node_modules/.bin/bun test sandbox.test.ts
REPL_SERVER=rust BUN_REPL_CONTROL_NO_SRT=1 ./node_modules/.bin/bun test sandbox.test.ts  # one test must FAIL
```

Without its sandbox, the write through a host constructor stays stopped (there is no host to reach), and
the write by a launched program gets through. That is what shows the sandbox test measures the sandbox and
not the engine.

## Known limits

- The type check costs about 19 ms per call on macOS (Apple silicon): `tsc` starts fresh each time.
  TypeScript 7.1's programmatic API could keep it warm; not tried.
- `sleep` blocks the engine; there are no timers and no concurrent promises across programs.
- Measured locally on macOS arm64, and in containers on Alpine, Ubuntu 24.04 and Ubuntu 22.04 (arm64);
  the other platforms are built and checked in CI only. Only a real Ubuntu 24.04 shows the AppArmor case,
  so only CI checks it.
- The session-start check runs when a session starts or resumes, not after `/clear`: the server keeps
  running across that.
  The `tsc` binary and its `lib.*.d.ts` files come from the `@typescript/typescript-<os>-<arch>` npm
  package (Apache-2.0); shipping them means carrying its `LICENSE` and `NOTICE.txt` unchanged.
