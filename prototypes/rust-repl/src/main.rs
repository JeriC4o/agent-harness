//! MCP server over stdio (newline-delimited JSON-RPC): one REPL per process.

mod check;
mod engine;
mod natives;
mod policy;
mod prepare;
mod sandbox;

use std::io::{BufRead, Write};
use std::path::PathBuf;

use serde_json::{Value, json};

use engine::{Repl, format_result};

const DESCRIPTION: &str = "Run TypeScript in a persistent REPL instead of writing a shell command.
The code is type-checked in strict mode before it runs; a type error stops it, and nothing it would have done happens.
Variables, functions, classes and types declared in one call stay available, with their types, in the next.
Top-level await works. The value of the last expression is returned. No imports.

In scope (nothing else is):
- $`prog arg ${x}` runs ONE program with no shell: no pipes, redirects, globs or $VAR. An interpolated value is one
  argument, whatever it contains, so nothing needs quoting. Await it for {exitCode, stdout, stderr, ok}.
  It THROWS on a non-zero exit; add .nothrow() to get the result instead. Also .text(), .lines(), .json(),
  .stdin(text), .cwd(dir).
- run([\"prog\", \"arg\"]) - the same with an argv array.
- read(path), write(path, text), edit(path, oldText, newText) - edit replaces exactly one occurrence or throws.
  These and exists, glob, files, grep return their result directly: no await, no .catch; use try/catch.
  Only $, run and sleep return promises.
- exists(path), glob(pattern), files() (what git shows), grep(regex, {glob}) -> [{file, line, text}].
- cd(dir), pwd(), env(name), sleep(ms), log(...) (console.log works too).

Combine results in TypeScript (filter, map, regex) instead of piping into grep, sed or awk.
Every program started is listed in the result with its exit code, whatever the script did with it.

Not allowed here, with the reason in the error: git push, a commit on the default branch, --no-verify,
a Co-Authored-By trailer, gh pr/issue posting commands, writing outside the project or into .git,
reading files that may hold credentials. Use the Bash tool where a step must ask the user.";

fn tools() -> Value {
    json!({ "tools": [
        { "name": "run", "title": "Run TypeScript", "description": DESCRIPTION,
          "inputSchema": { "type": "object", "required": ["code"], "properties": {
              "code": { "type": "string", "description": "TypeScript to run" },
              "timeout_ms": { "type": "integer", "minimum": 1, "maximum": 600000, "description": "Default 120000" } } } },
        { "name": "reset", "title": "Reset the REPL",
          "description": "Forget every variable and type.",
          "inputSchema": { "type": "object", "properties": {} } }
    ] })
}

fn text_result(text: String, is_error: bool) -> Value {
    json!({ "content": [{ "type": "text", "text": text }], "isError": is_error })
}

fn main() {
    // The sandbox's start-up probe: reaching this line inside it is the answer.
    if std::env::var("HARNESS_REPL_PROBE").as_deref() == Ok("1") {
        return;
    }
    let fail = |m: String| -> ! {
        eprintln!("harness-repl: {m}");
        std::process::exit(2);
    };
    // Claude Code tells a plugin's server the project through
    // CLAUDE_PROJECT_DIR; the working directory is not documented.
    let root = std::env::var("REPL_ROOT")
        .or_else(|_| std::env::var("CLAUDE_PROJECT_DIR"))
        .or_else(|_| std::env::var("BUN_REPL_ROOT"))
        .map(PathBuf::from)
        .unwrap_or_else(|_| std::env::current_dir().expect("cwd"));
    let root = std::fs::canonicalize(&root).unwrap_or_else(|e| fail(format!("project folder {}: {e}", root.display())));
    let tsc = std::env::var("REPL_TSC").map(PathBuf::from).unwrap_or_else(|_| {
        std::env::current_exe().ok().and_then(|p| p.parent().map(|d| d.join("tsc"))).unwrap_or_else(|| PathBuf::from("tsc"))
    });
    // A folder the server makes for itself is removed when it exits; the
    // sandboxed copy learns that through HARNESS_REPL_OWN_WORK.
    let own_work = std::env::var("REPL_WORK_DIR").is_err() || std::env::var("HARNESS_REPL_OWN_WORK").as_deref() == Ok("1");
    let work = std::env::var("REPL_WORK_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|_| std::env::temp_dir().join(format!("harness-repl-{}", std::process::id())));

    // Relative paths in an MCP config are read against the server's cwd.
    let cwd = std::env::current_dir().expect("cwd");
    let (tsc, work) = (cwd.join(tsc), cwd.join(work));
    if let Err(e) = std::fs::create_dir_all(&work) {
        fail(format!("work folder {}: {e}", work.display()));
    }
    let work = std::fs::canonicalize(&work).unwrap_or(work);
    if std::env::var("REPL_NO_SANDBOX").as_deref() != Ok("1") {
        // Returns only when already inside the sandbox.
        let tsc = std::fs::canonicalize(&tsc).unwrap_or_else(|_| tsc.clone());
        if let Err(e) = sandbox::confine(&root, &work, own_work, &[tsc]) {
            fail(e);
        }
    }
    let mut repl = match Repl::new(root, tsc, work.clone()) {
        Ok(r) => r,
        Err(e) => fail(e),
    };

    let stdin = std::io::stdin();
    let mut stdout = std::io::stdout();
    for line in stdin.lock().lines() {
        let Ok(line) = line else { break };
        if line.trim().is_empty() {
            continue;
        }
        let Ok(msg) = serde_json::from_str::<Value>(&line) else { continue };
        let Some(id) = msg.get("id").cloned() else { continue }; // a notification
        let method = msg.get("method").and_then(Value::as_str).unwrap_or("");
        let params = msg.get("params").cloned().unwrap_or(Value::Null);
        let reply = match method {
            "initialize" => Ok(json!({
                "protocolVersion": params.get("protocolVersion").cloned().unwrap_or(json!("2025-06-18")),
                "capabilities": { "tools": { "listChanged": false } },
                "serverInfo": { "name": "harness-repl", "version": "0.0.1" }
            })),
            "ping" => Ok(json!({})),
            "tools/list" => Ok(tools()),
            "tools/call" => {
                let name = params.get("name").and_then(Value::as_str).unwrap_or("");
                let args = params.get("arguments").cloned().unwrap_or(json!({}));
                match name {
                    "run" => {
                        let code = args.get("code").and_then(Value::as_str).unwrap_or("");
                        let timeout = args.get("timeout_ms").and_then(Value::as_u64).unwrap_or(120_000).clamp(1, 600_000);
                        let r = repl.run(code, timeout);
                        Ok(text_result(format_result(&r), !r.ok))
                    }
                    "reset" => Ok(match repl.reset() {
                        Ok(()) => text_result("reset".into(), false),
                        Err(e) => text_result(format!("reset failed: {e}"), true),
                    }),
                    other => Err((-32602, format!("unknown tool {other}"))),
                }
            }
            other => Err((-32601, format!("method not found: {other}"))),
        };
        let resp = match reply {
            Ok(result) => json!({ "jsonrpc": "2.0", "id": id, "result": result }),
            Err((code, message)) => json!({ "jsonrpc": "2.0", "id": id, "error": { "code": code, "message": message } }),
        };
        let _ = writeln!(stdout, "{resp}");
        let _ = stdout.flush();
    }
    if own_work {
        let _ = std::fs::remove_dir_all(&work);
    }
}
