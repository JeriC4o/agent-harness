use super::words::split_words;
use super::{Cand, Runner, Verdict, program};

// Aliases cannot shadow these, so a first word among them needs no lookup.
const GH_COMMANDS: &[&str] = &[
    "agent-task", "alias", "api", "attestation", "auth", "browse", "cache", "codespace", "completion", "config",
    "copilot", "extension", "gist", "gpg-key", "help", "issue", "label", "org", "pr", "preview", "project", "release",
    "repo", "ruleset", "run", "search", "secret", "ssh-key", "status", "variable", "workflow",
];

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

pub(super) fn judge_gh(c: &Cand, depth: usize) -> Verdict {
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
