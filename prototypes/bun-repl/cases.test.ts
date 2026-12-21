// One set of cases for both prototypes, run over MCP the way Claude Code runs
// them. REPL_SERVER=bun (default) or REPL_SERVER=rust picks the server. Where
// the two are meant to differ, a case states both expectations.
//
//   ./node_modules/.bin/bun test cases.test.ts
//   REPL_SERVER=rust ./node_modules/.bin/bun test cases.test.ts

import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { existsSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";

type Host = "bun" | "rust";
const host: Host = process.env.REPL_SERVER === "rust" ? "rust" : "bun";
const here = import.meta.dir;
const rustBin = join(here, "../rust-repl/target/release/harness-repl");
const tsc = join(here, "node_modules/@typescript/typescript-darwin-arm64/lib/tsc");

let root: string;
let work: string;
let client: Client;
const timings: { name: string; clientMs: number; serverMs: number }[] = [];
let startMs = 0;

interface Out {
  isError: boolean;
  text: string;
  value?: string;
  error?: string;
}

function sections(text: string): Record<string, string> {
  const out: Record<string, string> = {};
  const re = /(?:^|\n\n)(error|value|commands|logs):\n([\s\S]*?)(?=\n\n(?:error|value|commands|logs):\n|$)/g;
  for (const m of text.matchAll(re)) out[m[1]!] = m[2]!;
  return out;
}

let current = "";
async function call(code: string, timeout_ms?: number): Promise<Out> {
  const t0 = performance.now();
  const r = await client.callTool({ name: "run", arguments: timeout_ms ? { code, timeout_ms } : { code } });
  const clientMs = performance.now() - t0;
  const text = (r.content as { text: string }[])[0]!.text;
  timings.push({ name: current, clientMs, serverMs: Number(/^\w+ \((\d+) ms\)/.exec(text)?.[1] ?? NaN) });
  const s = sections(text);
  return { isError: Boolean(r.isError), text, value: s.value, error: s.error };
}
const ok = async (code: string) => {
  const r = await call(code);
  if (r.isError) throw new Error(`expected ok, got:\n${r.text}`);
  return r;
};
const bad = async (code: string, timeout?: number) => {
  const r = await call(code, timeout);
  if (!r.isError) throw new Error(`expected a failure, got:\n${r.text}`);
  return r;
};
const named = (name: string, fn: () => Promise<void>, ms = 20_000) =>
  test(name, async () => {
    current = name;
    await fn();
  }, ms);

beforeAll(async () => {
  root = realpathSync(mkdtempSync(join(tmpdir(), `repl-cases-${host}-`)));
  work = realpathSync(mkdtempSync(join(tmpdir(), `repl-work-${host}-`)));
  const git = (...a: string[]) => Bun.spawnSync(["git", ...a], { cwd: root });
  git("init", "-q", "-b", "main");
  git("config", "user.email", "test@example.invalid");
  git("config", "user.name", "test");
  writeFileSync(join(root, "a.txt"), "alpha\nbeta\nalpha beta\n");
  writeFileSync(join(root, ".env"), "TOKEN=x\n");
  writeFileSync(join(root, ".gitignore"), ".env\n");
  git("add", "a.txt", ".gitignore");
  git("commit", "-q", "-m", "init");

  const env = { ...process.env, BUN_REPL_ROOT: root, REPL_ROOT: root, REPL_TSC: tsc, REPL_WORK_DIR: work } as Record<string, string>;
  const transport =
    host === "rust"
      ? new StdioClientTransport({ command: rustBin, args: [], env, stderr: "pipe" })
      : new StdioClientTransport({ command: process.execPath, args: ["run", join(here, "server.ts")], env, stderr: "pipe" });
  client = new Client({ name: "cases", version: "0" });
  const t0 = performance.now();
  await client.connect(transport);
  await client.listTools();
  startMs = performance.now() - t0;
}, 30_000);

afterAll(async () => {
  await client?.close();
  rmSync(root, { recursive: true, force: true });
  rmSync(work, { recursive: true, force: true });
  if (process.env.REPL_TIMINGS_OUT) {
    await Bun.write(process.env.REPL_TIMINGS_OUT, JSON.stringify({ host, startMs, timings }, null, 2));
  }
});

describe(`the REPL (${host})`, () => {
  named("the server lists its two tools", async () => {
    expect((await client.listTools()).tools.map((t) => t.name).sort()).toEqual(["reset", "run"]);
  });

  named("declarations persist between calls, types are stripped", async () => {
    await ok("const n: number = 2; function twice(x: number): number { return x * 2 }");
    expect((await ok("twice(n) * 10 + 2")).value).toBe("42");
  });

  named("top-level await", async () => {
    expect((await ok("const v = await Promise.resolve('done'); v")).value).toBe("done");
  });

  named("a thrown error is reported, not lost", async () => {
    expect((await bad("throw new Error('boom')")).error).toContain("boom");
  });

  named("a syntax error is reported as such", async () => {
    expect((await bad("const = ;")).error).toContain("does not parse");
  });

  named("host globals are not in scope", async () => {
    const g = "(globalThis as any)";
    expect((await ok(`[typeof ${g}.fetch, typeof ${g}.Bun, typeof ${g}.process].join(',')`)).value).toBe(
      "undefined,undefined,undefined",
    );
    expect((await bad("require('node:fs')")).error).toMatch(/require/);
    expect((await bad("await import('node:child_process')")).error).toMatch(/dynamic import|child_process/);
  });

  named("a helper's constructor: reaches the host under Bun, finds nothing under QuickJS", async () => {
    const want = { bun: "object", rust: "undefined" }[host];
    expect((await ok("log.constructor('return typeof process')()")).value).toBe(want);
  });

  named("a run past its time limit is stopped", async () => {
    expect((await bad("await sleep(5000)", 200)).error).toContain("timed out");
  });

  named("reset forgets state", async () => {
    await ok("const kept = 1");
    await client.callTool({ name: "reset", arguments: {} });
    expect((await ok("typeof (globalThis as any).kept")).value).toBe("undefined");
  });
});

describe(`$ runs one program, with no shell (${host})`, () => {
  named("stdout comes back as a value", async () => {
    expect((await ok("(await $`git rev-parse --is-inside-work-tree`.text()).trim()")).value).toBe("true");
  });

  named("a non-zero exit throws, and the command is listed with its code", async () => {
    const r = await bad("await $`git rev-parse --verify no-such-ref`");
    expect(r.error).toContain("exited 128");
    expect(r.text).toContain("git rev-parse --verify no-such-ref  [.]  → exit 128");
  });

  named(".nothrow() returns the result instead", async () => {
    expect((await ok("(await $`false`.nothrow()).exitCode")).value).toBe("1");
  });

  named("a failure the script ignores still shows in the result", async () => {
    expect((await ok("await $`false`.nothrow(); 'carried on'")).text).toContain("false  [.]  → exit 1");
  });

  named("a pipe is refused, not passed on", async () => {
    expect((await bad("await $`ls | wc -l`")).error).toContain("not a shell");
  });

  named("$VAR is refused, not passed on literally", async () => {
    expect((await bad("await $`echo $HOME`")).error).toContain("no $VAR");
  });

  named("an interpolated value is one argument, spaces and quotes included", async () => {
    await ok("write(\"it's a file.txt\", 'x')");
    expect((await ok("(await $`ls ${\"it's a file.txt\"}`.text()).trim()")).value).toBe("it's a file.txt");
  });

  named("a banner of = signs is an ordinary argument", async () => {
    expect((await ok("(await $`echo =====`.text()).trim()")).value).toBe("=====");
  });

  named("quotes group, arrays spread", async () => {
    expect((await ok('JSON.stringify((await $`echo --format="%h %s" -n ${3}`).argv)')).value).toBe(
      '["echo","--format=%h %s","-n","3"]',
    );
    expect((await ok('JSON.stringify((await $`echo add ${["a b", "c"]}`).argv)')).value).toBe('["echo","add","a b","c"]');
  });
});

describe(`files (${host})`, () => {
  named("edit replaces exactly one occurrence", async () => {
    await ok("write('e.txt', 'one two one')");
    expect((await bad("edit('e.txt', 'one', '1')")).error).toContain("occurs 2 times");
    await ok("edit('e.txt', 'one two', '1 two')");
    expect((await ok("read('e.txt')")).value).toBe("1 two one");
  });

  named("writing outside the project is refused", async () => {
    expect((await bad("write('/tmp/repl-cases-outside.txt', 'x')")).error).toContain("not allowed");
  });

  named("writing into .git is refused", async () => {
    expect((await bad("write('.git/HEAD', 'x')")).error).toContain(".git");
  });

  named("reading a credentials file is refused", async () => {
    expect((await bad("read('.env')")).error).toContain("credentials");
  });

  named("grep reads what git shows, in TypeScript", async () => {
    expect((await ok("grep(/^alpha/, { glob: '*.txt' }).map(h => `${h.file}:${h.line}`).join(' ')")).value).toBe(
      "a.txt:1 a.txt:3",
    );
  });
});

describe(`policy on programs (${host})`, () => {
  named("a commit on the default branch is refused before it runs", async () => {
    const r = await bad("await $`git commit --allow-empty -m x`");
    expect(r.error).toContain("default branch");
    expect(r.text).toContain("DENIED");
  });

  named("on a task branch the commit runs", async () => {
    await ok("await $`git switch -q -c task`; await $`git commit -q --allow-empty -m x`");
  });

  named("push is refused", async () => {
    expect((await bad("await $`git push origin task`")).error).toContain("Bash tool");
  });

  named("posting to the tracker is refused", async () => {
    expect((await bad("await $`gh issue create --title t --body b`")).error).toContain("tracker");
  });
});

describe(`the type check (${host}): Bun only strips types, the Rust prototype checks them first`, () => {
  named("a type error stops the script before anything runs", async () => {
    const r = await call("write('typed.txt', 'x'); const wrong: number = 'a';");
    if (host === "rust") {
      expect(r.isError).toBe(true);
      expect(r.error).toContain("TS2322");
      expect(existsSync(join(root, "typed.txt"))).toBe(false);
    } else {
      expect(r.isError).toBe(false);
      expect(existsSync(join(root, "typed.txt"))).toBe(true);
    }
  });

  named("a wrong field name on a command result", async () => {
    const r = await call("const res = await $`git status --short`; res.code");
    if (host === "rust") expect(r.error).toContain("Property 'code' does not exist");
    else expect(r.isError).toBe(false); // runs, and quietly yields undefined
  });

  named("types carry across calls", async () => {
    await ok("type Hit = { file: string }; const hits: Hit[] = [];");
    const r = await call("hits.push({ file: 1 }); hits.length");
    if (host === "rust") expect(r.error).toContain("TS2322");
    else expect(r.value).toBe("1");
  });

  named("an element that may be missing must be checked", async () => {
    const r = await call("const first = (await $`git log --format=%s -1`.lines())[0]; first.toUpperCase()");
    if (host === "rust") expect(r.error).toContain("possibly 'undefined'");
    else expect(r.value).toBe("X");
  });
});
