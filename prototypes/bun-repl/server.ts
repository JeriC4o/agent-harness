// MCP server over stdio: one REPL per server process, so per Claude Code session.

import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";
import { Repl, formatResult } from "./engine.ts";

const DESCRIPTION = `Run TypeScript in a persistent REPL instead of writing a shell command.
Variables, functions and classes declared in one call stay available in the next. Top-level await works.
The value of the last expression is returned. No imports.

In scope (nothing else from the host is):
- $\`prog arg ${"${x}"}\` runs ONE program with no shell: no pipes, redirects, globs or $VAR. An interpolated value
  is one argument, whatever it contains, so nothing needs quoting. Await it for {exitCode, stdout, stderr, ok}.
  It THROWS on a non-zero exit; add .nothrow() to get the result instead. Also .text(), .lines(), .json(),
  .stdin(text), .cwd(dir).
- run(["prog", "arg"]) - the same with an argv array.
- read(path), write(path, text), edit(path, oldText, newText) - edit replaces exactly one occurrence or throws.
- exists(path), glob(pattern), files() (what git shows), grep(regex, {glob}) -> [{file, line, text}].
- cd(dir), pwd(), env(name), sleep(ms), log(...) (console.log works too).

Combine results in TypeScript (filter, map, regex) instead of piping into grep, sed or awk.
Every program started is listed in the result with its exit code, whatever the script did with it.

Not allowed here, with the reason in the error: git push, a commit on the default branch, --no-verify,
a Co-Authored-By trailer, gh pr/issue posting commands, writing outside the project or into .git,
reading files that may hold credentials. Use the Bash tool where a step must ask the user.`;

const root = process.env.BUN_REPL_ROOT ?? process.cwd();
const repl = new Repl(root);
const server = new McpServer({ name: "bun-repl", version: "0.0.1" });

server.registerTool(
  "run",
  {
    title: "Run TypeScript",
    description: DESCRIPTION,
    inputSchema: {
      code: z.string().describe("TypeScript to run"),
      timeout_ms: z.number().int().positive().max(600_000).optional().describe("Default 120000"),
    },
  },
  async ({ code, timeout_ms }) => {
    const r = await repl.run(code, timeout_ms);
    return { content: [{ type: "text", text: formatResult(r) }], isError: !r.ok };
  },
);

server.registerTool(
  "reset",
  { title: "Reset the REPL", description: "Forget every variable and stop the programs still running." },
  async () => {
    repl.reset();
    return { content: [{ type: "text", text: "reset" }] };
  },
);

await server.connect(new StdioServerTransport());
