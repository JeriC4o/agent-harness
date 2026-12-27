// The globals of a REPL script, as the type check sees them.
interface CmdResult { argv: string[]; exitCode: number; stdout: string; stderr: string; ok: boolean }
interface Cmd extends PromiseLike<CmdResult> {
  /** Return the result on a non-zero exit instead of throwing. */
  nothrow(): Cmd;
  quiet(): Cmd;
  stdin(text: string): Cmd;
  cwd(dir: string): Cmd;
  text(): Promise<string>;
  lines(): Promise<string[]>;
  json<T = unknown>(): Promise<T>;
}
type Arg = string | number;
declare function $(parts: TemplateStringsArray, ...values: (Arg | readonly Arg[])[]): Cmd;
declare function run(argv: readonly Arg[]): Cmd;
declare function read(path: string): string;
declare function write(path: string, text: string): { path: string; bytes: number };
declare function edit(path: string, oldText: string, newText: string): { path: string; replaced: 1 };
declare function exists(path: string): boolean;
declare function glob(pattern: string): string[];
declare function files(): string[];
interface GrepHit { file: string; line: number; text: string }
declare function grep(pattern: string | RegExp, opts?: { glob?: string; max?: number }): GrepHit[];
declare function log(...args: unknown[]): void;
declare function cd(dir: string): string;
declare function pwd(): string;
declare function env(name: string): string | undefined;
declare function sleep(ms: number): Promise<void>;
declare var console: { log(...args: unknown[]): void; error(...args: unknown[]): void; warn(...args: unknown[]): void };
