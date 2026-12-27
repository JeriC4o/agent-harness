#!/usr/bin/env python3
"""Check the plugin's two ways into the REPL server the way Claude Code uses
them: launch.sh as the server's command and `launch.sh --prepare` as the
session-start script, started together, against a local release server whose
failures are planted.

    python3 prepare_test.py dist/harness-repl-0.4.0-linux-x64.tar.gz [--arch x86_64]

Checks the first session, a session with the build already here, the off
switch with the build missing and with it present, and each way the REPL can be
unavailable: no build for the platform, a pin with no SHA-256, a failed
download, a wrong SHA-256, an archive that does not unpack, an incomplete build
and a download slower than the server may wait. Prints the time the
session-start script takes. Exits 0 when all pass, 1 when one fails.
"""

import argparse
import hashlib
import http.server
import io
import json
import os
import pathlib
import re
import shutil
import statistics
import subprocess
import sys
import tarfile
import tempfile
import threading
import time

HERE = pathlib.Path(__file__).resolve().parent
INIT = {"jsonrpc": "2.0", "id": 1, "method": "initialize",
        "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "prepare_test", "version": "0"}}}
LIST = {"jsonrpc": "2.0", "id": 2, "method": "tools/list"}
INITIALIZED = {"jsonrpc": "2.0", "method": "notifications/initialized"}
SWITCH = "set HARNESS_REPL_OFF to 1 in the env section of Claude Code's settings"


class Release:
    """A local release server. `mode` plants the failure: ok, missing (404),
    corrupt (other bytes), slow-first (the first request waits `delay` s)."""

    def __init__(self, archive: pathlib.Path):
        self.name = archive.name
        self.archive = archive.read_bytes()
        self.reset()
        release = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                release.requests += 1
                first = release.requests == 1
                if self.path != f"/rel/{release.name}" or release.mode == "missing":
                    self.send_error(404)
                    return
                if release.mode == "slow-first" and first:
                    time.sleep(release.delay)
                body = release.body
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

    def reset(self, mode: str = "ok", delay: float = 0.0, body: bytes | None = None):
        self.mode, self.delay, self.requests = mode, delay, 0
        self.body = self.archive if body is None else body


class Plugin:
    """A copy of launch.sh with a release.pin for the archive under test, and
    a plugin data folder, as Claude Code gives them."""

    def __init__(self, tmp: pathlib.Path, archive: pathlib.Path, release: Release, arch: str | None):
        m = re.fullmatch(r"harness-repl-(.+)-(darwin|linux)-(arm64|x64)\.tar\.gz", archive.name)
        if not m:
            raise SystemExit(f"prepare_test: {archive.name} is not a harness-repl archive")
        self.version, self.key = m[1], f"{m[2]}_{m[3]}".upper()
        self.name = archive.name.removesuffix(".tar.gz")
        self.sum = hashlib.sha256(archive.read_bytes()).hexdigest()
        self.shell = (["arch", f"-{arch}"] if arch else []) + ["sh"]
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
        p = subprocess.run([*self.shell, str(self.root / "launch.sh"), "--prepare"], capture_output=True, text=True,
                           env=self.env(extra), timeout=120)
        return p.returncode, p.stdout.strip(), time.monotonic() - t0

    def session(self, serve_extra: dict | None = None, extra: dict | None = None,
                prepare_first: bool = False) -> tuple["Served", tuple[int, str, float]]:
        """Both starts as Claude Code makes them, in either order: one, then
        the other a moment later, running together."""
        if prepare_first:
            first: list = []
            thread = threading.Thread(target=lambda: first.append(self.prepare(extra)), daemon=True)
            thread.start()
            time.sleep(0.3)
            server = Server(self, {**(extra or {}), **(serve_extra or {})})
            thread.join(130)
            if not first:
                raise RuntimeError("the session-start script did not finish within 120 s")
            return server.result(), first[0]
        server = Server(self, {**(extra or {}), **(serve_extra or {})})
        time.sleep(0.3)
        prepared = self.prepare(extra)
        return server.result(), prepared


class Served:
    def __init__(self, init: dict, tools: list, stderr: str):
        self.init, self.tools, self.stderr = init, tools, stderr
        self.instructions = init.get("instructions", "")
        self.names = [t["name"] for t in tools]


class Server:
    def __init__(self, plugin: Plugin, extra: dict | None):
        self.proc = subprocess.Popen([*plugin.shell, str(plugin.root / "launch.sh")], stdin=subprocess.PIPE,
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


def without_tsc(archive: pathlib.Path) -> bytes:
    out = io.BytesIO()
    with tarfile.open(archive) as src, tarfile.open(fileobj=out, mode="w:gz") as dst:
        for member in src.getmembers():
            if member.name.endswith("/tsc"):
                continue
            dst.addfile(member, src.extractfile(member) if member.isfile() else None)
    return out.getvalue()


def off_switch_cases(plugin: Plugin, release: Release, check, built: str) -> None:
    # Missing, so that a launcher that went looking for the build would have something to say.
    release.reset("missing")
    off = {"HARNESS_REPL_OFF": "1"}
    served, (rc, out, _) = plugin.session(extra=off)
    check(f"off switch, build {built}: the server connects with no tools and no instructions",
          served.names == [] and "instructions" not in served.init,
          f"tools={served.names} init={json.dumps(served.init)[:300]}")
    check(f"off switch, build {built}: the session-start script prints nothing", rc == 0 and out == "",
          f"rc={rc} out={out[:300]!r}")
    check(f"off switch, build {built}: no request reaches the release", release.requests == 0,
          f"requests={release.requests}")


def unavailable(plugin: Plugin, release: Release, check, label: str, words: list[str], *, mode: str = "ok",
                body: bytes | None = None, pin: str | None = None, extra: dict | None = None,
                kept: bool = True) -> str:
    """One way the REPL is unavailable, planted on a fresh data folder: the
    server still starts, with no tools, and the server, the person and the model
    each get the reason and the off switch."""
    plugin.fresh_data()
    release.reset(mode, body=body)
    if pin is not None:
        plugin.pin(pin)
    try:
        served, (rc, out, _) = plugin.session(extra=extra)
    finally:
        plugin.pin(plugin.sum)
    person, model = message(out)
    check(f"{label}: the server starts with no tools, the reason and the off switch",
          served.names == [] and all(w in served.instructions for w in words) and SWITCH in served.instructions,
          f"tools={served.names} instructions={served.instructions[:400]!r}")
    check(f"{label}: the person is told the reason and the off switch",
          rc == 0 and all(w in person for w in words) and SWITCH in person, f"rc={rc} person={person[:400]!r}")
    check(f"{label}: the model is told the REPL is not available, the reason and the off switch",
          "not available in this session" in model and words[0] in model and SWITCH in model, f"model={model[:400]!r}")
    if not kept:
        build = plugin.data / "repl" / plugin.name
        check(f"{label}: nothing is kept", not build.exists(), f"{build} exists")
    return person


def cases(plugin: Plugin, release: Release, archive: pathlib.Path, check) -> None:
    off_switch_cases(plugin, release, check, "missing")
    check("off switch, build missing: nothing is created in the plugin's data folder", not plugin.data.exists(),
          f"{plugin.data} exists")

    for order, prepare_first in (("the server first", False), ("the session-start script first", True)):
        plugin.fresh_data()
        release.reset("slow-first", 1.0)
        served, (rc, out, _) = plugin.session(prepare_first=prepare_first)
        check(f"the first session, {order}, downloads the build once, for the server and the session-start script together",
              release.requests == 1 and "run" in served.names and rc == 0 and out == "",
              f"requests={release.requests} tools={served.names} rc={rc} out={out[:300]!r} stderr={served.stderr[:300]!r}")
        check(f"the first session, {order}: no lock or partial download is left behind", not leftovers(plugin),
              str(leftovers(plugin)))

    release.reset("ok")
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

    off_switch_cases(plugin, release, check, "present")

    url = f"{release.url}/{plugin.name}.tar.gz"
    person = unavailable(plugin, release, check, "a failed download", [url, "404"], mode="missing")
    check("a failed download is shown to the person as tried again next session", "next session tries again" in person,
          f"person={person[:400]!r}")
    time.sleep(3)  # sessions are seconds apart, not less
    release.reset("ok")
    served, (rc, out, _) = plugin.session()
    check("the next session tries again and gets the REPL", "run" in served.names and rc == 0 and out == "",
          f"tools={served.names} rc={rc} out={out[:300]!r}")

    unavailable(plugin, release, check, "a download with another SHA-256", ["SHA-256", plugin.sum, url], mode="corrupt",
                kept=False)
    unavailable(plugin, release, check, "a pin with no SHA-256 for this platform", ["pins no SHA-256"], pin="")
    check("a pin with no SHA-256 for this platform downloads nothing", release.requests == 0,
          f"requests={release.requests}")
    garbage = b"not a tar archive\n"
    unavailable(plugin, release, check, "an archive that does not unpack", ["could not unpack"], body=garbage,
                pin=hashlib.sha256(garbage).hexdigest(), kept=False)
    incomplete = without_tsc(archive)
    unavailable(plugin, release, check, "an incomplete build", ["the build is incomplete"], body=incomplete,
                pin=hashlib.sha256(incomplete).hexdigest())
    stand_in = plugin.tmp / "uname-bin"
    stand_in.mkdir(exist_ok=True)
    (stand_in / "uname").write_text('#!/bin/sh\ncase $1 in -m) echo mips ;; *) echo Plan9 ;; esac\n')
    (stand_in / "uname").chmod(0o755)
    unavailable(plugin, release, check, "a platform with no build", ["there is no build for Plan9 mips"],
                extra={"PATH": f"{stand_in}{os.pathsep}{os.environ.get('PATH', '')}"})
    check("a platform with no build downloads nothing", release.requests == 0, f"requests={release.requests}")

    plugin.fresh_data()
    release.reset("slow-first", 8.0)
    served, (rc, out, _) = plugin.session({"REPL_SERVE_DOWNLOAD_LIMIT": "1"})
    person, model = message(out)
    built = (plugin.data / "repl" / plugin.name / "harness-repl").is_file()
    check("a download slower than the server may wait leaves the server up without tools, naming the off switch",
          served.names == [] and "could not download" in served.instructions and SWITCH in served.instructions,
          f"tools={served.names} instructions={served.instructions[:300]!r}")
    check("the session-start script then finishes the download and says to reconnect from /mcp, naming the off switch",
          built and "/mcp" in person and "/mcp" in model and SWITCH in person and SWITCH in model,
          f"built={built} person={person[:400]!r} model={model[:200]!r}")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("archive")
    ap.add_argument("--arch", help="run the launcher under `arch -<arch>` (x86_64 under Rosetta)")
    a = ap.parse_args()
    archive = pathlib.Path(a.archive).resolve()

    failures = []

    def check(name: str, ok: bool, detail: str = "") -> None:
        print(f"{'ok  ' if ok else 'FAIL'} {name}" + ("" if ok else f": {detail}"), flush=True)
        if not ok:
            failures.append(name)

    release = Release(archive)
    with tempfile.TemporaryDirectory() as tmp_s:
        plugin = Plugin(pathlib.Path(tmp_s).resolve(), archive, release, a.arch)
        try:
            cases(plugin, release, archive, check)
        except RuntimeError as e:
            check("the run finished", False, str(e))
    release.httpd.shutdown()
    print(f"{'passed' if not failures else 'FAILED'}: {len(failures)} failed")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
