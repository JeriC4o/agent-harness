//! Which programs a script may not start, and why. Enforced here, in Rust, so
//! nothing a script does to its own globals can switch it off.

use std::path::Path;
use std::process::Command;

fn git_out(cwd: &Path, args: &[&str]) -> Option<String> {
    let out = Command::new("git").args(args).current_dir(cwd).output().ok()?;
    out.status.success().then(|| String::from_utf8_lossy(&out.stdout).trim().to_string())
}

fn default_branches(cwd: &Path) -> Vec<String> {
    let mut names = vec!["main".to_string(), "master".to_string()];
    if let Some(head) = git_out(cwd, &["symbolic-ref", "--short", "refs/remotes/origin/HEAD"]) {
        names.push(head.trim_start_matches("origin/").to_string());
    }
    names
}

const POSTING: &[&str] = &["create", "new", "edit", "comment", "review", "close", "reopen", "merge"];

pub fn deny_reason(argv: &[String], cwd: &Path) -> Option<String> {
    let prog = argv.first().map(String::as_str).unwrap_or("");
    let sub = argv.get(1).map(String::as_str).unwrap_or("");
    if prog == "git" {
        if argv.iter().any(|a| a == "--no-verify") {
            return Some("git --no-verify skips the repository's own checks".into());
        }
        if sub == "push" {
            return Some("a push goes through the Bash tool, where the user is asked first".into());
        }
        if sub == "commit" {
            if let Some(b) = git_out(cwd, &["rev-parse", "--abbrev-ref", "HEAD"]) {
                if default_branches(cwd).contains(&b) {
                    return Some(format!("a commit on the default branch ({b}): create a branch first"));
                }
            }
            if argv[2..].iter().any(|a| a.to_lowercase().contains("co-authored-by")) {
                return Some("a Co-Authored-By trailer is not added unless the user asks".into());
            }
        }
    }
    if prog == "gh" && (sub == "pr" || sub == "issue") && POSTING.contains(&argv.get(2).map(String::as_str).unwrap_or("")) {
        return Some(
            "posting to the review surface or the tracker goes through the Bash tool, where the text is checked first".into(),
        );
    }
    None
}
