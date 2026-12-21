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
    let (program, mut args, warnings) = wrapper(root, work, &home()?, &tools)?;
    for w in warnings {
        eprintln!("harness-repl: {w}");
    }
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

/// Whether the sandbox can be set up here: builds it once around the server's
/// start-up probe. Ok carries warnings about a weaker sandbox; Err the
/// reason it cannot run, with the cure.
#[cfg(unix)]
pub fn readiness(root: &Path, work: &Path, tools: &[PathBuf]) -> Result<Vec<String>, String> {
    let exe = std::env::current_exe().map_err(|e| format!("own path: {e}"))?;
    let mut tools: Vec<PathBuf> = tools.iter().filter_map(|p| p.parent().map(Path::to_path_buf)).collect();
    tools.extend(exe.parent().map(Path::to_path_buf));
    let (_program, _args, warnings) = wrapper(root, work, &home()?, &tools)?;
    #[cfg(target_os = "macos")]
    probe(&_program, &_args).map_err(|e| format!("sandbox-exec could not set up the sandbox: {e}"))?;
    Ok(warnings)
}

#[cfg(not(unix))]
pub fn readiness(_root: &Path, _work: &Path, _tools: &[PathBuf]) -> Result<Vec<String>, String> {
    Err("this build has no OS sandbox for this platform".into())
}

/// Starts the server inside the sandbox once, with a setting that makes it
/// exit at once. Err carries what the sandbox program printed.
#[cfg(unix)]
fn probe(program: &Path, args: &[std::ffi::OsString]) -> Result<(), String> {
    let exe = std::env::current_exe().map_err(|e| format!("own path: {e}"))?;
    let out = std::process::Command::new(program)
        .args(args)
        .arg(&exe)
        .env("HARNESS_REPL_PROBE", "1")
        .stdin(std::process::Stdio::null())
        .output()
        .map_err(|e| format!("{}: {e}", program.display()))?;
    if out.status.success() {
        return Ok(());
    }
    let said = String::from_utf8_lossy(&out.stderr).trim().to_string();
    Err(if said.is_empty() { format!("{} exited with {}", program.display(), out.status) } else { said })
}

#[cfg(not(unix))]
pub fn confine(_root: &Path, _work: &Path, _own_work: bool, _tools: &[PathBuf]) -> Result<(), String> {
    Err("this build has no OS sandbox for this platform".into())
}

// ---------------------------------------------------------------- macOS

type Wrapper = (PathBuf, Vec<std::ffi::OsString>, Vec<String>);

#[cfg(target_os = "macos")]
fn wrapper(root: &Path, work: &Path, home: &Path, _tools: &[PathBuf]) -> Result<Wrapper, String> {
    Ok((PathBuf::from("/usr/bin/sandbox-exec"), vec!["-p".into(), profile(root, work, home).into()], Vec::new()))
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
fn wrapper(root: &Path, work: &Path, home: &Path, tools: &[PathBuf]) -> Result<Wrapper, String> {
    let bwrap = std::env::var_os("PATH")
        .into_iter()
        .flat_map(|p| std::env::split_paths(&p).collect::<Vec<_>>())
        .map(|d| d.join("bwrap"))
        .find(|p| p.is_file())
        .ok_or_else(|| {
            "bubblewrap (bwrap) is not installed, and the REPL needs it to confine the programs it starts. \
             Install the bubblewrap package, for example: sudo apt install bubblewrap"
                .to_string()
        })?;
    // bubblewrap 0.8.0 and later can stop a program inside from creating a
    // nested user namespace, from which it could lift the read-only mounts
    // and reach ~/.ssh or .env again. An older bwrap still confines, with
    // that hole, and says so.
    let help = std::process::Command::new(&bwrap).arg("--help").output().map_err(|e| format!("{}: {e}", bwrap.display()))?;
    let can_disable_userns = String::from_utf8_lossy(&help.stdout).contains("--disable-userns");
    let mut warnings = Vec::new();
    if !can_disable_userns {
        warnings.push(
            "this bubblewrap is older than 0.8.0, so a program the REPL starts can create a nested user namespace \
             and from there undo the sandbox's read-only mounts, reaching ~/.ssh or the project's .env. \
             Install bubblewrap 0.8.0 or later"
                .to_string(),
        );
    }
    let args = bwrap_args(root, work, home, tools, can_disable_userns);
    probe(&bwrap, &args).map_err(|said| refusal(&said))?;
    Ok((bwrap, args, warnings))
}

/// The reason bubblewrap could not build the sandbox, with the cure when the
/// cause is known: on Ubuntu 24.04 and later AppArmor lets no unprivileged
/// program create a user namespace unless a profile allows it.
#[cfg(target_os = "linux")]
fn refusal(said: &str) -> String {
    let restricted = std::fs::read_to_string("/proc/sys/kernel/apparmor_restrict_unprivileged_userns")
        .is_ok_and(|v| v.trim() == "1");
    if !restricted {
        return format!("bubblewrap could not set up the sandbox: {said}");
    }
    let script = std::env::current_exe()
        .ok()
        .and_then(|p| p.parent().map(|d| d.join("apparmor-bwrap.sh")))
        .map(|p| p.display().to_string())
        .unwrap_or_else(|| "apparmor-bwrap.sh".into());
    format!(
        "bubblewrap could not set up the sandbox ({said}), because AppArmor on this machine stops programs from \
         creating user namespaces. Allow it for bubblewrap alone by running: sudo sh {script} \
         (it writes the AppArmor profile /etc/apparmor.d/bwrap and loads it)"
    )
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
