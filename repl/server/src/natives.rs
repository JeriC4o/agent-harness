//! The functions the prelude builds on. Everything a rule depends on is
//! checked here: the program policy, which paths may be written, which may be
//! read, and the time limit.

use std::cell::RefCell;
use std::io::{Read, Write};
use std::path::{Component, Path, PathBuf};
use std::process::{Command, Stdio};
use std::rc::Rc;
use std::thread;
use std::time::{Duration, Instant};

use globset::GlobBuilder;
use rquickjs::function::Opt;
use rquickjs::{Ctx, Exception, Function, Object, Result as JsResult};

use crate::policy::{Env, deny_reason};

pub struct CmdRec {
    pub argv: Vec<String>,
    pub cwd: String,
    pub exit_code: Option<i32>,
    pub ms: u128,
    pub denied: Option<String>,
    pub note: Option<String>,
}

pub struct State {
    pub root: PathBuf,
    pub cwd: PathBuf,
    pub logs: Vec<String>,
    pub commands: Vec<CmdRec>,
    pub deadline: Instant,
    pub timeout_ms: u64,
}

fn normalize(p: &Path) -> PathBuf {
    let mut out = PathBuf::new();
    for c in p.components() {
        match c {
            Component::ParentDir => {
                out.pop();
            }
            Component::CurDir => {}
            other => out.push(other.as_os_str()),
        }
    }
    out
}

fn read_denied(p: &Path) -> bool {
    let name = p.file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_default();
    name == ".env" || name.starts_with(".env.") || name == "secrets.json" || name.ends_with(".keys") || p.to_string_lossy().contains("Secrets")
}

impl State {
    pub fn new(root: PathBuf, timeout_ms: u64) -> Self {
        Self { cwd: root.clone(), root, logs: vec![], commands: vec![], deadline: Instant::now(), timeout_ms }
    }
    fn abs(&self, p: &str) -> PathBuf {
        let p = Path::new(p);
        normalize(&if p.is_absolute() { p.to_path_buf() } else { self.cwd.join(p) })
    }
    fn show(&self, p: &Path) -> String {
        match p.strip_prefix(&self.root) {
            Ok(rel) if rel.as_os_str().is_empty() => ".".into(),
            Ok(rel) => rel.to_string_lossy().into(),
            Err(_) => p.to_string_lossy().into(),
        }
    }
    fn check_read(&self, p: &Path) -> Result<(), String> {
        if read_denied(p) {
            return Err(format!("reading {} is not allowed: it may hold credentials", p.display()));
        }
        Ok(())
    }
    fn check_write(&self, p: &Path) -> Result<(), String> {
        if !p.starts_with(&self.root) {
            return Err(format!(
                "writing {} is not allowed: only files inside {} may be written",
                p.display(),
                self.root.display()
            ));
        }
        if p.components().any(|c| c.as_os_str() == ".git") {
            return Err("writing inside .git is not allowed: use git commands".into());
        }
        self.check_read(p)
    }
    fn timed_out(&self) -> String {
        format!("timed out after {} ms; the programs it started were stopped", self.timeout_ms)
    }

    fn spawn(&mut self, argv: Vec<String>, dir: Option<String>, stdin: Option<String>, check: bool) -> Result<(i32, String, String), String> {
        if argv.is_empty() {
            return Err("empty command".into());
        }
        let dir = dir.map(|d| self.abs(&d)).unwrap_or_else(|| self.cwd.clone());
        let shown = self.show(&dir);
        let joined = argv.join(" ");
        let env: Env = std::env::vars_os().collect();
        let judged = deny_reason(&argv, &dir, &env, stdin.as_deref(), &self.root);
        if let Some(reason) = judged.refused {
            self.commands.push(CmdRec { argv, cwd: shown, exit_code: None, ms: 0, denied: Some(reason.clone()), note: None });
            return Err(format!("`{joined}` was not run: {reason}"));
        }
        let note = judged.note;
        let t0 = Instant::now();
        let child = Command::new(&argv[0])
            .args(&argv[1..])
            .current_dir(&dir)
            .stdin(if stdin.is_some() { Stdio::piped() } else { Stdio::null() })
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn();
        let mut child = match child {
            Ok(c) => c,
            Err(e) => {
                let why = format!("could not start: {e}");
                self.commands.push(CmdRec { argv, cwd: shown, exit_code: None, ms: 0, denied: Some(why.clone()), note });
                return Err(format!("`{joined}` {why}"));
            }
        };
        if let (Some(text), Some(mut pipe)) = (stdin, child.stdin.take()) {
            thread::spawn(move || {
                let _ = pipe.write_all(text.as_bytes());
            });
        }
        let mut out_pipe = child.stdout.take().expect("stdout is piped");
        let mut err_pipe = child.stderr.take().expect("stderr is piped");
        let out_t = thread::spawn(move || {
            let mut s = Vec::new();
            let _ = out_pipe.read_to_end(&mut s);
            s
        });
        let err_t = thread::spawn(move || {
            let mut s = Vec::new();
            let _ = err_pipe.read_to_end(&mut s);
            s
        });
        let status = loop {
            match child.try_wait() {
                Ok(Some(st)) => break Some(st),
                Ok(None) if Instant::now() >= self.deadline => {
                    let _ = child.kill();
                    let _ = child.wait();
                    break None;
                }
                Ok(None) => thread::sleep(Duration::from_millis(2)),
                Err(_) => break None,
            }
        };
        let stdout = String::from_utf8_lossy(&out_t.join().unwrap_or_default()).to_string();
        let stderr = String::from_utf8_lossy(&err_t.join().unwrap_or_default()).to_string();
        let ms = t0.elapsed().as_millis();
        let Some(status) = status else {
            self.commands.push(CmdRec { argv, cwd: shown, exit_code: None, ms, denied: Some("stopped at the time limit".into()), note });
            return Err(self.timed_out());
        };
        let code = status.code().unwrap_or(-1);
        self.commands.push(CmdRec { argv, cwd: shown, exit_code: Some(code), ms, denied: None, note });
        if check && code != 0 {
            let tail_src = if stderr.trim().is_empty() { &stdout } else { &stderr };
            let lines: Vec<&str> = tail_src.trim().lines().collect();
            let tail = lines[lines.len().saturating_sub(5)..].join("\n");
            return Err(if tail.is_empty() { format!("`{joined}` exited {code}") } else { format!("`{joined}` exited {code}:\n{tail}") });
        }
        Ok((code, stdout, stderr))
    }

    fn files(&self) -> Result<Vec<String>, String> {
        let out = Command::new("git")
            .args(["ls-files", "-z", "--cached", "--others", "--exclude-standard"])
            .current_dir(&self.cwd)
            .output()
            .map_err(|e| format!("files(): git could not start: {e}"))?;
        if !out.status.success() {
            return Err(format!("files(): git ls-files failed: {}", String::from_utf8_lossy(&out.stderr).trim()));
        }
        let mut v: Vec<String> = String::from_utf8_lossy(&out.stdout).split('\0').filter(|s| !s.is_empty()).map(String::from).collect();
        v.sort();
        v.dedup();
        Ok(v)
    }
}

fn matcher(pattern: &str) -> Result<globset::GlobMatcher, String> {
    GlobBuilder::new(pattern)
        .literal_separator(true)
        .build()
        .map(|g| g.compile_matcher())
        .map_err(|e| format!("bad glob {pattern}: {e}"))
}

fn walk(base: &Path, dir: &Path, m: &globset::GlobMatcher, out: &mut Vec<String>) {
    let Ok(rd) = std::fs::read_dir(dir) else { return };
    for e in rd.flatten() {
        let name = e.file_name().to_string_lossy().to_string();
        if name.starts_with('.') {
            continue;
        }
        let p = e.path();
        let rel = p.strip_prefix(base).unwrap_or(&p).to_string_lossy().to_string();
        if m.is_match(&rel) {
            out.push(rel);
        }
        if e.file_type().map(|t| t.is_dir()).unwrap_or(false) {
            walk(base, &p, m, out);
        }
    }
}

pub fn install<'js>(ctx: &Ctx<'js>, st: Rc<RefCell<State>>) -> JsResult<()> {
    let n = Object::new(ctx.clone())?;
    let err = |ctx: &Ctx<'js>, m: String| Exception::throw_message(ctx, &m);

    let s = st.clone();
    n.set(
        "spawn",
        Function::new(ctx.clone(), move |ctx: Ctx<'js>, argv: Vec<String>, dir: Opt<Option<String>>, stdin: Opt<Option<String>>, check: Opt<bool>| -> JsResult<Object<'js>> {
            let r = s.borrow_mut().spawn(argv.clone(), dir.0.flatten(), stdin.0.flatten(), check.0.unwrap_or(true));
            match r {
                Ok((code, stdout, stderr)) => {
                    let o = Object::new(ctx.clone())?;
                    o.set("argv", argv)?;
                    o.set("exitCode", code)?;
                    o.set("stdout", stdout)?;
                    o.set("stderr", stderr)?;
                    o.set("ok", code == 0)?;
                    Ok(o)
                }
                Err(m) => Err(Exception::throw_message(&ctx, &m)),
            }
        })?,
    )?;

    let s = st.clone();
    n.set(
        "read",
        Function::new(ctx.clone(), move |ctx: Ctx<'js>, path: String| -> JsResult<String> {
            let st = s.borrow();
            let p = st.abs(&path);
            st.check_read(&p).map_err(|m| err(&ctx, m))?;
            std::fs::read_to_string(&p).map_err(|e| err(&ctx, format!("read {}: {e}", st.show(&p))))
        })?,
    )?;

    let s = st.clone();
    n.set(
        "readForGrep",
        Function::new(ctx.clone(), move |rel: String| -> Option<String> {
            let st = s.borrow();
            let p = st.abs(&rel);
            if read_denied(&p) {
                return None;
            }
            let bytes = std::fs::read(&p).ok()?;
            if bytes.contains(&0) {
                return None;
            }
            Some(String::from_utf8_lossy(&bytes).to_string())
        })?,
    )?;

    let s = st.clone();
    n.set(
        "write",
        Function::new(ctx.clone(), move |ctx: Ctx<'js>, path: String, text: String| -> JsResult<Object<'js>> {
            let st = s.borrow();
            let p = st.abs(&path);
            st.check_write(&p).map_err(|m| err(&ctx, m))?;
            if let Some(parent) = p.parent() {
                std::fs::create_dir_all(parent).map_err(|e| err(&ctx, format!("write {}: {e}", st.show(&p))))?;
            }
            std::fs::write(&p, &text).map_err(|e| err(&ctx, format!("write {}: {e}", st.show(&p))))?;
            let o = Object::new(ctx.clone())?;
            o.set("path", st.show(&p))?;
            o.set("bytes", text.len())?;
            Ok(o)
        })?,
    )?;

    let s = st.clone();
    n.set(
        "edit",
        Function::new(ctx.clone(), move |ctx: Ctx<'js>, path: String, old: String, new: String| -> JsResult<Object<'js>> {
            let st = s.borrow();
            let p = st.abs(&path);
            st.check_write(&p).map_err(|m| err(&ctx, m))?;
            let text = std::fs::read_to_string(&p).map_err(|e| err(&ctx, format!("edit {}: {e}", st.show(&p))))?;
            let count = if old.is_empty() { 0 } else { text.matches(old.as_str()).count() };
            if count == 0 {
                return Err(err(&ctx, format!("edit: the old text was not found in {}", st.show(&p))));
            }
            if count > 1 {
                return Err(err(&ctx, format!("edit: the old text occurs {count} times in {}; include more context", st.show(&p))));
            }
            std::fs::write(&p, text.replacen(old.as_str(), &new, 1)).map_err(|e| err(&ctx, format!("edit {}: {e}", st.show(&p))))?;
            let o = Object::new(ctx.clone())?;
            o.set("path", st.show(&p))?;
            o.set("replaced", 1)?;
            Ok(o)
        })?,
    )?;

    let s = st.clone();
    n.set("exists", Function::new(ctx.clone(), move |path: String| -> bool { s.borrow().abs(&path).exists() })?)?;

    let s = st.clone();
    n.set(
        "glob",
        Function::new(ctx.clone(), move |ctx: Ctx<'js>, pattern: String| -> JsResult<Vec<String>> {
            let st = s.borrow();
            let m = matcher(&pattern).map_err(|m| err(&ctx, m))?;
            let mut out = Vec::new();
            walk(&st.cwd, &st.cwd, &m, &mut out);
            out.sort();
            Ok(out)
        })?,
    )?;

    n.set(
        "globMatch",
        Function::new(ctx.clone(), move |ctx: Ctx<'js>, pattern: String, path: String| -> JsResult<bool> {
            Ok(matcher(&pattern).map_err(|m| err(&ctx, m))?.is_match(&path))
        })?,
    )?;

    let s = st.clone();
    n.set(
        "files",
        Function::new(ctx.clone(), move |ctx: Ctx<'js>| -> JsResult<Vec<String>> { s.borrow().files().map_err(|m| err(&ctx, m)) })?,
    )?;

    let s = st.clone();
    n.set("log", Function::new(ctx.clone(), move |line: String| s.borrow_mut().logs.push(line))?)?;

    let s = st.clone();
    n.set(
        "cd",
        Function::new(ctx.clone(), move |ctx: Ctx<'js>, dir: String| -> JsResult<String> {
            let mut st = s.borrow_mut();
            let p = st.abs(&dir);
            if !p.is_dir() {
                return Err(err(&ctx, format!("cd: {} does not exist", p.display())));
            }
            st.cwd = p.clone();
            Ok(st.show(&p))
        })?,
    )?;

    let s = st.clone();
    n.set("pwd", Function::new(ctx.clone(), move || -> String { let st = s.borrow(); st.show(&st.cwd) })?)?;

    n.set("env", Function::new(ctx.clone(), move |name: String| -> Option<String> { std::env::var(name).ok() })?)?;

    let s = st.clone();
    n.set(
        "sleep",
        Function::new(ctx.clone(), move |ctx: Ctx<'js>, ms: f64| -> JsResult<()> {
            let st = s.borrow();
            let want = Duration::from_millis(ms.max(0.0) as u64);
            let left = st.deadline.saturating_duration_since(Instant::now());
            if want > left {
                thread::sleep(left);
                return Err(err(&ctx, st.timed_out()));
            }
            thread::sleep(want);
            Ok(())
        })?,
    )?;

    ctx.globals().set("__native", n)?;
    ctx.eval::<(), _>(include_str!("prelude.js"))?;
    Ok(())
}
