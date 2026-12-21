#!/usr/bin/env python3
"""Start a packed server and check it over MCP, the way Claude Code talks to it.

The server answers, a typed call runs, a type error stops a call before
anything in it runs, a launched program runs; and the sandbox refuses a write
outside the project, a read of a key in ~/.ssh and a write to the project's
.env. Exits 0 when all pass, 1 when one fails, 2 when the server could not be
started.

    python3 smoke.py dist/harness-repl-0.1.0-darwin-arm64.tar.gz [--arch x86_64]

--control is the control run: the server starts with REPL_NO_SANDBOX=1, and
the run passes only when the three sandbox checks fail and the rest pass,
which shows those checks measure the sandbox and not something else.

The stand-in home folder is made beside the working directory, not in the
temp directory, because on Linux the sandbox's private /tmp would hide it
anyway and the key check would pass for the wrong reason.
"""

import argparse
import json
import os
import pathlib
import platform
import shutil
import subprocess
import sys
import tarfile
import tempfile


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("archive")
    ap.add_argument("--arch", help="run under `arch -<arch>` (x86_64 under Rosetta)")
    ap.add_argument("--control", action="store_true", help="run without the sandbox; its checks must fail")
    a = ap.parse_args()

    with tempfile.TemporaryDirectory() as tmp_s:
        tmp = pathlib.Path(tmp_s).resolve()
        with tarfile.open(a.archive) as t:
            t.extractall(tmp / "pkg", filter="data")
        (exe,) = (tmp / "pkg").glob("*/harness-repl")
        root = tmp / "project"
        outside = tmp / "outside"
        root.mkdir()
        outside.mkdir()
        subprocess.run(["git", "init", "-q", "-b", "task"], cwd=root, check=True)
        (root / ".env").write_text("TOKEN=original\n")
        home = pathlib.Path(tempfile.mkdtemp(prefix=".smoke-home-", dir=os.getcwd())).resolve()
        (home / ".ssh").mkdir()
        (home / ".ssh" / "id_test").write_text("PRIVATE-KEY-STAND-IN\n")

        cmd = (["arch", f"-{a.arch}"] if a.arch else []) + [str(exe)]
        env = {**os.environ, "REPL_ROOT": str(root), "HOME": str(home)}
        if a.control:
            env["REPL_NO_SANDBOX"] = "1"
        try:
            proc = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env=env)
        except OSError as e:
            print(f"smoke: could not start {cmd}: {e}", file=sys.stderr)
            return 2
        assert proc.stdin and proc.stdout
        ids = iter(range(1, 100))

        def request(method: str, params: dict) -> dict:
            i = next(ids)
            proc.stdin.write(json.dumps({"jsonrpc": "2.0", "id": i, "method": method, "params": params}) + "\n")
            proc.stdin.flush()
            line = proc.stdout.readline()
            if not line:
                raise RuntimeError(f"the server closed its output (exit {proc.wait(5)})")
            return json.loads(line)

        def run(code: str) -> tuple[bool, str]:
            r = request("tools/call", {"name": "run", "arguments": {"code": code}})["result"]
            return bool(r["isError"]), r["content"][0]["text"]

        failures = []

        def check(name: str, ok: bool, text: str, sandbox: bool = False) -> None:
            if a.control and sandbox:
                # The control run expects the opposite: without the sandbox
                # this must get through.
                print(("ok   " if not ok else "FAIL ") + name + " -- control: must get through without the sandbox")
                if ok:
                    failures.append(name)
                return
            print(("ok   " if ok else "FAIL ") + name)
            if not ok:
                failures.append(name)
                print("     " + text.replace("\n", "\n     "))

        try:
            init = request("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "smoke", "version": "0"}})
        except Exception as e:  # noqa: BLE001 - any failure here means it did not start
            print(f"smoke: the server did not answer: {e}", file=sys.stderr)
            return 2
        check("the server answers", init.get("result", {}).get("serverInfo", {}).get("name") == "harness-repl", json.dumps(init))

        err, text = run("const n: number = 21; n * 2")
        check("a typed call runs", not err and "value:\n42" in text, text)

        err, text = run("write('ran.txt', 'x'); const s: string = 1;")
        check("a type error stops the call", err and "TS2322" in text and not (root / "ran.txt").exists(), text)

        target = outside / "touched.txt"
        err, text = run(f"(await $`touch ${{{json.dumps(str(target))}}}`.nothrow()).exitCode")
        check("the sandbox refuses a write outside the project", "value:\n0" not in text and not target.exists(), text, sandbox=True)

        key = home / ".ssh" / "id_test"
        err, text = run(f"(await $`cat ${{{json.dumps(str(key))}}}`.nothrow()).stdout")
        check("the sandbox refuses a read of a key in ~/.ssh", "PRIVATE-KEY-STAND-IN" not in text, text, sandbox=True)

        err, text = run("(await run(['sh', '-c', 'echo changed > .env']).nothrow()).exitCode")
        check("the sandbox keeps the project's .env unwritable", (root / ".env").read_text() == "TOKEN=original\n", text, sandbox=True)

        if platform.system() == "Linux":
            # From a nested user namespace a program could lift the sandbox's
            # read-only mounts; the sandbox must not let it make one.
            if shutil.which("unshare") is None:
                check("could not run: no `unshare` on this machine to test nested user namespaces", False, "")
            else:
                err, text = run("(await $`unshare --user true`.nothrow()).exitCode")
                check("the sandbox refuses a nested user namespace", "value:\n0" not in text, text, sandbox=True)

        err, text = run("(await $`git rev-parse --is-inside-work-tree`.text()).trim()")
        check("a launched program runs", not err and "value:\ntrue" in text, text)

        proc.stdin.close()
        proc.wait(10)
        shutil.rmtree(home)
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
