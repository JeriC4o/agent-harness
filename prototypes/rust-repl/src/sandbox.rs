//! The OS sandbox, applied by the server to itself so no runtime has to be
//! installed beside it. On macOS the server re-runs itself under
//! `sandbox-exec` with a Seatbelt profile; every program it starts inherits
//! the profile. Writes are confined to the project and the server's own work
//! folder; credential folders cannot be read. Network is NOT limited yet: a
//! list of allowed hosts needs a local proxy, which is a later step.

use std::path::Path;

const MARK: &str = "HARNESS_REPL_SANDBOXED";

fn quote(p: &Path) -> String {
    let s = p.to_string_lossy();
    format!("\"{}\"", s.replace('\\', "\\\\").replace('"', "\\\""))
}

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

/// Re-runs the server under the sandbox and does not return, unless it is
/// already inside one. REPL_NO_SANDBOX=1 (the control run) skips the call.
#[cfg(target_os = "macos")]
pub fn confine(root: &Path, work: &Path, own_work: bool) -> Result<(), String> {
    use std::os::unix::process::CommandExt;
    if std::env::var(MARK).as_deref() == Ok("1") {
        return Ok(());
    }
    let home = std::env::var("HOME").map_err(|_| "HOME is not set".to_string())?;
    let home = std::fs::canonicalize(&home).unwrap_or_else(|_| home.into());
    let exe = std::env::current_exe().map_err(|e| format!("own path: {e}"))?;
    let err = std::process::Command::new("/usr/bin/sandbox-exec")
        .arg("-p")
        .arg(profile(root, work, &home))
        .arg(&exe)
        .args(std::env::args_os().skip(1))
        .env(MARK, "1")
        .env("REPL_ROOT", root)
        .env("REPL_WORK_DIR", work)
        .env("HARNESS_REPL_OWN_WORK", if own_work { "1" } else { "0" })
        .exec();
    Err(format!("could not start under sandbox-exec: {err}"))
}

#[cfg(not(target_os = "macos"))]
pub fn confine(_root: &Path, _work: &Path, _own_work: bool) -> Result<(), String> {
    Err("this build has no OS sandbox for this platform".into())
}
