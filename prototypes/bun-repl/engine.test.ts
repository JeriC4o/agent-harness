import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";
import { Repl, formatResult } from "./engine.ts";
import { toArgv } from "./helpers.ts";

let root: string;
let repl: Repl;

function git(...args: string[]) {
  const r = Bun.spawnSync(["git", ...args], { cwd: root, stdout: "pipe", stderr: "pipe" });
  if (r.exitCode !== 0) throw new Error(`git ${args.join(" ")}: ${r.stderr}`);
}

beforeAll(() => {
  root = realpathSync(mkdtempSync(join(tmpdir(), "bun-repl-")));
  git("init", "-q", "-b", "main");
  git("config", "user.email", "test@example.invalid");
  git("config", "user.name", "test");
  writeFileSync(join(root, "a.txt"), "alpha\nbeta\nalpha beta\n");
  writeFileSync(join(root, ".env"), "TOKEN=x\n");
  writeFileSync(join(root, ".gitignore"), ".env\nignored/\n");
  git("add", "a.txt", ".gitignore");
  git("commit", "-q", "-m", "init");
  repl = new Repl(root);
});

afterAll(() => rmSync(root, { recursive: true, force: true }));

const ok = async (code: string) => {
  const r = await repl.run(code);
  if (!r.ok) throw new Error(`expected ok, got: ${formatResult(r)}`);
  return r;
};
const bad = async (code: string, timeout?: number) => {
  const r = await repl.run(code, timeout);
  if (r.ok) throw new Error(`expected a failure, got: ${formatResult(r)}`);
  return r;
};

describe("the REPL itself", () => {
  test("declarations persist between calls, types are stripped", async () => {
    await ok("const n: number = 2; function twice(x: number): number { return x * 2 }");
    expect((await ok("twice(n) * 10 + 2")).value).toBe("42");
  });

  test("top-level await", async () => {
    expect((await ok("const v = await Promise.resolve('done'); v")).value).toBe("done");
  });

  test("a thrown error is reported, not lost", async () => {
    expect((await bad("throw new Error('boom')")).error).toContain("boom");
  });

  test("a syntax error is reported as such", async () => {
    expect((await bad("const = ;")).error).toContain("does not parse");
  });

  test("host globals are not in scope", async () => {
    // `typeof require` is folded to "function" by the transpiler, so require is tested by calling it.
    expect((await ok("[typeof fetch, typeof Bun, typeof process].join(',')")).value).toBe("undefined,undefined,undefined");
    expect((await bad("require('node:fs')")).error).toContain("require is not defined");
    expect((await bad("await import('node:child_process')")).error).toContain("dynamic import");
  });

  test("KNOWN LIMITATION: a helper's constructor reaches the host, so only an OS sandbox confines the process", async () => {
    // Asserted so that the escape cannot be mistaken for a boundary that holds.
    expect((await ok("log.constructor('return typeof process')()")).value).toBe("object");
  });

  test("reset forgets state", async () => {
    await ok("const kept = 1");
    repl.reset();
    expect((await ok("typeof kept")).value).toBe("undefined");
  });

  test("a run past its time limit is stopped", async () => {
    const r = await bad("await sleep(5000)", 200);
    expect(r.error).toContain("timed out");
  });
});

describe("$ runs one program, with no shell", () => {
  test("stdout comes back as a value", async () => {
    expect((await ok("(await $`git rev-parse --is-inside-work-tree`.text()).trim()")).value).toBe("true");
  });

  test("a non-zero exit throws, and the command is listed with its code", async () => {
    const r = await bad("await $`git rev-parse --verify no-such-ref`");
    expect(r.error).toContain("exited 128");
    expect(r.commands).toEqual([expect.objectContaining({ argv: ["git", "rev-parse", "--verify", "no-such-ref"], exitCode: 128 })]);
  });

  test(".nothrow() returns the result instead", async () => {
    expect((await ok("(await $`false`.nothrow()).exitCode")).value).toBe("1");
  });

  test("a failure the script ignores still shows in the result", async () => {
    const r = await ok("await $`false`.nothrow(); 'carried on'");
    expect(formatResult(r)).toContain("false  [.]  → exit 1");
  });

  test("a pipe is refused, not passed on", async () => {
    expect((await bad("await $`ls | wc -l`")).error).toContain("not a shell");
  });

  test("$VAR is refused, not passed on literally", async () => {
    expect((await bad("await $`echo $HOME`")).error).toContain("no $VAR");
  });

  test("an interpolated value is one argument, spaces and quotes included", async () => {
    await ok("write(\"it's a file.txt\", 'x')");
    expect((await ok("(await $`ls ${\"it's a file.txt\"}`.text()).trim()")).value).toBe("it's a file.txt");
  });

  test("a banner of = signs is an ordinary argument", async () => {
    expect((await ok("(await $`echo =====`.text()).trim()")).value).toBe("=====");
  });
});

describe("argv parsing", () => {
  const t = (s: TemplateStringsArray, ...v: unknown[]) => toArgv(s, v);
  test("quotes group, arrays spread, adjacent text joins", () => {
    expect(t`git log --format="%h %s" -n ${3}`).toEqual(["git", "log", "--format=%h %s", "-n", "3"]);
    expect(t`git add ${["a b", "c"]}`).toEqual(["git", "add", "a b", "c"]);
    expect(t`grep --file=${"x y"}`).toEqual(["grep", "--file=x y"]);
    expect(t`grep -n 'end$' a.txt`).toEqual(["grep", "-n", "end$", "a.txt"]);
  });
});

describe("files", () => {
  test("edit replaces exactly one occurrence", async () => {
    await ok("write('e.txt', 'one two one')");
    expect((await bad("edit('e.txt', 'one', '1')")).error).toContain("occurs 2 times");
    await ok("edit('e.txt', 'one two', '1 two')");
    expect((await ok("read('e.txt')")).value).toBe("1 two one");
  });

  test("writing outside the project is refused", async () => {
    expect((await bad("write('/tmp/bun-repl-outside.txt', 'x')")).error).toContain("not allowed");
  });

  test("writing into .git is refused", async () => {
    expect((await bad("write('.git/HEAD', 'x')")).error).toContain(".git");
  });

  test("reading a credentials file is refused", async () => {
    expect((await bad("read('.env')")).error).toContain("credentials");
  });

  test("grep reads what git shows, in TypeScript", async () => {
    const r = await ok("grep(/^alpha/, { glob: '*.txt' }).map(h => `${h.file}:${h.line}`).join(' ')");
    expect(r.value).toBe("a.txt:1 a.txt:3");
  });
});

describe("policy on programs", () => {
  test("a commit on the default branch is refused before it runs", async () => {
    const r = await bad("await $`git commit --allow-empty -m x`");
    expect(r.error).toContain("default branch");
    expect(r.commands[0]).toEqual(expect.objectContaining({ exitCode: null, denied: expect.stringContaining("default branch") }));
  });

  test("on a task branch the commit runs", async () => {
    await ok("await $`git switch -q -c task`; await $`git commit -q --allow-empty -m x`");
  });

  test("push is refused", async () => {
    expect((await bad("await $`git push origin task`")).error).toContain("Bash tool");
  });

  test("posting to the tracker is refused", async () => {
    expect((await bad("await $`gh issue create --title t --body b`")).error).toContain("tracker");
  });
});

describe("over MCP", () => {
  test("the server lists its tools and runs code", async () => {
    const transport = new StdioClientTransport({
      command: process.execPath,
      args: ["run", join(import.meta.dir, "server.ts")],
      env: { ...process.env, BUN_REPL_ROOT: root } as Record<string, string>,
      stderr: "pipe",
    });
    const client = new Client({ name: "test", version: "0" });
    await client.connect(transport);
    try {
      const tools = (await client.listTools()).tools.map((t) => t.name).sort();
      expect(tools).toEqual(["reset", "run"]);
      const first = await client.callTool({ name: "run", arguments: { code: "const k: number = 20" } });
      expect(first.isError).toBeFalsy();
      const second = await client.callTool({ name: "run", arguments: { code: "k + 22" } });
      expect((second.content as { text: string }[])[0].text).toContain("value:\n42");
      const failed = await client.callTool({ name: "run", arguments: { code: "await $`false`" } });
      expect(failed.isError).toBe(true);
    } finally {
      await client.close();
    }
  }, 20_000);
});
