# The REPL server

The plugin's MCP server `repl`, with two tools: `run`, which runs TypeScript the agent writes, and `reset`,
which forgets every variable and type. The agent writes TypeScript; the server is a native program written
in Rust, so it ships as one build per platform. What a user should know before installing is in
[the plugin's README](../README.md#the-repl).

| Path | What it is |
|---|---|
| [`launch.sh`](launch.sh) | What the plugin starts: the server, and the session-start check |
| [`release.pin`](release.pin) | The build `launch.sh` downloads: version, release address, a SHA-256 per platform, the commit it was built from |
| [`server/`](server/) | What a build is made from: the Rust sources, [`server/package.py`](server/package.py) that packs a build, [`server/tsc.lock.json`](server/tsc.lock.json) |
| [`checks/`](checks/) | The release pipeline's checks of a packed build |
| [`../.github/workflows/repl-release.yml`](../.github/workflows/repl-release.yml) | The release pipeline; GitHub starts one on a pushed tag only from that folder |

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
`env`, `sleep`) have their types in [`server/src/api.d.ts`](server/src/api.d.ts). Every rule — which
programs may start, which paths may be read or written, the time limit — is checked in Rust
([`server/src/natives.rs`](server/src/natives.rs), [`server/src/policy.rs`](server/src/policy.rs) with the
modules under [`server/src/policy/`](server/src/policy/));
[`server/src/prelude.js`](server/src/prelude.js) only parses templates and shapes results, so nothing a
script changes in it can switch a rule off.

There is no operating-system sandbox: QuickJS confines the script, not the programs `$` starts, and those
run as programs started from the shell do. The REPL is not a security boundary; a sandbox over the whole
agent is #234. **Network is not limited** (#229).

## The rules

**Files.** `write` and `edit` refuse a path outside the project or inside its `.git` folder; `read`,
`write` and `edit` refuse, and `grep` skips, a file whose name marks it as holding credentials: `.env`,
`.env.*`, `secrets.json`, `*.keys`, or a path containing `Secrets`. Programs the REPL starts are not held
to these limits.

**Programs.** `$` and `run` start one program with no shell. Five acts are refused with their reason before
any program starts — a commit or a push on the default branch, a push that does not name every branch and
tag it updates, a commit or push that skips the repository's own hooks, a commit message carrying a
`Co-authored-by` trailer, and merging a pull request — and every other push and posting runs. The plugin's
README lists them in full, with the default branch they are judged against and what happens without one:
[§ What it refuses of version control and posting](../README.md#what-it-refuses-of-version-control-and-posting).

**Every word naming git or gh is judged, with no list of launchers.** Each word of the command whose last
path part is `git` or `gh` begins a command the REPL judges — the first word, `/usr/bin/git`, or the git
after `env`, `nice`, `ionice` or any other program that takes a program and its arguments — and the whole
command is refused, starting nothing, when any of them is a refused act. env's options and the
`NAME=value` words before git change the folder and the environment judged, as they change git's. A command
that only carries such words is judged as well: `echo git push origin main` is refused as that push would
be. A word git or gh takes as the value of one of its own options, as in `git -C vendor/git`, starts none.

**Every spelling git and gh accept.** An option the rules read, git's, gh's or env's, is matched in each
spelling its program accepts: a long option by any unique prefix of its name, against git's own list of a
subcommand's options; short options alone, clustered, or with the value attached. The subcommand is found
after the global options, and a word there the rules do not know is skipped, not taken as the end of the
command. Aliases are expanded as git and gh expand them, and a misspelt subcommand git's autocorrection
would run is refused. Settings, the hooks folder, a commit template and a reused message are read through
git's own lookup, under the command's own options and environment.

**The repository judged** is the one the REPL can know the command changes: the one git finds from the
folder the REPL starts it in, moved by env's or git's `-C`, or the one `--git-dir` or `GIT_DIR` names.
`--work-tree` and `GIT_WORK_TREE` move the work tree and not the repository, so the `Default branch` row is
read both at the top of the work tree git uses and in the checkout holding the repository, and a branch
either row names is protected.

### What the rules do not see

The known limit: the rules read only the command the REPL starts. Not judged:

- what that program goes on to start, by name or by full path — from a shell given a command string, an
  interpreter, a script, a git alias that runs a shell command, or an editor git starts;
- a program that changes the repository or calls GitHub without git or gh;
- the folder a launcher picks for git or gh, such as `find -execdir` or `nsenter --wd`: the command is
  judged in the folder the REPL can know, so a commit it makes in a checkout of the default branch
  elsewhere runs;
- words a launcher adds itself, such as the input `xargs` reads;
- git's low-level commands that write to a remote without its push command, such as `send-pack`; `gh api`,
  which can update a branch, merge branches or commit a file; and `gh repo sync`.

Only a sandbox over the whole agent stops these: #234. For a branch on the hosting service, the service's
own protection of it, where switched on, holds against every route.

## Delivery

- `launch.sh` is what the plugin starts, twice per session: as the server (`mcpServers` in
  [`../.claude-plugin/plugin.json`](../.claude-plugin/plugin.json)), and as `launch.sh --prepare` when a
  session starts, resumes or forks (a session-start entry in [`../hooks/hooks.json`](../hooks/hooks.json)).
  On first use one of the two downloads the build `release.pin` names, refuses it unless its SHA-256 is the
  pinned one, and unpacks it into `${CLAUDE_PLUGIN_DATA}/repl/`, which survives plugin updates. Claude Code
  starts both at the same moment (the server about 0.3 s first, measured), so a lock lets one download
  while the other waits. `REPL_RELEASE_BASE` points it at another folder or address, for a test.
- **The off switch.** With `HARNESS_REPL_OFF=1` in the `env` section of Claude Code's settings, `launch.sh`
  answers with no tools and no text before it looks for a build, and `--prepare` prints nothing, so neither
  downloads anything. Every message saying the REPL is unavailable names the switch.
- The server never fails to start. Claude Code does not start a plugin's server again for 15 minutes
  after it failed, so a failure would keep the REPL away even after its cause is fixed. When the build
  cannot be had, `launch.sh` answers MCP itself with no tools and the reason; when the build is here but
  incomplete, the server does the same. The next session tries again. The server waits 20 s at most for a
  download (`REPL_SERVE_DOWNLOAD_LIMIT`), inside Claude Code's 30 s start limit.
- `launch.sh --prepare` prints nothing when all is in place (13 ms median on macOS arm64, measured by
  `checks/prepare_test.py`). Otherwise it shows the person what is missing and the cure, and tells the
  model, so the model says so instead of quietly using the shell: a download that failed, with the address
  and the reason; a wrong SHA-256; a pin with no SHA-256 for the platform; no build for the platform; an
  incomplete build, which it learns by asking the server binary, `harness-repl --check`. When the server
  gave up waiting for a slow download and `--prepare` then finished it, the message says to reconnect the
  server from `/mcp`.

## Checks

Both run against a packed build, on its own platform, as the release pipeline runs them; `--arch x86_64`
runs them under Rosetta on an Apple silicon Mac.

- [`checks/smoke.py`](checks/smoke.py) starts the packed server and talks to it over MCP, against
  throwaway repositories with a local bare remote and a stand-in `gh` that records what it is asked to
  post: each refused act is shown refused with its reason, with nothing committed, pushed, written or
  posted, in every form of naming its program the rules cover; each push and posting let through is shown
  running and recorded by the remote or the stand-in; and the REPL keeps declarations with their types,
  forgets them on reset, and runs nothing of a call that does not type-check.
- [`checks/prepare_test.py`](checks/prepare_test.py) runs both starts together, as Claude Code makes them,
  against a local release with planted failures: the off switch with the build missing and present; the
  first session downloading once; a later one making no request and showing nothing; a failed download, a
  wrong SHA-256, a pin with no SHA-256, an archive that does not unpack, an incomplete build, no build for
  the platform and a download slower than the server may wait, each with its message; and the next session
  getting the REPL.

## Releasing and pinning a build

The plugin ships `launch.sh` and `release.pin`; the build itself is a GitHub release. A build is published only
from a pushed tag, and only once every archive has passed both checks on its own platform.

1. Raise `version` in [`server/Cargo.toml`](server/Cargo.toml), and commit it with the change.
2. Push the tag `repl-v<version>` on that commit, the tag alone and named: `git push origin
   repl-v<version>`.
3. The pipeline packs macOS arm64 and x64 and Linux x64 and arm64, checks each archive on its platform —
   macOS x64 under Rosetta, Linux on the runner and in an Alpine container — and publishes the four
   archives with their `.sha256` files as a release not marked latest.
4. Write `release.pin`: `REPL_VERSION`, `REPL_RELEASE_URL` (the release's download address, ending in
   `repl-v<version>`), `REPL_SHA256_DARWIN_ARM64`, `REPL_SHA256_DARWIN_X64`, `REPL_SHA256_LINUX_X64` and
   `REPL_SHA256_LINUX_ARM64` from the published `.sha256` files, and `REPL_COMMIT`, the full id of the
   tagged commit.
5. `bash scripts/check-repl-pin.sh` must be clean. It reads `release.pin` as text, compares its version with
   `server/Cargo.toml`'s, and compares every file under `server/` and `launch.sh` with the pinned commit, so
   a change to either after the tag means another build, tag and pin. A change under `checks/` needs none.
6. Raise the plugin's patch version in `.claude-plugin/plugin.json`, as for any shipped change.

## Building and trying it locally

```sh
cd repl/server && cargo build --release --locked && cd ../..
python3 repl/server/package.py --target aarch64-apple-darwin --platform darwin-arm64 --out dist
python3 repl/checks/smoke.py dist/harness-repl-<version>-darwin-arm64.tar.gz
```

The Cargo build folder is large; with the plugin installed from this working tree, an install copies even
ignored files, so keep it outside the tree with `CARGO_TARGET_DIR`.

The server reads `REPL_ROOT` (default: `CLAUDE_PROJECT_DIR`, which Claude Code gives a plugin's server,
else the current directory), `REPL_TSC` (the `tsc` binary; default: `tsc` beside the server) and
`REPL_WORK_DIR` (where the type check keeps its files; default: a folder in the temp directory, removed on
exit).

`server/package.py` builds the server for one platform and packs it with TypeScript 7's `tsc` and its
`lib.*.d.ts` files, whose tarball it checks against the npm registry's sha512 pinned in
`server/tsc.lock.json`. Out comes `harness-repl-<version>-<platform>.tar.gz` (about 13 MB, 34 MB unpacked)
and a `.sha256` file. TypeScript's `LICENSE` and `NOTICE.txt` go inside unchanged, as the
`@typescript/typescript-<os>-<arch>` package's Apache-2.0 licence requires. Linux builds are static
(musl), as Linux `tsc` is, so one archive runs on glibc and musl systems alike.

## Known limits

- The type check costs about 19 ms per call on macOS (Apple silicon): `tsc` starts fresh each time.
  TypeScript 7.1's programmatic API could keep it warm; not tried.
- `sleep` blocks the engine; there are no timers and no concurrent promises across programs.
- Linux and Alpine are built and checked in the pipeline only.
- The session-start check runs when a session starts, resumes or forks, not after `/clear`: the server
  keeps running across that.
