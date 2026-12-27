#!/usr/bin/env python3
"""Check the plugin's two ways into the REPL server the way Claude Code uses
them: launch.sh as the server's command and `launch.sh --prepare` as the
session-start script, started together, against a local release server whose
failures are planted.

    python3 prepare_test.py dist/harness-repl-0.3.0-linux-x64.tar.gz [--sandbox SANDBOX]

--sandbox says what this machine's sandbox is expected to be:

  ready      (default) the sandbox runs. Checks the first session, a session
             with the build already here, a failed download, a wrong SHA-256,
             a download slower than the server may wait, and a pin with no
             SHA-256; prints the time the session-start script takes.
  no-bwrap   Linux without bubblewrap.
  apparmor   Linux whose AppArmor stops bubblewrap (Ubuntu 24.04 and later).
  old-bwrap  Linux with a bubblewrap older than 0.8.0.

In the last three the session-start script must name the cause and the cure,
and the server must start anyway. Exits 0 when all pass, 1 when one fails.
"""

import argparse
import hashlib
import http.server
import json
import os
import pathlib
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import threading
import time

HERE = pathlib.Path(__file__).resolve().parent
INIT = {"jsonrpc": "2.0", "id": 1, "method": "initialize",
        "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "prepare_test", "version": "0"}}}
LIST = {"jsonrpc": "2.0", "id": 2, "method": "tools/list"}
INITIALIZED = {"jsonrpc": "2.0", "method": "notifications/initialized"}


class Release:
    """A local release server. `mode` plants the failure: ok, missing (404),
    corrupt (other bytes), slow-first (the first request waits `delay` s)."""

    def __init__(self, archive: pathlib.Path):
        self.archive = archive
        self.mode = "ok"
        self.delay = 0.0
        self.requests = 0
        release = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                release.requests += 1
                first = release.requests == 1
                if self.path != f"/rel/{release.archive.name}" or release.mode == "missing":
                    self.send_error(404)
                    return
                if release.mode == "slow-first" and first:
                    time.sleep(release.delay)
                body = release.archive.read_bytes()
                if release.mode == "corrupt":
                    body = body[:-1] + bytes([body[-1] ^ 1])
                self.send_response(200)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                try:
                    self.wfile.write(body)
                except (BrokenPipeError, ConnectionResetError):
                    pass

            def log_message(self, *args):
                pass

        self.httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()
        self.url = f"http://127.0.0.1:{self.httpd.server_address[1]}/rel"

    def reset(self, mode: str = "ok", delay: float = 0.0):
        self.mode, self.delay, self.requests = mode, delay, 0


class Plugin:
    """A copy of launch.sh with a release.pin for the archive under test, and
    a plugin data folder, as Claude Code gives them."""

    def __init__(self, tmp: pathlib.Path, archive: pathlib.Path, release: Release):
        m = re.fullmatch(r"harness-repl-(.+)-(darwin|linux)-(arm64|x64)\.tar\.gz", archive.name)
        if not m:
            raise SystemExit(f"prepare_test: {archive.name} is not a harness-repl archive")
        self.version, self.key = m[1], f"{m[2]}_{m[3]}".upper()
        self.name = archive.name.removesuffix(".tar.gz")
        self.sum = hashlib.sha256(archive.read_bytes()).hexdigest()
        self.root = tmp / "plugin"
        self.root.mkdir()
        shutil.copy2(HERE.parent / "launch.sh", self.root / "launch.sh")
        self.release = release
        self.pin(self.sum)
        self.project = tmp / "project"
        self.project.mkdir()
        subprocess.run(["git", "init", "-q", "-b", "task"], cwd=self.project, check=True)
        self.home = tmp / "home"
        self.home.mkdir()
        self.tmp = tmp
        self.sessions = 0
        self.data = tmp / "data-0"

    def pin(self, digest: str):
        (self.root / "release.pin").write_text(
            f"REPL_VERSION={self.version}\nREPL_RELEASE_URL={self.release.url}\nREPL_SHA256_{self.key}={digest}\n")

    def fresh_data(self):
        self.sessions += 1
        self.data = self.tmp / f"data-{self.sessions}"

    def env(self, extra: dict | None = None) -> dict:
        env = {k: v for k, v in os.environ.items() if not k.startswith(("REPL_", "CLAUDE_", "HARNESS_REPL_"))}
        env.update(CLAUDE_PLUGIN_DATA=str(self.data), CLAUDE_PROJECT_DIR=str(self.project), HOME=str(self.home))
        env.update(extra or {})
        return env

    def prepare(self, extra: dict | None = None) -> tuple[int, str, float]:
        t0 = time.monotonic()
        p = subprocess.run(["sh", str(self.root / "launch.sh"), "--prepare"], capture_output=True, text=True,
                           env=self.env(extra), timeout=120)
        return p.returncode, p.stdout.strip(), time.monotonic() - t0

    def serve(self, extra: dict | None = None) -> "Server":
        return Server(self, extra)

    def session(self, serve_extra: dict | None = None) -> tuple["Served", tuple[int, str, float]]:
        """Both starts as Claude Code makes them: the server first, the
        session-start script a moment later, running together."""
        server = self.serve(serve_extra)
        time.sleep(0.3)
        prepared = self.prepare()
        return server.result(), prepared


class Served:
    def __init__(self, init: dict, tools: list, stderr: str):
        self.init, self.tools, self.stderr = init, tools, stderr
        self.instructions = init.get("instructions", "")
        self.names = [t["name"] for t in tools]


class Server:
    def __init__(self, plugin: Plugin, extra: dict | None):
        self.proc = subprocess.Popen(["sh", str(plugin.root / "launch.sh")], stdin=subprocess.PIPE,
                                     stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=plugin.env(extra))
        self.out: tuple[str, str] | None = None
        lines = "".join(json.dumps(m) + "\n" for m in (INIT, INITIALIZED, LIST))
        self.thread = threading.Thread(target=self._talk, args=(lines,), daemon=True)
        self.thread.start()

    def _talk(self, lines: str):
        self.out = self.proc.communicate(lines, timeout=120)

    def result(self) -> Served:
        self.thread.join(130)
        if self.out is None:
            self.proc.kill()
            raise RuntimeError("the server did not answer within 120 s")
        stdout, stderr = self.out
        answers = {}
        for line in stdout.splitlines():
            m = json.loads(line)
            answers[m.get("id")] = m
        if 1 not in answers or 2 not in answers:
            raise RuntimeError(f"the server did not answer initialize and tools/list; stderr: {stderr.strip()[:300]}")
        return Served(answers[1]["result"], answers[2]["result"]["tools"], stderr)


def message(stdout: str) -> tuple[str, str]:
    """The session-start script's message for the person and for the model."""
    if not stdout:
        return "", ""
    out = json.loads(stdout)
    return out.get("systemMessage", ""), out.get("hookSpecificOutput", {}).get("additionalContext", "")


def leftovers(plugin: Plugin) -> list[str]:
    cache = plugin.data / "repl"
    if not cache.is_dir():
        return []
    return sorted(p.name for p in cache.iterdir() if p.name.startswith((".lock-", ".download.")))


def ready_cases(plugin: Plugin, release: Release, check) -> None:
    # 1. The first session on this machine: one download, which both starts use.
    release.reset("slow-first", 1.0)
    served, (rc, out, _) = plugin.session()
    check("the first session downloads the build once, for the server and the session-start script together",
          release.requests == 1 and "run" in served.names and rc == 0 and out == "",
          f"requests={release.requests} tools={served.names} rc={rc} out={out[:300]!r} stderr={served.stderr[:300]!r}")
    check("no lock or partial download is left behind", not leftovers(plugin), str(leftovers(plugin)))

    # 2. A later session: the build is here, nothing is downloaded, nothing shown.
    release.reset("missing")
    served, (rc, out, _) = plugin.session()
    check("a later session makes no request and shows nothing",
          release.requests == 0 and "run" in served.names and rc == 0 and out == "",
          f"requests={release.requests} tools={served.names} rc={rc} out={out[:300]!r}")
    times = []
    for _ in range(5):
        rc, out, took = plugin.prepare()
        times.append(took)
    print(f"info the session-start script takes {statistics.median(times) * 1000:.0f} ms with all in place "
          f"(median of 5: {', '.join(f'{t * 1000:.0f}' for t in times)} ms)")

    # 3. The download fails: the server still starts, with no tools and the
    #    reason; the person and the model are told; the next session tries again.
    plugin.fresh_data()
    release.reset("missing")
    served, (rc, out, _) = plugin.session()
    person, model = message(out)
    url = f"{release.url}/{plugin.name}.tar.gz"
    check("a failed download still starts the server, with no tools and the reason for the model",
          served.names == [] and url in served.instructions and "404" in served.instructions,
          f"tools={served.names} instructions={served.instructions[:300]!r}")
    check("a failed download is shown to the person with the URL and the reason",
          rc == 0 and url in person and "404" in person and "next session tries again" in person,
          f"rc={rc} person={person[:400]!r}")
    check("a failed download is told to the model", "not available in this session" in model and url in model,
          f"model={model[:300]!r}")
    time.sleep(3)  # sessions are seconds apart, not less
    release.reset("ok")
    served, (rc, out, _) = plugin.session()
    check("the next session tries again and gets the REPL", "run" in served.names and rc == 0 and out == "",
          f"tools={served.names} rc={rc} out={out[:300]!r}")

    # 4. A download that is not the pinned build is refused and not kept.
    plugin.fresh_data()
    release.reset("corrupt")
    rc, out, _ = plugin.prepare()
    person, _ = message(out)
    kept = (plugin.data / "repl" / plugin.name).exists()
    check("a download with another SHA-256 is refused, named and not kept",
          "SHA-256" in person and plugin.sum in person and not kept, f"kept={kept} person={person[:400]!r}")

    # 5. A download slower than the server may wait: the server starts without
    #    the REPL, the session-start script finishes the download and says to
    #    reconnect the server.
    plugin.fresh_data()
    release.reset("slow-first", 8.0)
    served, (rc, out, _) = plugin.session({"REPL_SERVE_DOWNLOAD_LIMIT": "1"})
    person, model = message(out)
    built = (plugin.data / "repl" / plugin.name / "harness-repl").is_file()
    check("a download slower than the server may wait leaves the server up without tools",
          served.names == [] and "could not download" in served.instructions,
          f"tools={served.names} instructions={served.instructions[:300]!r}")
    check("the session-start script then finishes the download and says to reconnect from /mcp",
          built and "/mcp" in person and "/mcp" in model, f"built={built} person={person[:400]!r} model={model[:200]!r}")

    # 6. A pin with no SHA-256 for this platform downloads nothing.
    plugin.fresh_data()
    release.reset("ok")
    plugin.pin("")
    rc, out, _ = plugin.prepare()
    plugin.pin(plugin.sum)
    person, _ = message(out)
    check("a pin with no SHA-256 for this platform is named and nothing is downloaded",
          "pins no SHA-256" in person and release.requests == 0, f"requests={release.requests} person={person[:300]!r}")


SANDBOX_CASES = {
    "no-bwrap": (["bubblewrap (bwrap) is not installed", "apt install bubblewrap"], False),
    "apparmor": (["AppArmor", "apparmor-bwrap.sh", "sudo sh"], False),
    "old-bwrap": (["older than 0.8.0", "Install bubblewrap 0.8.0 or later"], True),
}


def sandbox_case(plugin: Plugin, release: Release, which: str, check) -> None:
    words, runs = SANDBOX_CASES[which]
    release.reset("ok")
    served, (rc, out, _) = plugin.session()
    person, model = message(out)
    check(f"[{which}] the session-start script names the cause and the cure to the person",
          rc == 0 and all(w in person for w in words), f"rc={rc} person={person[:500]!r}")
    if runs:
        check(f"[{which}] the REPL still runs, and the model is not told it is missing",
              "run" in served.names and model == "", f"tools={served.names} model={model[:200]!r}")
    else:
        check(f"[{which}] the model is told the REPL is not available, with the cause",
              "not available in this session" in model and words[0] in model, f"model={model[:300]!r}")
        check(f"[{which}] the server still starts, with no tools and the cause",
              served.names == [] and words[0] in served.instructions,
              f"tools={served.names} instructions={served.instructions[:300]!r}")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("archive")
    ap.add_argument("--sandbox", default="ready", choices=["ready", *SANDBOX_CASES])
    a = ap.parse_args()
    archive = pathlib.Path(a.archive).resolve()

    failures = []

    def check(name: str, ok: bool, detail: str = "") -> None:
        print(f"{'ok  ' if ok else 'FAIL'} {name}" + ("" if ok else f": {detail}"), flush=True)
        if not ok:
            failures.append(name)

    release = Release(archive)
    with tempfile.TemporaryDirectory() as tmp_s:
        plugin = Plugin(pathlib.Path(tmp_s).resolve(), archive, release)
        try:
            if a.sandbox == "ready":
                ready_cases(plugin, release, check)
            else:
                sandbox_case(plugin, release, a.sandbox, check)
        except RuntimeError as e:
            check("the run finished", False, str(e))
    release.httpd.shutdown()
    print(f"{'passed' if not failures else 'FAILED'}: {len(failures)} failed")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
