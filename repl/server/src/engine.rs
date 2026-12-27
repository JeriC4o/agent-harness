//! One REPL: a QuickJS context whose globals are only the prelude's
//! functions, the type checker that guards it, and the record of one call.

use std::cell::RefCell;
use std::path::PathBuf;
use std::rc::Rc;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use rquickjs::{CatchResultExt, CaughtError, Context, Function, Promise, Runtime, Value};

use crate::check::Checker;
use crate::natives::{install, CmdRec, State};
use crate::prepare::prepare;

pub struct RunResult {
    pub ok: bool,
    pub value: Option<String>,
    pub error: Option<String>,
    pub logs: Vec<String>,
    pub commands: Vec<CmdRec>,
    pub ms: u128,
}

pub struct Repl {
    rt: Runtime,
    ctx: Context,
    st: Rc<RefCell<State>>,
    root: PathBuf,
    stop: Arc<AtomicBool>,
    checker: Checker,
}

const MAX_TEXT: usize = 20_000;

/// "Name: message" for a thrown error, without the engine's stack.
fn describe(e: CaughtError<'_>) -> String {
    match e {
        CaughtError::Exception(ex) => {
            let name: String = ex.as_object().get("name").unwrap_or_else(|_| "Error".into());
            format!("{name}: {}", ex.message().unwrap_or_default())
        }
        CaughtError::Value(v) => format!("thrown: {v:?}"),
        CaughtError::Error(err) => err.to_string(),
    }
}

fn clip(s: String) -> String {
    if s.chars().count() <= MAX_TEXT {
        return s;
    }
    let head: String = s.chars().take(MAX_TEXT).collect();
    format!("{head}\n… [{} more characters not shown]", s.chars().count() - MAX_TEXT)
}

impl Repl {
    pub fn new(root: PathBuf, tsc: PathBuf, work: PathBuf) -> Result<Self, String> {
        let rt = Runtime::new().map_err(|e| e.to_string())?;
        let stop = Arc::new(AtomicBool::new(false));
        let flag = stop.clone();
        rt.set_interrupt_handler(Some(Box::new(move || flag.load(Ordering::Relaxed))));
        let ctx = Context::full(&rt).map_err(|e| e.to_string())?;
        let st = Rc::new(RefCell::new(State::new(root.clone(), 120_000)));
        let checker = Checker::new(tsc, work).map_err(|e| format!("type check workspace: {e}"))?;
        let repl = Self { rt, ctx, st, root, stop, checker };
        repl.install()?;
        Ok(repl)
    }

    fn install(&self) -> Result<(), String> {
        let st = self.st.clone();
        self.ctx.with(|ctx| install(&ctx, st).catch(&ctx).map_err(|e| format!("prelude: {e}")))
    }

    pub fn reset(&mut self) -> Result<(), String> {
        self.ctx = Context::full(&self.rt).map_err(|e| e.to_string())?;
        self.st = Rc::new(RefCell::new(State::new(self.root.clone(), 120_000)));
        self.checker.reset();
        self.install()
    }

    pub fn run(&mut self, code: &str, timeout_ms: u64) -> RunResult {
        let t0 = Instant::now();
        {
            let mut st = self.st.borrow_mut();
            st.logs.clear();
            st.commands.clear();
            st.timeout_ms = timeout_ms;
            st.deadline = t0 + Duration::from_millis(timeout_ms);
        }
        let outcome = self.run_inner(code, t0 + Duration::from_millis(timeout_ms), timeout_ms);
        let mut st = self.st.borrow_mut();
        let (ok, value, error) = match outcome {
            Ok(v) => (true, v, None),
            Err(e) => (false, None, Some(clip(e))),
        };
        RunResult {
            ok,
            value,
            error,
            logs: std::mem::take(&mut st.logs),
            commands: std::mem::take(&mut st.commands),
            ms: t0.elapsed().as_millis(),
        }
    }

    fn run_inner(&mut self, code: &str, deadline: Instant, timeout_ms: u64) -> Result<Option<String>, String> {
        let prepared = prepare(code)?;
        let pending = self.checker.check(code, &prepared.names)?;

        // A watchdog sets the interrupt flag at the deadline, so an endless
        // loop in the script itself is stopped too.
        self.stop.store(false, Ordering::Relaxed);
        let flag = self.stop.clone();
        let watchdog_done = Arc::new(AtomicBool::new(false));
        let done = watchdog_done.clone();
        let watchdog = std::thread::spawn(move || {
            while !done.load(Ordering::Relaxed) {
                if Instant::now() >= deadline {
                    flag.store(true, Ordering::Relaxed);
                    return;
                }
                std::thread::sleep(Duration::from_millis(5));
            }
        });

        let result = self.ctx.with(|ctx| -> Result<Option<String>, String> {
            let promise: Promise = ctx.eval_promise(prepared.js.clone()).catch(&ctx).map_err(describe)?;
            let settled: Value = promise.finish::<Value>().catch(&ctx).map_err(describe)?;
            // The promise of a script evaluated with top-level await resolves
            // to { value: <the last expression> }.
            let value: Value = match settled.as_object() {
                Some(o) => o.get("value").unwrap_or(settled.clone()),
                None => settled,
            };
            if value.is_undefined() {
                return Ok(None);
            }
            let show: Function = ctx.globals().get("__show").map_err(|e| e.to_string())?;
            let text: String = show.call((value,)).catch(&ctx).map_err(describe)?;
            Ok(Some(text))
        });
        watchdog_done.store(true, Ordering::Relaxed);
        let _ = watchdog.join();
        let timed_out = Instant::now() >= deadline;
        self.stop.store(false, Ordering::Relaxed);

        match result {
            Ok(v) => {
                self.checker.commit(pending);
                Ok(v)
            }
            Err(_) if timed_out => Err(format!("timed out after {timeout_ms} ms; the programs it started were stopped")),
            Err(e) => Err(e),
        }
    }
}

pub fn format_result(r: &RunResult) -> String {
    let mut out = vec![if r.ok { format!("ok ({} ms)", r.ms) } else { format!("failed ({} ms)", r.ms) }];
    if let Some(e) = &r.error {
        out.push(format!("error:\n{e}"));
    }
    if let Some(v) = &r.value {
        out.push(format!("value:\n{}", clip(v.clone())));
    }
    if !r.commands.is_empty() {
        let lines: Vec<String> = r
            .commands
            .iter()
            .map(|c| {
                let what = match (&c.denied, c.exit_code) {
                    (Some(d), _) => format!("DENIED: {d}"),
                    (None, Some(code)) => format!("exit {code}, {} ms", c.ms),
                    (None, None) => "no exit code".into(),
                };
                let line = format!("  {}  [{}]  → {what}", c.argv.join(" "), c.cwd);
                match &c.note {
                    Some(n) => format!("{line}\n    note: {n}"),
                    None => line,
                }
            })
            .collect();
        out.push(format!("commands:\n{}", lines.join("\n")));
    }
    if !r.logs.is_empty() {
        out.push(format!("logs:\n{}", clip(r.logs.join("\n"))));
    }
    out.join("\n\n")
}
