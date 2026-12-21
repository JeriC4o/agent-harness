// The functions a REPL script sees. Nothing else from the host is in scope:
// no `fetch`, no `Bun`, no `process`, no `require`. That is a convenience
// boundary, not a security one (node:vm is not a sandbox); confinement of the
// process and of every program it launches is the OS sandbox's job.

import { dirname, isAbsolute, relative, resolve, sep } from "node:path";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";

export interface CommandRecord {
  argv: string[];
  cwd: string;
  exitCode: number | null;
  ms: number;
  denied?: string;
}

export interface CmdResult {
  argv: string[];
  exitCode: number;
  stdout: string;
  stderr: string;
  ok: boolean;
}

export interface HelperEnv {
  root: string;
  log: (line: string) => void;
  record: (c: CommandRecord) => void;
}

// ---------------------------------------------------------------- policy

// Reads refused anywhere: the same families the project's permission rules deny.
const READ_DENY = [/(^|\/)\.env(\.[^/]*)?$/, /(^|\/)secrets\.json$/, /\.keys$/, /Secrets/];

const POSTING = new Set(["create", "new", "edit", "comment", "review", "close", "reopen", "merge"]);

function gitBranch(cwd: string): string | undefined {
  const r = Bun.spawnSync(["git", "rev-parse", "--abbrev-ref", "HEAD"], { cwd, stdout: "pipe", stderr: "pipe" });
  return r.exitCode === 0 ? r.stdout.toString().trim() : undefined;
}

function defaultBranches(cwd: string): Set<string> {
  const names = new Set(["main", "master"]);
  const r = Bun.spawnSync(["git", "symbolic-ref", "--short", "refs/remotes/origin/HEAD"], { cwd, stdout: "pipe", stderr: "pipe" });
  if (r.exitCode === 0) names.add(r.stdout.toString().trim().replace(/^origin\//, ""));
  return names;
}

/** Why this command may not run here, or undefined when it may. */
export function denyReason(argv: string[], cwd: string): string | undefined {
  const [prog, sub, ...rest] = argv;
  if (prog === "git") {
    if (argv.includes("--no-verify")) return "git --no-verify skips the repository's own checks";
    if (sub === "push") return "a push goes through the Bash tool, where the user is asked first";
    if (sub === "commit") {
      const b = gitBranch(cwd);
      if (b && defaultBranches(cwd).has(b)) return `a commit on the default branch (${b}): create a branch first`;
      if (rest.some((a) => /co-authored-by/i.test(a))) return "a Co-Authored-By trailer is not added unless the user asks";
    }
  }
  if (prog === "gh" && (sub === "pr" || sub === "issue") && POSTING.has(rest[0] ?? "")) {
    return "posting to the review surface or the tracker goes through the Bash tool, where the text is checked first";
  }
  return undefined;
}

// ---------------------------------------------------------------- commands

export class CommandFailed extends Error {
  constructor(public result: CmdResult) {
    const tail = (result.stderr || result.stdout).trim().split("\n").slice(-5).join("\n");
    super(`\`${result.argv.join(" ")}\` exited ${result.exitCode}${tail ? `:\n${tail}` : ""}`);
    this.name = "CommandFailed";
  }
}

export class CommandDenied extends Error {
  constructor(argv: string[], reason: string) {
    super(`\`${argv.join(" ")}\` was not run: ${reason}`);
    this.name = "CommandDenied";
  }
}

// Characters that mean something to a shell. There is no shell here, so they
// are refused rather than passed on literally and silently doing nothing.
const SHELL_META = /[|;&<>`]/;
const EXPANSION = /\$[A-Za-z_{(]/;

/** Turns a `$` template into argv: whitespace splits, quotes group, an
 *  interpolated value is one argument (an array is several). */
export function toArgv(parts: TemplateStringsArray | string[], values: unknown[]): string[] {
  const argv: string[] = [];
  let cur = "";
  let inArg = false;
  let quote: '"' | "'" | null = null;
  const flush = () => {
    if (inArg) argv.push(cur);
    cur = "";
    inArg = false;
  };
  parts.forEach((part, i) => {
    if (!quote) {
      const outside = part.replace(/'[^']*'|"(?:\\.|[^"\\])*"/g, "");
      if (SHELL_META.test(outside)) {
        throw new Error(
          `not a shell: pipes, redirects, ';' and '&' are not available in $\`…\`. ` +
            `Run one program per $\`…\` and combine the results in TypeScript.`,
        );
      }
      if (EXPANSION.test(outside)) {
        throw new Error("not a shell: no $VAR or $(…) expansion. Use env('NAME') or ${…} in the template.");
      }
    }
    for (let k = 0; k < part.length; k++) {
      const ch = part[k];
      if (quote) {
        if (ch === quote) quote = null;
        else if (quote === '"' && ch === "\\" && k + 1 < part.length) cur += part[++k];
        else cur += ch;
      } else if (ch === "'" || ch === '"') {
        quote = ch;
        inArg = true;
      } else if (/\s/.test(ch)) {
        flush();
      } else {
        cur += ch;
        inArg = true;
      }
    }
    if (i < values.length) {
      const v = values[i];
      if (Array.isArray(v) && !quote && !inArg) {
        for (const x of v) argv.push(String(x));
      } else {
        cur += Array.isArray(v) ? v.join(" ") : String(v);
        inArg = true;
      }
    }
  });
  if (quote) throw new Error(`unclosed ${quote} in $\`…\``);
  flush();
  if (argv.length === 0) throw new Error("empty command");
  return argv;
}

export function makeHelpers(env: HelperEnv) {
  let cwd = env.root;
  const live = new Set<ReturnType<typeof Bun.spawn>>();

  const abs = (p: string) => (isAbsolute(p) ? resolve(p) : resolve(cwd, p));
  const insideRoot = (p: string) => {
    const rel = relative(env.root, p);
    return rel === "" || (!rel.startsWith("..") && !isAbsolute(rel));
  };
  const show = (p: string) => (insideRoot(p) ? relative(env.root, p) || "." : p);

  async function exec(argv: string[], opts: { check: boolean; stdin?: string; dir?: string }): Promise<CmdResult> {
    const dir = opts.dir ? abs(opts.dir) : cwd;
    const reason = denyReason(argv, dir);
    if (reason) {
      env.record({ argv, cwd: show(dir), exitCode: null, ms: 0, denied: reason });
      throw new CommandDenied(argv, reason);
    }
    const t0 = performance.now();
    let proc: ReturnType<typeof Bun.spawn>;
    try {
      proc = Bun.spawn(argv, {
        cwd: dir,
        stdin: opts.stdin === undefined ? "ignore" : new TextEncoder().encode(opts.stdin),
        stdout: "pipe",
        stderr: "pipe",
      });
    } catch (e) {
      env.record({ argv, cwd: show(dir), exitCode: null, ms: 0, denied: `could not start: ${(e as Error).message}` });
      throw new Error(`\`${argv[0]}\` could not start: ${(e as Error).message}`);
    }
    live.add(proc);
    const [stdout, stderr, exitCode] = await Promise.all([
      new Response(proc.stdout as ReadableStream).text(),
      new Response(proc.stderr as ReadableStream).text(),
      proc.exited,
    ]);
    live.delete(proc);
    env.record({ argv, cwd: show(dir), exitCode, ms: Math.round(performance.now() - t0) });
    const result: CmdResult = { argv, exitCode, stdout, stderr, ok: exitCode === 0 };
    if (opts.check && exitCode !== 0) throw new CommandFailed(result);
    return result;
  }

  class Cmd implements PromiseLike<CmdResult> {
    private check = true;
    private input?: string;
    private dir?: string;
    private p?: Promise<CmdResult>;
    constructor(private argv: string[]) {}
    /** Return the result on a non-zero exit instead of throwing. */
    nothrow() {
      this.check = false;
      return this;
    }
    /** Accepted for familiarity with Bun Shell; output is never printed anyway. */
    quiet() {
      return this;
    }
    stdin(text: string) {
      this.input = text;
      return this;
    }
    cwd(dir: string) {
      this.dir = dir;
      return this;
    }
    private run() {
      return (this.p ??= exec(this.argv, { check: this.check, stdin: this.input, dir: this.dir }));
    }
    then<A = CmdResult, B = never>(ok?: ((r: CmdResult) => A | PromiseLike<A>) | null, bad?: ((e: unknown) => B | PromiseLike<B>) | null) {
      return this.run().then(ok, bad);
    }
    catch<B = never>(bad?: ((e: unknown) => B | PromiseLike<B>) | null) {
      return this.run().catch(bad);
    }
    text() {
      return this.run().then((r) => r.stdout);
    }
    lines() {
      return this.text().then((t) => t.split("\n").filter((l) => l !== ""));
    }
    json() {
      return this.text().then((t) => JSON.parse(t));
    }
  }

  const $ = (parts: TemplateStringsArray, ...values: unknown[]) => new Cmd(toArgv(parts, values));
  const run = (argv: string[]) => {
    if (!Array.isArray(argv) || argv.length === 0) throw new Error("run(argv) takes a non-empty array");
    return new Cmd(argv.map(String));
  };

  // ------------------------------------------------------------ files

  function checkRead(p: string) {
    if (READ_DENY.some((re) => re.test(p))) throw new Error(`reading ${p} is not allowed: it may hold credentials`);
  }
  function checkWrite(p: string) {
    if (!insideRoot(p)) throw new Error(`writing ${p} is not allowed: only files inside ${env.root} may be written`);
    if (p.split(sep).includes(".git")) throw new Error(`writing inside .git is not allowed: use git commands`);
    checkRead(p);
  }

  const read = (path: string) => {
    const p = abs(path);
    checkRead(p);
    return readFileSync(p, "utf8");
  };
  const exists = (path: string) => existsSync(abs(path));
  const write = (path: string, text: string) => {
    const p = abs(path);
    checkWrite(p);
    mkdirSync(dirname(p), { recursive: true });
    writeFileSync(p, text);
    return { path: show(p), bytes: Buffer.byteLength(text) };
  };
  const edit = (path: string, oldText: string, newText: string) => {
    const p = abs(path);
    checkWrite(p);
    const text = readFileSync(p, "utf8");
    const n = oldText === "" ? 0 : text.split(oldText).length - 1;
    if (n === 0) throw new Error(`edit: the old text was not found in ${show(p)}`);
    if (n > 1) throw new Error(`edit: the old text occurs ${n} times in ${show(p)}; include more context`);
    writeFileSync(p, text.replace(oldText, () => newText));
    return { path: show(p), replaced: 1 };
  };
  const glob = (pattern: string) => [...new Bun.Glob(pattern).scanSync({ cwd, dot: false })].sort();

  /** Files git would show: tracked, plus untracked ones it does not ignore. */
  const files = () => {
    const r = Bun.spawnSync(["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"], { cwd, stdout: "pipe", stderr: "pipe" });
    if (r.exitCode !== 0) throw new Error(`files(): git ls-files failed: ${r.stderr.toString().trim()}`);
    return [...new Set(r.stdout.toString().split("\0").filter(Boolean))].sort();
  };

  const grep = (pattern: string | RegExp, opts: { glob?: string; max?: number } = {}) => {
    const re = typeof pattern === "string" ? new RegExp(pattern) : pattern;
    const only = opts.glob ? new Bun.Glob(opts.glob) : undefined;
    const max = opts.max ?? 500;
    const hits: { file: string; line: number; text: string }[] = [];
    for (const f of files()) {
      if (only && !only.match(f)) continue;
      const p = resolve(cwd, f);
      if (READ_DENY.some((x) => x.test(p)) || !existsSync(p)) continue;
      const text = readFileSync(p, "utf8");
      if (text.includes("\0")) continue;
      const lines = text.split("\n");
      for (let i = 0; i < lines.length; i++) {
        re.lastIndex = 0;
        if (re.test(lines[i])) {
          hits.push({ file: f, line: i + 1, text: lines[i].slice(0, 300) });
          if (hits.length >= max) return Object.assign(hits, { truncated: true });
        }
      }
    }
    return hits;
  };

  // ------------------------------------------------------------ misc

  const log = (...args: unknown[]) =>
    env.log(args.map((a) => (typeof a === "string" ? a : Bun.inspect(a, { depth: 4 }))).join(" "));
  const cd = (dir: string) => {
    const p = abs(dir);
    if (!existsSync(p)) throw new Error(`cd: ${p} does not exist`);
    cwd = p;
    return show(p);
  };
  const pwd = () => show(cwd);
  const getenv = (name: string) => process.env[name];
  const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

  const helpers = { $, run, read, write, edit, exists, glob, files, grep, log, cd, pwd, env: getenv, sleep };
  const killAll = () => {
    for (const p of live) p.kill();
    live.clear();
  };
  return { helpers, killAll };
}
