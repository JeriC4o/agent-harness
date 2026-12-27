use std::path::{Path, PathBuf};

use super::branch::{NO_DEFAULT, Protected, branch_of};
use super::words::{Item, parse_args};
use super::{Cand, HOOKS_MOVED, Runner, hooks_moved, option_list};

const UNNAMED: &str = "such a push updates what git's settings or the local branches decide, and it is made only \
with the person's permission, in every permission mode, auto mode included: ask the person and make a permitted one \
outside the REPL, or name each branch and tag it updates as <source>:<destination>";

// Where git prints no option list of its own.
const PUSH_FALLBACK: &str = "--repo= --all --branches --mirror --delete --tags --recurse-submodules= \
--no-recurse-submodules --receive-pack= --exec= --push-option= --no-verify --verify --follow-tags --no-follow-tags \
--dry-run";

const PUSH_SHORT: &[(char, &str)] = &[('o', "push-option"), ('d', "delete"), ('n', "dry-run")];

fn config_true(r: &Runner, key: &str) -> Option<bool> {
    r.out(&["config", "--type=bool", "--get", key]).map(|v| v == "true")
}

pub(super) fn judge_push(c: &Cand, r: &Runner, judged: &Path, args: &[String], note: &mut Option<String>) -> Option<String> {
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
