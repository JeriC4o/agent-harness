use std::ffi::OsStr;
use std::path::{Path, PathBuf};

use super::{Env, normalize, program_name};

#[derive(Clone, Copy, PartialEq)]
pub(super) enum Arg {
    No,
    Required,
    Optional,
}

pub(super) struct Spec {
    pub(super) name: String,
    pub(super) arg: Arg,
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
pub(super) fn split_words(s: &str, env_escapes: bool) -> Vec<String> {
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
pub(super) fn split_strings(argv: &[String]) -> Vec<String> {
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
pub(super) fn surroundings(before: &[String], dir: &Path, env: &Env) -> (PathBuf, Env) {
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

pub(super) enum Item {
    Opt(String, Option<String>),
    Word(String),
}

/// A subcommand's arguments as git's option parser reads them. `short_value`
/// letters take the rest of their cluster or the next word; `short_attached`
/// ones take only the rest of their cluster.
pub(super) fn parse_args(args: &[String], specs: &[Spec], short_value: &str, short_attached: &str, short: &[(char, &str)]) -> Vec<Item> {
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
