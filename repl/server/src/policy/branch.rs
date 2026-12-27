use std::ffi::OsStr;
use std::path::{Path, PathBuf};

use super::Runner;

pub(super) const NO_DEFAULT: &str = "no default branch is known here, so this commit or push was not checked against one; name \
it on the `Default branch` row of AGENTS.md § VCS, or point origin/HEAD at it with `git remote set-head origin <branch>`";

pub(super) fn branch_of(name: &str) -> &str {
    name.strip_prefix("refs/heads/").or_else(|| name.strip_prefix("heads/")).unwrap_or(name)
}

pub(super) struct Protected {
    names: Vec<String>,
    pub(super) unknown: bool,
}

impl Protected {
    pub(super) fn has(&self, branch: &str) -> bool {
        self.names.iter().any(|n| n == branch_of(branch))
    }

    /// The branches the `Default branch` row names, read where the work tree
    /// git uses has its top and where the checkout holding the repository is,
    /// so the row and the branch come from one repository whichever of the two
    /// a command moves. Without a row it falls back as the plugin's check on
    /// shell commands does.
    pub(super) fn read(r: &Runner, root: &Path) -> Protected {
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

pub(super) fn current_branch(r: &Runner) -> Option<String> {
    let b = match r.out(&["rev-parse", "--abbrev-ref", "HEAD"]) {
        Some(b) if b == "HEAD" => return None,
        Some(b) => b,
        // An unborn branch has no commit for rev-parse to name.
        None => r.out(&["symbolic-ref", "--short", "-q", "HEAD"])?,
    };
    Some(branch_of(&b).to_string())
}
