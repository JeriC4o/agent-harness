//! Which programs a script may not start, and why. Judged here, in Rust,
//! before anything starts, so nothing a script does to its own globals can
//! switch it off. Only the command the REPL starts is read: what that program
//! runs from inside itself is not judged.

use std::collections::BTreeMap;
use std::ffi::{OsStr, OsString};
use std::path::{Component, Path, PathBuf};
use std::process::{Command, Stdio};

pub type Env = BTreeMap<OsString, OsString>;

pub struct Judgement {
    pub refused: Option<String>,
    pub note: Option<String>,
}

const UNNAMED: &str = "such a push updates what git's settings or the local branches decide, and it is made only \
with the person's permission, in every permission mode, auto mode included: ask the person and make a permitted one \
outside the REPL, or name each branch and tag it updates as <source>:<destination>";

const NO_DEFAULT: &str = "no default branch is known here, so this commit or push was not checked against one; name \
it on the `Default branch` row of AGENTS.md § VCS, or point origin/HEAD at it with `git remote set-head origin <branch>`";

const HOOKS_MOVED: &str = "hooks folder is not the repository's own, so it skips the repository's own hooks";

// git's global options that take the next word as their value. git matches
// them exactly, never by prefix.
const GIT_GLOBAL_VALUE: &[&str] =
    &["-C", "-c", "--git-dir", "--work-tree", "--namespace", "--config-env", "--shallow-file", "--attr-source"];

// Builtins only, which no alias can shadow, so finding one needs no lookup.
const GIT_BUILTINS: &[&str] = &[
    "add", "am", "apply", "bisect", "blame", "branch", "cat-file", "checkout", "cherry-pick", "clean", "clone",
    "commit", "config", "describe", "diff", "fetch", "for-each-ref", "format-patch", "grep", "help", "init", "log",
    "ls-files", "ls-remote", "ls-tree", "merge", "mv", "notes", "pull", "push", "rebase", "reflog", "remote", "reset",
    "restore", "rev-list", "rev-parse", "revert", "rm", "show", "show-ref", "stash", "status", "submodule", "switch",
    "symbolic-ref", "tag", "version", "worktree",
];

// Where git prints no option list of its own.
const COMMIT_FALLBACK: &str = "--file= --message= --reedit-message= --reuse-message= --fixup= --squash= --trailer= \
--template= --author= --date= --cleanup= --pathspec-from-file= --unified= --inter-hunk-context= --no-verify --verify \
--amend --allow-empty-message --edit --no-edit";
const PUSH_FALLBACK: &str = "--repo= --all --branches --mirror --delete --tags --recurse-submodules= \
--no-recurse-submodules --receive-pack= --exec= --push-option= --no-verify --verify --follow-tags --no-follow-tags \
--dry-run";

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
const PUSH_SHORT: &[(char, &str)] = &[('o', "push-option"), ('d', "delete"), ('n', "dry-run")];

// Aliases cannot shadow these, so a first word among them needs no lookup.
const GH_COMMANDS: &[&str] = &[
    "agent-task", "alias", "api", "attestation", "auth", "browse", "cache", "co", "codespace", "completion", "config",
    "copilot", "extension", "gist", "gpg-key", "help", "issue", "label", "org", "pr", "preview", "project", "release",
    "repo", "ruleset", "run", "search", "secret", "ssh-key", "status", "variable", "workflow",
];

#[derive(Clone, Copy, PartialEq)]
enum Arg {
    No,
    Required,
    Optional,
}

struct Spec {
    name: String,
    arg: Arg,
}

const ENV_LONG: &[(&str, Arg)] = &[
    ("argv0", Arg::Required),
    ("ignore-environment", Arg::No),
    ("null", Arg::No),
    ("unset", Arg::Required),
    ("chdir", Arg::Required),
    ("split-string", Arg::Required),
    ("block-signal", Arg::Optional),
    ("default-signal", Arg::Optional),
    ("ignore-signal", Arg::Optional),
    ("list-signal-handling", Arg::No),
    ("debug", Arg::No),
    ("help", Arg::No),
    ("version", Arg::No),
];
// GNU's and BSD's env together.
const ENV_SHORT_VALUE: &str = "aCLPSUu";

fn env_specs() -> Vec<Spec> {
    ENV_LONG.iter().map(|(n, a)| Spec { name: (*n).into(), arg: *a }).collect()
}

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

fn split_eq(s: &str) -> (&str, Option<&str>) {
    match s.split_once('=') {
        Some((n, v)) => (n, Some(v)),
        None => (s, None),
    }
}

/// A long option names the option of exactly that name, else every option
/// its name starts: the one where the prefix is unique, several where the
/// program rejects it as ambiguous, so judging it as each refuses more only
/// of commands the program itself refuses.
fn matching<'s>(specs: &'s [Spec], given: &str) -> Vec<&'s Spec> {
    if given.is_empty() {
        return vec![];
    }
    if let Some(s) = specs.iter().find(|s| s.name == given) {
        return vec![s];
    }
    specs.iter().filter(|s| s.name.starts_with(given)).collect()
}

/// Words as a shell or env -S splits them: blanks, quotes, backslashes.
fn split_words(s: &str, env_escapes: bool) -> Vec<String> {
    let mut out = Vec::new();
    let mut cur = String::new();
    let mut open = false;
    let mut quote: Option<char> = None;
    let mut it = s.chars();
    while let Some(c) = it.next() {
        match quote {
            Some('\'') => {
                if c == '\'' {
                    quote = None;
                } else {
                    cur.push(c);
                }
            }
            Some(_) => match c {
                '"' => quote = None,
                '\\' => {
                    if let Some(n) = it.next() {
                        cur.push(n);
                    }
                }
                _ => cur.push(c),
            },
            None => match c {
                '\'' | '"' => {
                    quote = Some(c);
                    open = true;
                }
                '\\' => {
                    if let Some(n) = it.next() {
                        cur.push(if env_escapes && n == '_' { ' ' } else { n });
                        open = true;
                    }
                }
                c if c.is_whitespace() => {
                    if open {
                        out.push(std::mem::take(&mut cur));
                        open = false;
                    }
                }
                _ => {
                    cur.push(c);
                    open = true;
                }
            },
        }
    }
    if open {
        out.push(cur);
    }
    out
}

/// Replaces each env -S / --split-string value with the words it splits into,
/// as env itself does before it reads them.
fn split_strings(argv: &[String]) -> Vec<String> {
    let specs = env_specs();
    let mut words = argv.to_vec();
    for _ in 0..8 {
        let next = split_once(&words, &specs);
        if next == words {
            break;
        }
        words = next;
    }
    words
}

fn split_once(words: &[String], specs: &[Spec]) -> Vec<String> {
    let mut out = Vec::new();
    let mut i = 0;
    while i < words.len() {
        let w = &words[i];
        out.push(w.clone());
        i += 1;
        if program_name(w) != "env" {
            continue;
        }
        while i < words.len() {
            let w = &words[i];
            if w == "--" || w == "-" || !w.starts_with('-') {
                break;
            }
            if let Some(long) = w.strip_prefix("--") {
                let (name, val) = split_eq(long);
                let m = matching(specs, name);
                let needs = val.is_none() && m.iter().any(|s| s.arg == Arg::Required);
                if m.iter().any(|s| s.name == "split-string") {
                    let v = match val {
                        Some(v) => v.to_string(),
                        None => {
                            i += 1;
                            words.get(i).cloned().unwrap_or_default()
                        }
                    };
                    out.extend(split_words(&v, true));
                    i += 1;
                    continue;
                }
                out.push(w.clone());
                i += 1;
                if needs && let Some(v) = words.get(i) {
                    out.push(v.clone());
                    i += 1;
                }
                continue;
            }
            let body = &w[1..];
            let Some(pos) = body.find(|c| ENV_SHORT_VALUE.contains(c)) else {
                out.push(w.clone());
                i += 1;
                continue;
            };
            let c = body[pos..].chars().next().unwrap_or('S');
            let rest = &body[pos + c.len_utf8()..];
            if c != 'S' {
                out.push(w.clone());
                i += 1;
                if rest.is_empty() && let Some(v) = words.get(i) {
                    out.push(v.clone());
                    i += 1;
                }
                continue;
            }
            if pos > 0 {
                out.push(format!("-{}", &body[..pos]));
            }
            let v = if rest.is_empty() {
                i += 1;
                words.get(i).cloned().unwrap_or_default()
            } else {
                rest.to_string()
            };
            out.extend(split_words(&v, true));
            i += 1;
        }
    }
    out
}

fn assignment(word: &str) -> Option<(&str, &str)> {
    let (name, value) = word.split_once('=')?;
    let mut chars = name.chars();
    let first = chars.next()?;
    (first.is_ascii_alphabetic() || first == '_')
        .then_some(())
        .filter(|_| chars.all(|c| c.is_ascii_alphanumeric() || c == '_'))
        .map(|_| (name, value))
}

fn apply_env_option(name: &str, val: Option<&str>, dir: &mut PathBuf, env: &mut Env) {
    match (name, val) {
        ("ignore-environment", _) => env.clear(),
        ("unset", Some(v)) => {
            env.remove(OsStr::new(v));
        }
        ("chdir", Some(v)) => *dir = normalize(&dir.join(v)),
        _ => {}
    }
}

/// The folder and environment the program a word starts gets, as the words
/// before it change them: env's -C, -i and -u, and every NAME=value.
fn surroundings(before: &[String], dir: &Path, env: &Env) -> (PathBuf, Env) {
    let specs = env_specs();
    let apply = apply_env_option;
    let mut dir = dir.to_path_buf();
    let mut env = env.clone();
    let mut j = 0;
    while j < before.len() {
        let w = &before[j];
        j += 1;
        if let Some((k, v)) = assignment(w) {
            env.insert(k.into(), v.into());
            continue;
        }
        if program_name(w) != "env" {
            continue;
        }
        while j < before.len() {
            let w = &before[j];
            if w == "--" {
                j += 1;
                break;
            }
            if w == "-" {
                env.clear();
                j += 1;
                continue;
            }
            if !w.starts_with('-') {
                break;
            }
            j += 1;
            if let Some(long) = w.strip_prefix("--") {
                let (name, val) = split_eq(long);
                let m = matching(&specs, name);
                let mut val = val.map(str::to_string);
                if val.is_none() && m.iter().any(|s| s.arg == Arg::Required) {
                    val = before.get(j).cloned();
                    j += 1;
                }
                for s in m {
                    apply(&s.name, val.as_deref(), &mut dir, &mut env);
                }
                continue;
            }
            let body: Vec<char> = w[1..].chars().collect();
            for (ci, c) in body.iter().enumerate() {
                if ENV_SHORT_VALUE.contains(*c) {
                    let rest: String = body[ci + 1..].iter().collect();
                    let val = if rest.is_empty() {
                        j += 1;
                        before.get(j - 1).cloned()
                    } else {
                        Some(rest)
                    };
                    let name = match c {
                        'u' => "unset",
                        'C' => "chdir",
                        _ => "",
                    };
                    apply(name, val.as_deref(), &mut dir, &mut env);
                    break;
                }
                if *c == 'i' {
                    env.clear();
                }
            }
        }
    }
    (dir, env)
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

/// Judges what `argv`, started in `dir` with `env` and given `input`, would
/// do. Every word naming git or gh starts a command judged on its own, so a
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

enum Item {
    Opt(String, Option<String>),
    Word(String),
}

/// A subcommand's arguments as git's option parser reads them. `short_value`
/// letters take the rest of their cluster or the next word; `short_attached`
/// ones take only the rest of their cluster.
fn parse_args(args: &[String], specs: &[Spec], short_value: &str, short_attached: &str, short: &[(char, &str)]) -> Vec<Item> {
    let mut out = Vec::new();
    let mut words_only = false;
    let mut i = 0;
    while i < args.len() {
        let a = &args[i];
        i += 1;
        if words_only || a == "-" || !a.starts_with('-') {
            out.push(Item::Word(a.clone()));
            continue;
        }
        if a == "--" || a == "--end-of-options" {
            words_only = true;
            continue;
        }
        if let Some(long) = a.strip_prefix("--") {
            let (name, val) = split_eq(long);
            let m = matching(specs, name);
            let mut val = val.map(str::to_string);
            if val.is_none() && m.iter().any(|s| s.arg == Arg::Required) {
                val = args.get(i).cloned();
                i += 1;
            }
            for s in m {
                out.push(Item::Opt(s.name.clone(), val.clone()));
            }
            continue;
        }
        let body: Vec<char> = a[1..].chars().collect();
        for (ci, ch) in body.iter().enumerate() {
            let name = short.iter().find(|(c, _)| c == ch).map(|(_, n)| (*n).to_string()).unwrap_or_else(|| ch.to_string());
            if short_value.contains(*ch) || short_attached.contains(*ch) {
                let rest: String = body[ci + 1..].iter().collect();
                let val = if !rest.is_empty() {
                    Some(rest)
                } else if short_value.contains(*ch) {
                    i += 1;
                    args.get(i - 1).cloned()
                } else {
                    None
                };
                out.push(Item::Opt(name, val));
                break;
            }
            out.push(Item::Opt(name, None));
        }
    }
    out
}

fn branch_of(name: &str) -> &str {
    name.strip_prefix("refs/heads/").or_else(|| name.strip_prefix("heads/")).unwrap_or(name)
}

struct Protected {
    names: Vec<String>,
    unknown: bool,
}

impl Protected {
    fn has(&self, branch: &str) -> bool {
        self.names.iter().any(|n| n == branch_of(branch))
    }

    /// The branches the `Default branch` row names, read where the work tree
    /// git uses has its top and where the checkout holding the repository is,
    /// so the row and the branch come from one repository whichever of the two
    /// a command moves. Without a row it falls back as the plugin's check on
    /// shell commands does.
    fn read(r: &Runner, root: &Path) -> Protected {
        let mut places = Vec::new();
        if let Some(top) = r.out(&["rev-parse", "--show-toplevel"]) {
            places.push(PathBuf::from(top));
        }
        if let Some(d) = r.out(&["rev-parse", "--path-format=absolute", "--git-common-dir"]) {
            let d = PathBuf::from(d);
            if d.file_name() == Some(OsStr::new(".git"))
                && let Some(p) = d.parent()
            {
                places.push(p.to_path_buf());
            }
        }
        let mut names: Vec<String> = Vec::new();
        for p in places {
            if let Some(n) = default_row(&p.join("AGENTS.md"))
                && branch_name(r, &n)
                && !names.contains(&n)
            {
                names.push(n);
            }
        }
        if !names.is_empty() || (!root.join("AGENTS.md").is_file() && !root.join("ai-docs").is_dir()) {
            return Protected { names, unknown: false };
        }
        if let Some(h) = r.out(&["symbolic-ref", "--short", "refs/remotes/origin/HEAD"]) {
            let h = h.strip_prefix("origin/").unwrap_or(&h);
            if !h.is_empty() {
                return Protected { names: vec![h.to_string()], unknown: false };
            }
        }
        Protected { names, unknown: true }
    }
}

fn branch_name(r: &Runner, name: &str) -> bool {
    let placeholder = name.len() >= 2 && name.starts_with('%') && name.ends_with('%');
    !name.is_empty()
        && !placeholder
        && !name.starts_with('-')
        && r.bare().out(&["check-ref-format", &format!("refs/heads/{name}")]).is_some()
}

/// A run of three or more backticks or tildes opening a line, and whether
/// nothing but blanks follows it.
fn fence(line: &str) -> Option<(char, usize, bool)> {
    let s = line.trim_start_matches([' ', '\t']);
    let c = s.chars().next().filter(|c| *c == '`' || *c == '~')?;
    let k = s.chars().take_while(|x| *x == c).count();
    (k >= 3).then(|| (c, k, s[k..].trim_matches([' ', '\t']).is_empty()))
}

/// The `Default branch` row of `AGENTS.md` § VCS, read as
/// hooks/lib/default-branch.sh reads it.
fn default_row(agents: &Path) -> Option<String> {
    let bytes = std::fs::read(agents).ok()?;
    let text = String::from_utf8_lossy(&bytes);
    let mut open: Option<(char, usize)> = None;
    let mut in_vcs = false;
    for raw in text.split('\n') {
        let line = raw.strip_suffix('\r').unwrap_or(raw);
        let run = fence(line);
        if let Some((fc, fl)) = open {
            if let Some((c, k, bare)) = run
                && bare
                && c == fc
                && k >= fl
            {
                open = None;
            }
            continue;
        }
        if let Some((c, k, _)) = run {
            open = Some((c, k));
            continue;
        }
        let level = line.strip_prefix("##").or_else(|| line.strip_prefix('#'));
        if let Some(rest) = level
            && rest.starts_with([' ', '\t'])
        {
            in_vcs = line.strip_prefix("##").is_some_and(|r| r.starts_with([' ', '\t']) && r.trim_matches([' ', '\t']) == "VCS");
            continue;
        }
        if !in_vcs {
            continue;
        }
        let Some(rest) = line.trim_start_matches([' ', '\t']).strip_prefix('|') else { continue };
        let Some(rest) = rest.trim_start_matches([' ', '\t']).strip_prefix("Default branch") else { continue };
        let Some(cell) = rest.trim_start_matches([' ', '\t']).strip_prefix('|') else { continue };
        let cell = cell.split('|').next().unwrap_or("");
        let (_, after) = cell.split_once('`')?;
        let (name, _) = after.split_once('`')?;
        return Some(name.to_string());
    }
    None
}

fn current_branch(r: &Runner) -> Option<String> {
    let b = match r.out(&["rev-parse", "--abbrev-ref", "HEAD"]) {
        Some(b) if b == "HEAD" => return None,
        Some(b) => b,
        // An unborn branch has no commit for rev-parse to name.
        None => r.out(&["symbolic-ref", "--short", "-q", "HEAD"])?,
    };
    Some(branch_of(&b).to_string())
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

fn coauthor_line(text: &str) -> bool {
    text.lines().any(|l| {
        let l = l.trim_start();
        l.get(..14).is_some_and(|h| h.eq_ignore_ascii_case("co-authored-by")) && l[14..].trim_start().starts_with(':')
    })
}

fn starts_ci(s: &str, prefix: &str) -> bool {
    s.get(..prefix.len()).is_some_and(|h| h.eq_ignore_ascii_case(prefix))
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

fn judge_commit(c: &Cand, r: &Runner, judged: &Path, args: &[String], note: &mut Option<String>) -> Option<String> {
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
        let text = if f == "-" { c.input.map(str::to_string) } else { std::fs::read_to_string(judged.join(f)).ok() };
        if text.is_some_and(|t| coauthor_line(&t)) {
            return Some(TRAILER.into());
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
        if let Some(p) = path
            && std::fs::read_to_string(judged.join(&p)).is_ok_and(|t| coauthor_line(&t))
        {
            return Some(format!("{TRAILER}: the template {p} carries one"));
        }
    }
    if protected.unknown {
        *note = Some(NO_DEFAULT.into());
    }
    None
}

fn config_true(r: &Runner, key: &str) -> Option<bool> {
    r.out(&["config", "--type=bool", "--get", key]).map(|v| v == "true")
}

fn judge_push(c: &Cand, r: &Runner, judged: &Path, args: &[String], note: &mut Option<String>) -> Option<String> {
    let specs = option_list(r, "push", PUSH_FALLBACK);
    let mut no_verify = false;
    let mut delete = false;
    let mut every: Option<String> = None;
    let mut follow: Option<bool> = None;
    let mut recurse: Option<String> = None;
    let mut words = Vec::new();
    for item in parse_args(args, &specs, "o", "", PUSH_SHORT) {
        match item {
            Item::Word(w) => words.push(w),
            Item::Opt(name, value) => match name.as_str() {
                "no-verify" => no_verify = true,
                "delete" => delete = true,
                "all" | "branches" | "mirror" | "tags" => every = Some(name),
                "follow-tags" => follow = Some(true),
                "no-follow-tags" => follow = Some(false),
                "recurse-submodules" => recurse = Some(value.unwrap_or_default().to_lowercase()),
                "no-recurse-submodules" => recurse = Some("no".into()),
                _ => {}
            },
        }
    }
    let remote = words.first().cloned().unwrap_or_default();
    let mut refspecs = Vec::new();
    let mut i = 1;
    while i < words.len() {
        if words[i] == "tag"
            && let Some(t) = words.get(i + 1)
        {
            refspecs.push(format!("refs/tags/{t}"));
            i += 2;
            continue;
        }
        refspecs.push(words[i].clone());
        i += 1;
    }
    if no_verify {
        return Some("a push with --no-verify skips the repository's own hooks".into());
    }
    if hooks_moved(c, r, judged) {
        return Some(format!("a push whose {HOOKS_MOVED}"));
    }
    let protected = Protected::read(r, c.root);
    for spec in &refspecs {
        let s = spec.strip_prefix('+').unwrap_or(spec);
        let names = match s.split_once(':') {
            _ if delete => vec![s.to_string()],
            Some((_, d)) if !d.is_empty() => vec![d.to_string()],
            _ => {
                let src = s.split_once(':').map_or(s, |(a, _)| a);
                let mut names = Vec::new();
                if !src.is_empty() {
                    names.push(src.to_string());
                    if !src.starts_with('-')
                        && let Some(full) = r.out(&["rev-parse", "--symbolic-full-name", src])
                    {
                        names.push(full);
                    }
                }
                names
            }
        };
        if let Some(n) = names.iter().find(|n| protected.has(n)) {
            return Some(format!(
                "a push to the default branch ({}): push a task branch and open a pull request",
                branch_of(n)
            ));
        }
    }
    if let Some(why) = unnamed(r, &remote, &refspecs, delete, every, follow, recurse) {
        return Some(format!("a push that {why}: {UNNAMED}"));
    }
    if protected.unknown {
        *note = Some(NO_DEFAULT.into());
    }
    None
}

/// Why a push does not name every branch and tag it updates, if it does not.
fn unnamed(
    r: &Runner,
    remote: &str,
    refspecs: &[String],
    delete: bool,
    every: Option<String>,
    follow: Option<bool>,
    recurse: Option<String>,
) -> Option<String> {
    if let Some(flag) = every {
        return Some(format!("takes them from --{flag}"));
    }
    if refspecs.is_empty() {
        return Some("names no branch".into());
    }
    for spec in refspecs {
        let s = spec.strip_prefix('+').unwrap_or(spec);
        if s.contains('*') {
            return Some(format!("gives the pattern {spec}"));
        }
        if s == ":" {
            return Some("gives git's matching form :".into());
        }
        if delete {
            continue;
        }
        let (src, dst) = match s.split_once(':') {
            Some((a, b)) => (a, b),
            None => (s, ""),
        };
        if ["HEAD", "@"].contains(&dst) || (dst.is_empty() && ["HEAD", "@"].contains(&src)) {
            return Some(format!("names the branch checked out only as {}", if dst.is_empty() { src } else { dst }));
        }
        if !dst.is_empty() {
            continue;
        }
        if r.out(&["config", "--get-all", &format!("remote.{remote}.push")]).is_some_and(|v| !v.is_empty()) {
            return Some(format!("leaves the destination of {src} to remote.{remote}.push"));
        }
        let mode = r.out(&["config", "--get", "push.default"]).unwrap_or_default();
        if ["upstream", "tracking"].contains(&mode.as_str())
            && !src.starts_with('-')
            && let Some(full) = r.out(&["rev-parse", "--symbolic-full-name", src])
            && let Some(b) = full.strip_prefix("refs/heads/")
            && r.out(&["config", "--get", &format!("branch.{b}.merge")]).is_some()
        {
            return Some(format!("leaves the destination of {src} to push.default={mode}"));
        }
    }
    let follows = follow.unwrap_or_else(|| config_true(r, "push.followTags").unwrap_or(false));
    if follows {
        return Some("pushes tags it does not name (--follow-tags or push.followTags)".into());
    }
    let top = r.out(&["rev-parse", "--show-toplevel"]).map(PathBuf::from);
    if top.is_some_and(|t| t.join(".gitmodules").exists()) {
        let recursing = |v: &str| ["on-demand", "only"].contains(&v);
        let submodules = match recurse {
            Some(v) => recursing(&v),
            None => match r.out(&["config", "--get", "push.recurseSubmodules"]) {
                Some(v) => recursing(&v.to_lowercase()),
                None => config_true(r, "submodule.recurse").unwrap_or(false),
            },
        };
        if submodules {
            return Some("pushes in submodules it does not name (--recurse-submodules, push.recurseSubmodules or submodule.recurse)".into());
        }
    }
    None
}

fn gh_word(w: &[String], from: usize, taken: &mut Vec<usize>) -> Option<(String, usize)> {
    let mut k = from;
    while let Some(x) = w.get(k) {
        if x == "-R" || x == "--repo" {
            taken.push(k + 1);
            k += 2;
            continue;
        }
        if x.starts_with('-') {
            k += 1;
            continue;
        }
        return Some((x.clone(), k));
    }
    None
}

fn unquote(s: &str) -> &str {
    for q in ['\'', '"'] {
        if s.len() >= 2 && s.starts_with(q) && s.ends_with(q) {
            return &s[1..s.len() - 1];
        }
    }
    s
}

fn judge_gh(c: &Cand, depth: usize) -> Verdict {
    let w = &c.words;
    let mut v = Verdict::default();
    let Some((cmd, k)) = gh_word(w, 1, &mut v.taken) else { return v };
    if cmd == "pr" {
        if let Some((sub, _)) = gh_word(w, k + 1, &mut v.taken)
            && sub == "merge"
        {
            v.refused = Some("merging a pull request is the person's act: ask the person to merge it".into());
        }
        return v;
    }
    if GH_COMMANDS.contains(&cmd.as_str()) || depth >= 8 {
        return v;
    }
    let r = Runner { prog: program(&w[0], &c.dir), pre: vec![], dir: c.dir.clone(), env: c.env.clone() };
    let Some(list) = r.out(&["alias", "list"]) else { return v };
    for line in list.lines() {
        let Some((name, exp)) = line.split_once(':') else { continue };
        if name.trim() != cmd {
            continue;
        }
        let exp = unquote(exp.trim());
        if exp.starts_with('!') {
            return v;
        }
        let mut expanded = vec![w[0].clone()];
        expanded.extend(split_words(exp, false));
        expanded.extend(w[k + 1..].iter().cloned());
        let inner = judge_gh(&Cand { words: expanded, env: c.env.clone(), dir: c.dir.clone(), ..*c }, depth + 1);
        v.refused = inner.refused;
        return v;
    }
    v
}
