//! The OS sandbox, applied by the server to itself so no runtime has to be
//! installed beside it. The server re-runs itself inside the sandbox, and
//! every program it starts inherits it:
//!
//! - macOS: `sandbox-exec` with a Seatbelt profile.
//! - Linux: bubblewrap (`bwrap`), which must be installed.
//!
//! Writes are confined to the project and the server's own work folder; the
//! project's `.env`, `.env.*` and `secrets.json` cannot be written; `~/.ssh`,
//! `~/.aws`, `~/.gnupg` and `~/.netrc` cannot be read. Network is NOT limited
//! yet: a list of allowed hosts needs a local proxy, which is a later step.

use std::path::{Path, PathBuf};

const MARK: &str = "HARNESS_REPL_SANDBOXED";

fn home() -> Result<PathBuf, String> {
    let home = std::env::var("HOME").map_err(|_| "HOME is not set".to_string())?;
    Ok(std::fs::canonicalize(&home).unwrap_or_else(|_| home.into()))
}

/// Re-runs the server inside the sandbox and does not return, unless it is
/// already inside one. REPL_NO_SANDBOX=1 (the control run) skips the call.
#[cfg(unix)]
pub fn confine(root: &Path, work: &Path, own_work: bool, tools: &[PathBuf]) -> Result<(), String> {
    use std::os::unix::process::CommandExt;
    if std::env::var(MARK).as_deref() == Ok("1") {
        return Ok(());
    }
    let exe = std::env::current_exe().map_err(|e| format!("own path: {e}"))?;
    // The server's own folder and tsc's must stay visible inside, wherever
    // they are installed.
    let mut tools: Vec<PathBuf> = tools.iter().filter_map(|p| p.parent().map(Path::to_path_buf)).collect();
    tools.extend(exe.parent().map(Path::to_path_buf));
    let (program, mut args) = wrapper(root, work, &home()?, &tools)?;
    args.push(exe.into_os_string());
    let err = std::process::Command::new(&program)
        .args(args)
        .args(std::env::args_os().skip(1))
        .env(MARK, "1")
        .env("REPL_ROOT", root)
        .env("REPL_WORK_DIR", work)
        .env("HARNESS_REPL_OWN_WORK", if own_work { "1" } else { "0" })
        .exec();
    Err(format!("could not start under {}: {err}", program.display()))
}

#[cfg(not(unix))]
pub fn confine(_root: &Path, _work: &Path, _own_work: bool, _tools: &[PathBuf]) -> Result<(), String> {
    Err("this build has no OS sandbox for this platform".into())
}

// ---------------------------------------------------------------- macOS

#[cfg(target_os = "macos")]
fn wrapper(root: &Path, work: &Path, home: &Path, _tools: &[PathBuf]) -> Result<(PathBuf, Vec<std::ffi::OsString>), String> {
    Ok((PathBuf::from("/usr/bin/sandbox-exec"), vec!["-p".into(), profile(root, work, home).into()]))
}

#[cfg(target_os = "macos")]
fn quote(p: &Path) -> String {
    let s = p.to_string_lossy();
    format!("\"{}\"", s.replace('\\', "\\\\").replace('"', "\\\""))
}

#[cfg(target_os = "macos")]
fn regex_escape(p: &Path) -> String {
    let mut out = String::new();
    for ch in p.to_string_lossy().chars() {
        if "\\.^$|?*+()[]{}\"#".contains(ch) {
            out.push('\\');
        }
        out.push(ch);
    }
    out
}

#[cfg(target_os = "macos")]
pub fn profile(root: &Path, work: &Path, home: &Path) -> String {
    let tag = "(with message \"harness-repl\")";
    let r = quote(root);
    format!(
        "(version 1)
(allow default)
(deny file-write* {tag})
(allow file-write*
  (subpath {r})
  (subpath {w})
  (literal \"/dev/null\") (literal \"/dev/zero\") (literal \"/dev/tty\") (literal \"/dev/dtracehelper\")
  (regex #\"^/dev/fd/\") (regex #\"^/dev/ttys[0-9]+$\")
  (regex #\"^/private/var/folders/[^/]+/[^/]+/T/xcrun_db\"))
(deny file-write*
  (literal {env}) (regex #\"^{re}/\\.env\\.[^/]*$\") (literal {secrets}) {tag})
(deny file-read* file-write*
  (subpath {ssh}) (subpath {aws}) (subpath {gnupg}) (literal {netrc}) {tag})
",
        w = quote(work),
        env = quote(&root.join(".env")),
        re = regex_escape(root),
        secrets = quote(&root.join("secrets.json")),
        ssh = quote(&home.join(".ssh")),
        aws = quote(&home.join(".aws")),
        gnupg = quote(&home.join(".gnupg")),
        netrc = quote(&home.join(".netrc")),
    )
}

// ---------------------------------------------------------------- Linux

#[cfg(target_os = "linux")]
fn wrapper(root: &Path, work: &Path, home: &Path, tools: &[PathBuf]) -> Result<(PathBuf, Vec<std::ffi::OsString>), String> {
    let bwrap = std::env::var_os("PATH")
        .into_iter()
        .flat_map(|p| std::env::split_paths(&p).collect::<Vec<_>>())
        .map(|d| d.join("bwrap"))
        .find(|p| p.is_file())
        .ok_or_else(|| {
            "bubblewrap (bwrap) is not installed; the REPL needs it to confine the programs it starts. \
             Install the bubblewrap package, or set REPL_NO_SANDBOX=1 to run without it"
                .to_string()
        })?;
    // bubblewrap 0.8.0 and later can stop a program inside from creating a
    // nested user namespace, from which it could lift the read-only mounts
    // and reach ~/.ssh or .env again. An older bwrap still confines, with
    // that hole, and says so.
    let help = std::process::Command::new(&bwrap).arg("--help").output().map_err(|e| format!("{}: {e}", bwrap.display()))?;
    let can_disable_userns = String::from_utf8_lossy(&help.stdout).contains("--disable-userns");
    if !can_disable_userns {
        eprintln!(
            "harness-repl: this bubblewrap is older than 0.8.0 and cannot stop programs from creating a nested \
             user namespace, from which they could undo the sandbox's read-only mounts"
        );
    }
    let args = bwrap_args(root, work, home, tools, can_disable_userns);
    probe(&bwrap, &args)?;
    Ok((bwrap, args))
}

/// Starts the server inside the sandbox once, to a flag that makes it exit at
/// once, so a bubblewrap that cannot build the sandbox is reported with the
/// cure instead of with bubblewrap's own one-line error.
#[cfg(target_os = "linux")]
fn probe(bwrap: &Path, args: &[std::ffi::OsString]) -> Result<(), String> {
    let exe = std::env::current_exe().map_err(|e| format!("own path: {e}"))?;
    let out = std::process::Command::new(bwrap)
        .args(args)
        .arg(&exe)
        .env("HARNESS_REPL_PROBE", "1")
        .stdin(std::process::Stdio::null())
        .output()
        .map_err(|e| format!("{}: {e}", bwrap.display()))?;
    if out.status.success() {
        return Ok(());
    }
    Err(format!(
        "bubblewrap could not set up the sandbox: {}. On Ubuntu 24.04 and later AppArmor stops it from creating \
         a user namespace; allow that for bwrap alone with an AppArmor profile (see the REPL's README), or set \
         REPL_NO_SANDBOX=1 to run without the sandbox",
        String::from_utf8_lossy(&out.stderr).trim()
    ))
}

/// The whole filesystem read-only, a private /tmp, the server's and tsc's
/// folders read-only again on top of it, and the project and the work folder
/// writable. Later mounts cover earlier ones.
#[cfg(target_os = "linux")]
pub fn bwrap_args(root: &Path, work: &Path, home: &Path, tools: &[PathBuf], disable_userns: bool) -> Vec<std::ffi::OsString> {
    let mut a: Vec<std::ffi::OsString> = Vec::new();
    let mut push = |items: &[&std::ffi::OsStr]| a.extend(items.iter().map(|s| s.to_os_string()));
    let s = |x: &str| std::ffi::OsString::from(x);
    for flag in ["--die-with-parent", "--new-session", "--unshare-all", "--unshare-user", "--share-net"] {
        push(&[&s(flag)]);
    }
    if disable_userns {
        push(&[&s("--disable-userns")]);
    }
    push(&[&s("--ro-bind"), &s("/"), &s("/")]);
    push(&[&s("--dev"), &s("/dev")]);
    push(&[&s("--proc"), &s("/proc")]);
    push(&[&s("--tmpfs"), &s("/tmp")]);
    for t in tools {
        push(&[&s("--ro-bind"), t.as_os_str(), t.as_os_str()]);
    }
    push(&[&s("--bind"), root.as_os_str(), root.as_os_str()]);
    push(&[&s("--bind"), work.as_os_str(), work.as_os_str()]);
    // Files in the project that may hold credentials stay read-only. Only
    // files present at start are covered: a mount needs an existing path.
    if let Ok(rd) = std::fs::read_dir(root) {
        for e in rd.flatten() {
            let name = e.file_name().to_string_lossy().to_string();
            if name == ".env" || name.starts_with(".env.") || name == "secrets.json" {
                let p = e.path();
                push(&[&s("--ro-bind"), p.as_os_str(), p.as_os_str()]);
            }
        }
    }
    for dir in [".ssh", ".aws", ".gnupg"] {
        let p = home.join(dir);
        if p.is_dir() {
            push(&[&s("--tmpfs"), p.as_os_str()]);
        }
    }
    let netrc = home.join(".netrc");
    if netrc.is_file() {
        push(&[&s("--ro-bind"), &s("/dev/null"), netrc.as_os_str()]);
    }
    a.push("--".into());
    a
}
