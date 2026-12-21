//! The type check before a cell runs. Each accepted cell is kept as a module
//! that exports its top-level names; a new cell imports the names earlier
//! cells declared, so the check knows their types across calls.

use std::collections::BTreeMap;
use std::fs;
use std::path::PathBuf;
use std::process::Command;

const API: &str = include_str!("api.d.ts");

const TSCONFIG_HEAD: &str = r#"{ "compilerOptions": { "strict": true, "noUncheckedIndexedAccess": true, "noEmit": true,
  "target": "es2023", "module": "esnext", "moduleResolution": "bundler", "moduleDetection": "force",
  "lib": ["es2023"], "types": [], "skipLibCheck": true }, "files": "#;

pub struct Checker {
    tsc: PathBuf,
    dir: PathBuf,
    cells: usize,
    scope: BTreeMap<String, usize>,
}

pub struct Pending {
    index: usize,
    names: Vec<String>,
}

impl Checker {
    pub fn new(tsc: PathBuf, dir: PathBuf) -> std::io::Result<Self> {
        fs::create_dir_all(&dir)?;
        fs::write(dir.join("api.d.ts"), API)?;
        Ok(Self { tsc, dir, cells: 0, scope: BTreeMap::new() })
    }

    pub fn reset(&mut self) {
        for i in 1..=self.cells + 1 {
            let _ = fs::remove_file(self.dir.join(format!("cell_{i}.ts")));
        }
        self.cells = 0;
        self.scope.clear();
    }

    /// Ok(pending) when the cell type-checks; Err(the diagnostics) otherwise.
    pub fn check(&self, src: &str, names: &[String]) -> Result<Pending, String> {
        let index = self.cells + 1;
        // One import line, so a diagnostic's line number moves by exactly one.
        let mut by_cell: BTreeMap<usize, Vec<&str>> = BTreeMap::new();
        for (name, cell) in &self.scope {
            if !names.contains(name) {
                by_cell.entry(*cell).or_default().push(name);
            }
        }
        let imports: Vec<String> = by_cell
            .iter()
            .map(|(c, ns)| format!("import {{ {} }} from \"./cell_{c}\";", ns.join(", ")))
            .collect();
        // The exports go on a line of their own after the code, so no line or
        // column of the code moves except by the one import line above it.
        let exports = if names.is_empty() { String::new() } else { format!("export {{ {} }};", names.join(", ")) };
        let text = format!("{}\n{}\n{}\n", imports.join(" "), src, exports);
        let file = format!("cell_{index}.ts");
        fs::write(self.dir.join(&file), text).map_err(|e| format!("type check could not write its file: {e}"))?;

        let mut files = vec!["\"api.d.ts\"".to_string()];
        files.extend((1..=index).map(|i| format!("\"cell_{i}.ts\"")));
        fs::write(self.dir.join("tsconfig.json"), format!("{TSCONFIG_HEAD}[{}] }}\n", files.join(", ")))
            .map_err(|e| format!("type check could not write its config: {e}"))?;

        let out = Command::new(&self.tsc)
            .args(["-p", "tsconfig.json"])
            .current_dir(&self.dir)
            .output()
            .map_err(|e| format!("type check could not start {}: {e}", self.tsc.display()))?;
        if out.status.success() {
            return Ok(Pending { index, names: names.to_vec() });
        }
        let _ = fs::remove_file(self.dir.join(&file));
        let stdout = String::from_utf8_lossy(&out.stdout);
        let prefix = format!("{file}(");
        let mut lines = Vec::new();
        for l in stdout.lines() {
            if let Some(rest) = l.strip_prefix(&prefix) {
                // "LINE,COL): error TSnnnn: message"
                if let Some((pos, msg)) = rest.split_once("): ") {
                    if let Some((line, col)) = pos.split_once(',') {
                        let line: i64 = line.parse().unwrap_or(0) - 1;
                        lines.push(format!("line {line}, col {col}: {msg}"));
                        continue;
                    }
                }
            }
            if !l.trim().is_empty() {
                lines.push(l.to_string());
            }
        }
        if lines.is_empty() {
            lines.push(format!("tsc exited {:?}: {}", out.status.code(), String::from_utf8_lossy(&out.stderr).trim()));
        }
        Err(format!("type check failed, so the code was not run:\n{}", lines.join("\n")))
    }

    pub fn commit(&mut self, p: Pending) {
        self.cells = p.index;
        for n in p.names {
            self.scope.insert(n, p.index);
        }
    }
}
