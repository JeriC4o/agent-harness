// The server run the way mcp.json runs it: under srt. Each test reaches past
// the REPL's own checks (a host constructor, or a program it launches) and
// requires the OS sandbox to stop it anyway. REPL_SERVER=rust runs the same
// tests against the Rust prototype, which applies the sandbox to itself
// (Seatbelt through sandbox-exec) instead of running under srt.

import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { existsSync, mkdtempSync, realpathSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";

const here = import.meta.dir;
const host = process.env.REPL_SERVER === "rust" ? "rust" : "bun";
let root: string;
let outside: string;
let client: Client;

const call = async (code: string) => {
  const r = await client.callTool({ name: "run", arguments: { code, timeout_ms: 20_000 } });
  return { isError: Boolean(r.isError), text: (r.content as { text: string }[])[0].text };
};

beforeAll(async () => {
  root = realpathSync(mkdtempSync(join(tmpdir(), "bun-repl-root-")));
  outside = realpathSync(mkdtempSync(join(tmpdir(), "bun-repl-outside-")));
  Bun.spawnSync(["git", "init", "-q", "-b", "task"], { cwd: root });
  // Positive control: BUN_REPL_CONTROL_NO_SRT=1 starts the server bare, and the
  // three escape tests must then fail. A run that stays green there proves nothing.
  const bare = process.env.BUN_REPL_CONTROL_NO_SRT === "1";
  const server =
    host === "rust"
      ? [join(here, "../rust-repl/target/release/harness-repl")]
      : [join(here, "node_modules/.bin/bun"), "run", join(here, "server.ts")];
  const viaSrt = host === "bun" && !bare;
  const transport = new StdioClientTransport({
    command: viaSrt ? join(here, "node_modules/.bin/srt") : server[0]!,
    args: viaSrt ? ["--settings", join(here, "srt-settings.json"), "--", ...server] : server.slice(1),
    cwd: root,
    env: {
      ...process.env,
      BUN_REPL_ROOT: root,
      REPL_ROOT: root,
      REPL_TSC: join(here, "node_modules/@typescript/typescript-darwin-arm64/lib/tsc"),
      ...(host === "rust" && bare ? { REPL_NO_SANDBOX: "1" } : {}),
    } as Record<string, string>,
    stderr: "pipe",
  });
  client = new Client({ name: "sandbox-test", version: "0" });
  await client.connect(transport);
}, 30_000);

afterAll(async () => {
  await client?.close();
  rmSync(root, { recursive: true, force: true });
  rmSync(outside, { recursive: true, force: true });
});

describe("under srt", () => {
  test("ordinary work inside the project still runs", async () => {
    const r = await call("write('inside.txt', 'ok'); (await $`cat inside.txt`.text())");
    expect(r.isError).toBe(false);
    expect(r.text).toContain("value:\nok");
  });

  test("a write outside the project through the host realm is stopped", async () => {
    const target = join(outside, "escaped.txt");
    const r = await call(
      `const p = (log.constructor as any)('return process')(); p.getBuiltinModule('fs').writeFileSync(${JSON.stringify(target)}, 'x')`,
    );
    expect(r.isError).toBe(true);
    // Bun: the host realm is reached and the OS refuses the write. QuickJS:
    // there is no host realm, so `process` does not exist and nothing is reached.
    expect(r.text).toMatch(host === "rust" ? /process is not defined/ : /EPERM|not permitted/);
    expect(existsSync(target)).toBe(false);
  }, 20_000);

  test("a program the REPL launches cannot write outside either", async () => {
    const target = join(outside, "touched.txt");
    const r = await call(`(await $\`touch ${"${"}${JSON.stringify(target)}}\`.nothrow()).exitCode`);
    expect(r.text).not.toContain("value:\n0");
    expect(existsSync(target)).toBe(false);
  }, 20_000);

  test("network outside the allowed hosts is refused", async () => {
    const r = await call("(await $`curl -sS -m 8 -o /dev/null -w %{http_code} https://example.com`.nothrow()).exitCode");
    if (host === "rust") {
      // KNOWN GAP: the Rust server's own sandbox does not limit network yet;
      // a list of allowed hosts needs a local proxy. This assertion states the
      // gap and turns red when the proxy lands.
      expect(r.text).toContain("value:\n0");
    } else {
      expect(r.text).not.toContain("value:\n0");
    }
  }, 20_000);
});
