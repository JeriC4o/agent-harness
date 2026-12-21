// A persistent TypeScript REPL. Bun's transpiler in REPL mode strips the
// types, hoists top-level declarations to `var`s of the context and wraps the
// rest in a function returning the last expression, so state carries over
// from one call to the next and top-level `await` works.

import vm from "node:vm";
import { makeHelpers, type CommandRecord } from "./helpers.ts";

export interface RunResult {
  ok: boolean;
  value?: string;
  error?: string;
  logs: string[];
  commands: CommandRecord[];
  ms: number;
}

const MAX_TEXT = 20_000;

const clip = (s: string) =>
  s.length <= MAX_TEXT ? s : `${s.slice(0, MAX_TEXT)}\n… [${s.length - MAX_TEXT} more characters not shown]`;

function show(v: unknown): string {
  return clip(typeof v === "string" ? v : Bun.inspect(v, { depth: 5 }));
}

function showError(e: unknown): string {
  if (e && typeof e === "object" && "message" in e) {
    const name = (e as { name?: string }).name ?? "Error";
    return clip(`${name}: ${(e as { message: string }).message}`);
  }
  return clip(`thrown: ${show(e)}`);
}

export class Repl {
  private ctx!: vm.Context;
  private killAll: () => void = () => {};
  private logs: string[] = [];
  private commands: CommandRecord[] = [];
  private transpiler = new Bun.Transpiler({ loader: "ts", replMode: true } as ConstructorParameters<typeof Bun.Transpiler>[0]);

  constructor(readonly root: string) {
    this.reset();
  }

  reset() {
    this.killAll();
    const { helpers, killAll } = makeHelpers({
      root: this.root,
      log: (line) => this.logs.push(line),
      record: (c) => this.commands.push(c),
    });
    this.killAll = killAll;
    this.ctx = vm.createContext({ ...helpers, console: { log: helpers.log, error: helpers.log, warn: helpers.log } });
  }

  async run(code: string, timeoutMs = 120_000): Promise<RunResult> {
    this.logs = [];
    this.commands = [];
    const t0 = performance.now();
    const done = (r: Pick<RunResult, "ok" | "value" | "error">): RunResult => ({
      ...r,
      logs: this.logs,
      commands: this.commands,
      ms: Math.round(performance.now() - t0),
    });

    let js: string;
    try {
      js = this.transpiler.transformSync(code);
    } catch (e) {
      return done({ ok: false, error: `the code does not parse: ${showError(e)}` });
    }

    let timer: ReturnType<typeof setTimeout> | undefined;
    try {
      const out = vm.runInContext(js, this.ctx, { timeout: timeoutMs });
      const timeout = new Promise<never>((_, reject) => {
        timer = setTimeout(() => {
          this.killAll();
          reject(new Error(`timed out after ${timeoutMs} ms; the programs it started were stopped`));
        }, timeoutMs);
      });
      const settled = await Promise.race([Promise.resolve(out), timeout]);
      const value = settled && typeof settled === "object" && "value" in settled ? (settled as { value: unknown }).value : settled;
      return done({ ok: true, value: value === undefined ? undefined : show(value) });
    } catch (e) {
      return done({ ok: false, error: showError(e) });
    } finally {
      clearTimeout(timer);
    }
  }
}

/** The tool result as the model reads it: every command with its exit code,
 *  whatever the script did with the result. */
export function formatResult(r: RunResult): string {
  const out: string[] = [r.ok ? `ok (${r.ms} ms)` : `failed (${r.ms} ms)`];
  if (r.error) out.push(`error:\n${r.error}`);
  if (r.value !== undefined) out.push(`value:\n${r.value}`);
  if (r.commands.length) {
    out.push(
      "commands:\n" +
        r.commands
          .map((c) => {
            const what = c.denied ? `DENIED: ${c.denied}` : `exit ${c.exitCode}, ${c.ms} ms`;
            return `  ${c.argv.join(" ")}  [${c.cwd}]  → ${what}`;
          })
          .join("\n"),
    );
  }
  if (r.logs.length) out.push(`logs:\n${clip(r.logs.join("\n"))}`);
  return out.join("\n\n");
}
