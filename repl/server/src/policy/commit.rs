use std::path::Path;

use super::branch::{NO_DEFAULT, Protected, current_branch};
use super::words::{Item, parse_args};
use super::{Cand, HOOKS_MOVED, Runner, hooks_moved, option_list};

// Where git prints no option list of its own.
const COMMIT_FALLBACK: &str = "--file= --message= --reedit-message= --reuse-message= --fixup= --squash= --trailer= \
--template= --author= --date= --cleanup= --pathspec-from-file= --unified= --inter-hunk-context= --no-verify --verify \
--amend --allow-empty-message --edit --no-edit";

const COMMIT_SHORT: &[(char, &str)] = &[
    ('m', "message"),
    ('F', "file"),
    ('C', "reuse-message"),
    ('c', "reedit-message"),
    ('t', "template"),
    ('n', "no-verify"),
    ('S', "gpg-sign"),
    ('u', "untracked-files"),
];

fn coauthor_line(text: &str) -> bool {
    text.lines().any(|l| {
        let l = l.trim_start();
        l.get(..14).is_some_and(|h| h.eq_ignore_ascii_case("co-authored-by")) && l[14..].trim_start().starts_with(':')
    })
}

fn starts_ci(s: &str, prefix: &str) -> bool {
    s.get(..prefix.len()).is_some_and(|h| h.eq_ignore_ascii_case(prefix))
}

/// The text git reads from a message file. `/dev/stdin` and its other names,
/// and `-` for `-F` only, mean the input the REPL passes git: opened here they
/// would read the server's own, the MCP pipe, and never return. A template
/// named `-` is a file of that name, which git reads at the top of the work
/// tree. Any other file is read only when it is a regular one, since a FIFO or
/// a device can block the read for good.
fn message_file(c: &Cand, r: &Runner, judged: &Path, what: &str, f: &str, dash_is_input: bool) -> Result<String, String> {
    if matches!(f, "/dev/stdin" | "/dev/fd/0" | "/proc/self/fd/0") || (dash_is_input && f == "-") {
        return Ok(c.input.unwrap_or_default().to_string());
    }
    let top = if f == "-" { r.out(&["rev-parse", "--show-toplevel"]) } else { None };
    let path = top.map_or_else(|| judged.join(f), |t| Path::new(&t).join(f));
    let regular = std::fs::metadata(&path).is_ok_and(|m| m.is_file());
    let bytes = regular.then(|| std::fs::read(&path).ok()).flatten();
    bytes.map(|b| String::from_utf8_lossy(&b).into_owned()).ok_or_else(|| {
        format!("{what} {f} could not be read as a regular file, so a Co-authored-by trailer in it cannot be ruled out")
    })
}

/// Whether a --trailer value adds a co-author: by its token, or by a
/// configured trailer whose name or key the token starts, as git matches them.
fn coauthor_trailer(r: &Runner, value: &str) -> bool {
    let seps = r.out(&["config", "--get", "trailer.separators"]).unwrap_or_default();
    let cut = value.find(|ch: char| ch == '=' || ch == ':' || seps.contains(ch)).unwrap_or(value.len());
    let token = value[..cut].trim();
    if token.is_empty() {
        return false;
    }
    if token.eq_ignore_ascii_case("co-authored-by") {
        return true;
    }
    let Some(list) = r.out(&["config", "--get-regexp", r"^trailer\..*\.key$"]) else { return false };
    list.lines().any(|line| {
        let Some((var, key)) = line.split_once(' ') else { return false };
        let name = var.strip_prefix("trailer.").and_then(|s| s.strip_suffix(".key")).unwrap_or("");
        let key = key.trim().trim_end_matches(|ch: char| ch == ':' || seps.contains(ch)).trim_end();
        key.eq_ignore_ascii_case("co-authored-by") && (starts_ci(name, token) || starts_ci(key, token))
    })
}

pub(super) fn judge_commit(c: &Cand, r: &Runner, judged: &Path, args: &[String], note: &mut Option<String>) -> Option<String> {
    let specs = option_list(r, "commit", COMMIT_FALLBACK);
    let mut no_verify = false;
    let mut amend = false;
    let mut allow_empty = false;
    let mut messages = Vec::new();
    let mut files = Vec::new();
    let mut reused = Vec::new();
    let mut fixups = Vec::new();
    let mut trailers = Vec::new();
    let mut template = None;
    for item in parse_args(args, &specs, "mFCct", "Su", COMMIT_SHORT) {
        let Item::Opt(name, value) = item else { continue };
        match (name.as_str(), value) {
            ("no-verify", _) => no_verify = true,
            ("amend", _) => amend = true,
            ("allow-empty-message", _) => allow_empty = true,
            ("message", Some(v)) => messages.push(v),
            ("file", Some(v)) => files.push(v),
            ("reuse-message" | "reedit-message", Some(v)) => reused.push(v),
            ("fixup", Some(v)) => {
                if let Some(rev) = v.strip_prefix("amend:").or_else(|| v.strip_prefix("reword:")) {
                    fixups.push(rev.to_string());
                }
            }
            ("trailer", Some(v)) => trailers.push(v),
            ("template", Some(v)) => template = Some(v),
            _ => {}
        }
    }
    let protected = Protected::read(r, c.root);
    if let Some(b) = current_branch(r)
        && protected.has(&b)
    {
        return Some(format!("a commit on the default branch ({b}): create a branch first"));
    }
    if no_verify {
        return Some("a commit with --no-verify or -n skips the repository's own hooks".into());
    }
    if hooks_moved(c, r, judged) {
        return Some(format!("a commit whose {HOOKS_MOVED}"));
    }
    const TRAILER: &str = "a Co-authored-by trailer is not added unless the person asks";
    if messages.iter().any(|m| coauthor_line(m)) || trailers.iter().any(|t| coauthor_trailer(r, t)) {
        return Some(TRAILER.into());
    }
    for f in &files {
        match message_file(c, r, judged, "the message file", f, true) {
            Ok(t) if coauthor_line(&t) => return Some(TRAILER.into()),
            Ok(_) => {}
            Err(why) => return Some(why),
        }
    }
    let own_message = !messages.is_empty() || !files.is_empty() || !reused.is_empty();
    if amend && !own_message {
        reused.push("HEAD".into());
    }
    reused.extend(fixups);
    for rev in &reused {
        match r.out(&["log", "-1", "--format=%B", "--end-of-options", rev]) {
            Some(m) if coauthor_line(&m) => return Some(format!("{TRAILER}: commit {rev}, whose message this commit keeps, carries one")),
            Some(_) => {}
            None => {
                return Some(format!(
                    "the message of commit {rev}, which this commit keeps, could not be read, so a Co-authored-by trailer in it cannot be ruled out"
                ));
            }
        }
    }
    // The one case git commits a template unedited with no editor.
    if allow_empty && messages.is_empty() && files.is_empty() {
        let path = template.or_else(|| r.out(&["config", "--get", "--type=path", "commit.template"]));
        if let Some(p) = path {
            match message_file(c, r, judged, "the template", &p, false) {
                Ok(t) if coauthor_line(&t) => return Some(format!("{TRAILER}: the template {p} carries one")),
                Ok(_) => {}
                Err(why) => return Some(why),
            }
        }
    }
    if protected.unknown {
        *note = Some(NO_DEFAULT.into());
    }
    None
}
