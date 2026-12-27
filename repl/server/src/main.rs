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

type Reply = Result<Value, (i64, String)>;

/// Answers MCP requests on stdin until it closes. `instructions` reach the
/// model through the initialize answer; `call` runs one tool.
fn serve(instructions: Option<&str>, tools: Value, mut call: impl FnMut(&str, &Value) -> Reply) {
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
            "initialize" => {
                let mut r = json!({
                    "protocolVersion": params.get("protocolVersion").cloned().unwrap_or(json!("2025-06-18")),
                    "capabilities": { "tools": { "listChanged": false } },
                    "serverInfo": { "name": "harness-repl", "version": env!("CARGO_PKG_VERSION") }
                });
                if let Some(text) = instructions {
                    r["instructions"] = json!(text);
                }
                Ok(r)
            }
            "ping" => Ok(json!({})),
            "tools/list" => Ok(tools.clone()),
            "tools/call" => {
                let name = params.get("name").and_then(Value::as_str).unwrap_or("");
                call(name, &params.get("arguments").cloned().unwrap_or(json!({})))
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
}

/// When the REPL cannot run, the server still starts, offers no tools and
/// tells the model why. A server that failed to start is not started again
/// by Claude Code for 15 minutes, so failing would keep the REPL away even
/// after the cause is fixed; this way the next session tries again.
fn unavailable(reason: &str) -> ! {
    eprintln!("harness-repl: {reason}");
    let text = format!("The REPL is not available in this session: {reason}");
    serve(Some(&text), json!({ "tools": [] }), |name, _| Err((-32602, format!("unknown tool {name}"))));
    std::process::exit(0);
}

struct Setup {
    root: PathBuf,
    tsc: PathBuf,
    work: PathBuf,
    own_work: bool,
}

fn setup() -> Result<Setup, String> {
    // Claude Code tells a plugin's server the project through
    // CLAUDE_PROJECT_DIR; the working directory is not documented.
    let root = std::env::var("REPL_ROOT")
        .or_else(|_| std::env::var("CLAUDE_PROJECT_DIR"))
        .or_else(|_| std::env::var("BUN_REPL_ROOT"))
        .map(PathBuf::from)
        .unwrap_or_else(|_| std::env::current_dir().expect("cwd"));
    let root = std::fs::canonicalize(&root).map_err(|e| format!("project folder {}: {e}", root.display()))?;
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
    if !tsc.is_file() {
        return Err(format!("TypeScript's checker is missing at {}; the build is incomplete", tsc.display()));
    }
    let tsc = std::fs::canonicalize(&tsc).unwrap_or(tsc);
    std::fs::create_dir_all(&work).map_err(|e| format!("work folder {}: {e}", work.display()))?;
    let work = std::fs::canonicalize(&work).unwrap_or(work);
    Ok(Setup { root, tsc, work, own_work })
}

/// `harness-repl --check`: whether the server could start here, for the
/// plugin's session-start script. Prints nothing and exits 0 when ready;
/// prints one line per warning and exits 0 when it runs with a weakness;
/// prints the reason and the cure and exits 1 when it cannot run.
fn check() -> i32 {
    let s = match setup() {
        Ok(s) => s,
        Err(e) => {
            println!("{e}");
            return 1;
        }
    };
    let r = if std::env::var("REPL_NO_SANDBOX").as_deref() == Ok("1") {
        Ok(vec!["REPL_NO_SANDBOX=1 is set, so programs the REPL starts run without the sandbox".to_string()])
    } else {
        sandbox::readiness(&s.root, &s.work, &[s.tsc.clone()])
    };
    if s.own_work {
        let _ = std::fs::remove_dir_all(&s.work);
    }
    match r {
        Ok(warnings) => {
            for w in warnings {
                println!("{w}");
            }
            0
        }
        Err(e) => {
            println!("{e}");
            1
        }
    }
}

fn main() {
    // The sandbox's start-up probe: reaching this line inside it is the answer.
    if std::env::var("HARNESS_REPL_PROBE").as_deref() == Ok("1") {
        return;
    }
    if std::env::args().nth(1).as_deref() == Some("--check") {
        std::process::exit(check());
    }
    let s = setup().unwrap_or_else(|e| unavailable(&e));
    let drop_work = |s: &Setup| {
        if s.own_work {
            let _ = std::fs::remove_dir_all(&s.work);
        }
    };
    if std::env::var("REPL_NO_SANDBOX").as_deref() != Ok("1") {
        // Returns only when already inside the sandbox.
        if let Err(e) = sandbox::confine(&s.root, &s.work, s.own_work, &[s.tsc.clone()]) {
            drop_work(&s);
            unavailable(&e);
        }
    }
    let mut repl = match Repl::new(s.root.clone(), s.tsc.clone(), s.work.clone()) {
        Ok(r) => r,
        Err(e) => {
            drop_work(&s);
            unavailable(&e)
        }
    };
    serve(None, tools(), |name, args| match name {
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
    });
    drop_work(&s);
}
