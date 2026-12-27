//! Which programs a script may not start, and why. Judged here, in Rust,
//! before anything starts, so nothing a script does to its own globals can
//! switch it off. Only the command the REPL starts is read: what that program
//! runs from inside itself is not judged.

use std::collections::BTreeMap;
use std::ffi::{OsStr, OsString};
use std::path::{Component, Path, PathBuf};
use std::process::{Command, Stdio};

mod branch;
mod commit;
mod gh;
mod push;
mod words;

use commit::judge_commit;
use gh::judge_gh;
use push::judge_push;
use words::{Arg, Spec, split_strings, split_words, surroundings};

pub type Env = BTreeMap<OsString, OsString>;

pub struct Judgement {
    pub refused: Option<String>,
    pub note: Option<String>,
}

const HOOKS_MOVED: &str = "hooks folder is not the repository's own, so it skips the repository's own hooks";

// git's global options that take the next word as their value. git matches
// them exactly, never by prefix.
const GIT_GLOBAL_VALUE: &[&str] =
    &["-C", "-c", "--git-dir", "--work-tree", "--namespace", "--config-env", "--shallow-file", "--attr-source"];

// Commands older than `--list-cmds`, so every git that answers that lookup has
// them and no alias can shadow them there. A newer one, such as `switch`, is
// looked up, since a git without it runs an alias by its name.
const GIT_BUILTINS: &[&str] = &[
    "add", "am", "apply", "bisect", "blame", "branch", "cat-file", "checkout", "cherry-pick", "clean", "clone",
    "commit", "config", "describe", "diff", "fetch", "for-each-ref", "format-patch", "grep", "help", "init", "log",
    "ls-files", "ls-remote", "ls-tree", "merge", "mv", "notes", "pull", "push", "rebase", "reflog", "remote", "reset",
    "rev-list", "rev-parse", "revert", "rm", "show", "show-ref", "stash", "status", "submodule", "symbolic-ref", "tag",
    "version", "worktree",
];

fn program_name(word: &str) -> &str {
    word.rsplit('/').next().unwrap_or(word)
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

/// Runs a lookup the way the judged command would run: its program, its
/// options before the subcommand, its folder and its environment.
#[derive(Clone)]
struct Runner {
    prog: PathBuf,
    pre: Vec<String>,
    dir: PathBuf,
    env: Env,
}

impl Runner {
    fn out(&self, args: &[&str]) -> Option<String> {
        let out = Command::new(&self.prog)
            .args(&self.pre)
            .args(args)
            .current_dir(&self.dir)
            .env_clear()
            .envs(&self.env)
            .stdin(Stdio::null())
            .stderr(Stdio::null())
            .output()
            .ok()?;
        out.status.success().then(|| String::from_utf8_lossy(&out.stdout).trim_end().to_string())
    }

    fn bare(&self) -> Runner {
        Runner { pre: vec![], ..self.clone() }
    }
}

fn program(word: &str, dir: &Path) -> PathBuf {
    let p = Path::new(word);
    if word.contains('/') && p.is_relative() { dir.join(p) } else { p.to_path_buf() }
}

struct Cand<'a> {
    words: Vec<String>,
    dir: PathBuf,
    env: Env,
    server_env: &'a Env,
    input: Option<&'a str>,
    root: &'a Path,
}

#[derive(Default)]
struct Verdict {
    refused: Option<String>,
    note: Option<String>,
    // Word positions the candidate takes as values of its own global options.
    taken: Vec<usize>,
}

/// Every word naming git or gh starts a command judged on its own, so a
/// launcher in front of it needs no list; the first refusal stops them all.
pub fn deny_reason(argv: &[String], dir: &Path, env: &Env, input: Option<&str>, root: &Path) -> Judgement {
    let words = split_strings(argv);
    let mut taken = vec![false; words.len()];
    let mut note = None;
    for i in 0..words.len() {
        if taken[i] {
            continue;
        }
        let name = program_name(&words[i]);
        if name != "git" && name != "gh" {
            continue;
        }
        let (cdir, cenv) = surroundings(&words[..i], dir, env);
        let c = Cand { words: words[i..].to_vec(), dir: cdir, env: cenv, server_env: env, input, root };
        let v = if name == "git" { judge_git(&c, 0) } else { judge_gh(&c, 0) };
        for k in v.taken {
            if let Some(t) = taken.get_mut(i + k) {
                *t = true;
            }
        }
        if v.refused.is_some() {
            return Judgement { refused: v.refused, note: None };
        }
        note = note.or(v.note);
    }
    Judgement { refused: None, note }
}

enum Word {
    Command,
    Alias(Vec<String>),
    ShellAlias,
    Unknown,
}

fn git_word(r: &Runner, w: &str) -> Word {
    if GIT_BUILTINS.contains(&w) {
        return Word::Command;
    }
    match r.out(&["--list-cmds=main,others"]) {
        // With no list, git's own rule: the first word is the command.
        None => return Word::Command,
        Some(list) if list.lines().any(|l| l == w) => return Word::Command,
        Some(_) => {}
    }
    match r.out(&["config", "--get", &format!("alias.{w}")]) {
        Some(a) if a.starts_with('!') => Word::ShellAlias,
        Some(a) => Word::Alias(split_words(&a, false)),
        None => Word::Unknown,
    }
}

fn autocorrects(r: &Runner) -> Option<String> {
    let v = r.out(&["config", "--get", "help.autocorrect"])?;
    (!["", "0", "false", "no", "off", "never", "show"].contains(&v.to_lowercase().as_str())).then_some(v)
}

fn judge_git(c: &Cand, depth: usize) -> Verdict {
    let w = &c.words;
    let mut v = Verdict::default();
    let mut pre: Vec<String> = Vec::new();
    let mut judged = c.dir.clone();
    let runner = |pre: &[String]| Runner { prog: program(&w[0], &c.dir), pre: pre.to_vec(), dir: c.dir.clone(), env: c.env.clone() };
    let mut k = 1;
    let sub = loop {
        let Some(x) = w.get(k) else { return v };
        if x.starts_with('-') && x != "-" {
            pre.push(x.clone());
            v.taken.push(k);
            if GIT_GLOBAL_VALUE.contains(&x.as_str()) {
                if let Some(val) = w.get(k + 1) {
                    pre.push(val.clone());
                    v.taken.push(k + 1);
                    if x == "-C" && !val.is_empty() {
                        judged = normalize(&judged.join(val));
                    }
                }
                k += 2;
            } else {
                k += 1;
            }
            continue;
        }
        let r = runner(&pre);
        match git_word(&r, x) {
            Word::Command => break k,
            Word::ShellAlias => return v,
            Word::Alias(words) => {
                if depth >= 8 {
                    return v;
                }
                let mut expanded = vec![w[0].clone()];
                expanded.extend(pre.iter().cloned());
                expanded.extend(words);
                expanded.extend(w[k + 1..].iter().cloned());
                let inner = judge_git(&Cand { words: expanded, env: c.env.clone(), dir: c.dir.clone(), ..*c }, depth + 1);
                v.refused = inner.refused;
                v.note = inner.note;
                return v;
            }
            Word::Unknown => {
                if let Some(how) = autocorrects(&r) {
                    v.refused = Some(format!(
                        "`{x}` is not a git command, and with help.autocorrect={how} git runs its own guess for it: spell the command out"
                    ));
                    return v;
                }
                k += 1;
            }
        }
    };
    let r = runner(&pre);
    let args = &w[sub + 1..];
    v.refused = match w[sub].as_str() {
        "commit" => judge_commit(c, &r, &judged, args, &mut v.note),
        "push" => judge_push(c, &r, &judged, args, &mut v.note),
        _ => None,
    };
    v
}

fn option_list(r: &Runner, sub: &str, fallback: &str) -> Vec<Spec> {
    let text = r.out(&[sub, "--git-completion-helper-all"]).filter(|t| t.contains("--")).unwrap_or_else(|| fallback.into());
    text.split_whitespace()
        .filter_map(|t| t.strip_prefix("--"))
        .filter(|t| !t.is_empty())
        .map(|t| match t.strip_suffix('=') {
            Some(n) => Spec { name: n.into(), arg: Arg::Required },
            None => Spec { name: t.into(), arg: Arg::No },
        })
        .collect()
}

/// Whether the hooks folder this command gives git differs from the one git
/// reads for the repository with only the words and variables that name it.
fn hooks_moved(c: &Cand, r: &Runner, judged: &Path) -> bool {
    let Some(mine) = r.out(&["rev-parse", "--git-path", "hooks"]) else { return false };
    let mut pre = Vec::new();
    let mut i = 0;
    while i < r.pre.len() {
        let p = r.pre[i].as_str();
        if ["-C", "--git-dir", "--work-tree"].contains(&p) {
            pre.extend(r.pre[i..(i + 2).min(r.pre.len())].iter().cloned());
            i += 2;
            continue;
        }
        if p.starts_with("--git-dir=") || p.starts_with("--work-tree=") {
            pre.push(p.to_string());
        }
        i += if GIT_GLOBAL_VALUE.contains(&p) { 2 } else { 1 };
    }
    let mut env = c.server_env.clone();
    for k in ["GIT_DIR", "GIT_WORK_TREE"] {
        env.remove(OsStr::new(k));
        if let Some(v) = c.env.get(OsStr::new(k)) {
            env.insert(k.into(), v.clone());
        }
    }
    let base = Runner { pre, env, ..r.clone() };
    let Some(theirs) = base.out(&["rev-parse", "--git-path", "hooks"]) else { return false };
    normalize(&judged.join(mine)) != normalize(&judged.join(theirs))
}
