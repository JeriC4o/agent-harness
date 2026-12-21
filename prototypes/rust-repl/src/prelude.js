// Conveniences over the native functions. Every rule that matters (which
// programs may start, which paths may be read or written) is enforced in Rust,
// so nothing a script changes here can switch a rule off.
(function (n) {
  const SHELL_META = /[|;&<>`]/;
  const EXPANSION = /\$[A-Za-z_{(]/;

  function toArgv(parts, values) {
    const argv = [];
    let cur = "";
    let inArg = false;
    let quote = null;
    const flush = () => {
      if (inArg) argv.push(cur);
      cur = "";
      inArg = false;
    };
    for (let i = 0; i < parts.length; i++) {
      const part = parts[i];
      if (!quote) {
        const outside = part.replace(/'[^']*'|"(?:\\.|[^"\\])*"/g, "");
        if (SHELL_META.test(outside)) {
          throw new Error(
            "not a shell: pipes, redirects, ';' and '&' are not available in $`…`. " +
              "Run one program per $`…` and combine the results in TypeScript.",
          );
        }
        if (EXPANSION.test(outside)) {
          throw new Error("not a shell: no $VAR or $(…) expansion. Use env('NAME') or ${…} in the template.");
        }
      }
      for (let k = 0; k < part.length; k++) {
        const ch = part[k];
        if (quote) {
          if (ch === quote) quote = null;
          else if (quote === '"' && ch === "\\" && k + 1 < part.length) cur += part[++k];
          else cur += ch;
        } else if (ch === "'" || ch === '"') {
          quote = ch;
          inArg = true;
        } else if (/\s/.test(ch)) {
          flush();
        } else {
          cur += ch;
          inArg = true;
        }
      }
      if (i < values.length) {
        const v = values[i];
        if (Array.isArray(v) && !quote && !inArg) {
          for (const x of v) argv.push(String(x));
        } else {
          cur += Array.isArray(v) ? v.join(" ") : String(v);
          inArg = true;
        }
      }
    }
    if (quote) throw new Error("unclosed " + quote + " in $`…`");
    flush();
    if (argv.length === 0) throw new Error("empty command");
    return argv;
  }

  class Cmd {
    constructor(argv) {
      this._argv = argv;
      this._check = true;
    }
    nothrow() { this._check = false; return this; }
    quiet() { return this; }
    stdin(text) { this._stdin = String(text); return this; }
    cwd(dir) { this._dir = String(dir); return this; }
    _run() {
      if (!this._p) {
        try {
          this._p = Promise.resolve(n.spawn(this._argv, this._dir ?? null, this._stdin ?? null, this._check));
        } catch (e) {
          this._p = Promise.reject(e);
        }
      }
      return this._p;
    }
    then(ok, bad) { return this._run().then(ok, bad); }
    catch(bad) { return this._run().catch(bad); }
    text() { return this._run().then((r) => r.stdout); }
    lines() { return this.text().then((t) => t.split("\n").filter((l) => l !== "")); }
    json() { return this.text().then((t) => JSON.parse(t)); }
  }

  const show = (v) =>
    typeof v === "string" ? v : typeof v === "object" && v !== null ? (JSON.stringify(v, null, 2) ?? String(v)) : String(v);
  const log = (...args) => n.log(args.map(show).join(" "));

  function grep(pattern, opts) {
    const o = opts || {};
    const re = typeof pattern === "string" ? new RegExp(pattern) : pattern;
    const max = o.max ?? 500;
    const hits = [];
    for (const f of n.files()) {
      if (o.glob && !n.globMatch(o.glob, f)) continue;
      const text = n.readForGrep(f);
      if (text === null) continue;
      const lines = text.split("\n");
      for (let i = 0; i < lines.length; i++) {
        re.lastIndex = 0;
        if (re.test(lines[i])) {
          hits.push({ file: f, line: i + 1, text: lines[i].slice(0, 300) });
          if (hits.length >= max) return hits;
        }
      }
    }
    return hits;
  }

  const api = {
    $: (parts, ...values) => new Cmd(toArgv(parts, values)),
    run: (argv) => {
      if (!Array.isArray(argv) || argv.length === 0) throw new Error("run(argv) takes a non-empty array");
      return new Cmd(argv.map(String));
    },
    read: (p) => n.read(String(p)),
    write: (p, t) => n.write(String(p), String(t)),
    edit: (p, a, b) => n.edit(String(p), String(a), String(b)),
    exists: (p) => n.exists(String(p)),
    glob: (p) => n.glob(String(p)),
    files: () => n.files(),
    grep,
    log,
    cd: (d) => n.cd(String(d)),
    pwd: () => n.pwd(),
    env: (k) => n.env(String(k)) ?? undefined,
    sleep: (ms) => { n.sleep(Number(ms)); return Promise.resolve(); },
    console: { log, error: log, warn: log },
  };
  for (const [k, v] of Object.entries(api)) globalThis[k] = v;
  Object.defineProperty(globalThis, "__show", { value: show, enumerable: false });
})(__native);
delete globalThis.__native;
