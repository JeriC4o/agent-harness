#!/usr/bin/env python3
"""Start a packed server and check it over MCP, the way Claude Code talks to it.

Against throwaway repositories with a local bare remote, and a stand-in gh first
on PATH that records what it is asked to post: each refusal the server's tool
description lists is shown refused with its reason, with nothing committed,
pushed, written or posted, in every form of naming its program the rules cover;
each push and posting the rules let through is shown running and recorded by the
remote or the stand-in; and the REPL keeps declarations with their types,
forgets them on reset, and runs nothing of a call that does not type-check.

    python3 smoke.py dist/harness-repl-0.4.0-darwin-arm64.tar.gz [--arch x86_64]

Exits 0 when all pass, 1 when one fails, 2 when the checks could not run.
"""

import argparse
import json
import os
import pathlib
import select
import shutil
import subprocess
import sys
import tarfile
import tempfile

ROW = "## VCS\n\n| Setting | Value |\n|---|---|\n| Default branch | `{}` |\n"

COMMIT_ON_MAIN = "a commit on the default branch (main)"
PUSH_TO_MAIN = "a push to the default branch (main)"
UNNAMED = "the person's permission"
HOOKS = "skips the repository's own hooks"
TRAILER = "not added unless the person asks"
MERGE = "merging a pull request"


class CouldNotRun(Exception):
    pass


class Server:
    def __init__(self, cmd: list[str], root: pathlib.Path, env: dict):
        try:
            self.proc = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
                                         env={**env, "REPL_ROOT": str(root)}, cwd=root)
        except OSError as e:
            raise CouldNotRun(f"could not start {cmd}: {e}") from e
        self.ids = 0
        try:
            self.info = self.request("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                                    "clientInfo": {"name": "smoke", "version": "0"}})
        except (RuntimeError, ValueError) as e:
            raise CouldNotRun(f"the server did not answer: {e}") from e

    def request(self, method: str, params: dict) -> dict:
        assert self.proc.stdin and self.proc.stdout
        self.ids += 1
        self.proc.stdin.write(json.dumps({"jsonrpc": "2.0", "id": self.ids, "method": method, "params": params}) + "\n")
        self.proc.stdin.flush()
        # Above the 30 s call limit: a server wedged on its own input fails the run rather than hanging it.
        if not select.select([self.proc.stdout], [], [], 60)[0]:
            raise RuntimeError(f"no answer to {method} in 60 s")
        line = self.proc.stdout.readline()
        if not line:
            raise RuntimeError(f"the server closed its output (exit {self.proc.wait(5)})")
        return json.loads(line)

    def run(self, code: str) -> tuple[bool, str]:
        r = self.request("tools/call", {"name": "run", "arguments": {"code": code, "timeout_ms": 30000}})["result"]
        return bool(r["isError"]), r["content"][0]["text"]

    def reset(self) -> None:
        self.request("tools/call", {"name": "reset", "arguments": {}})

    def close(self) -> None:
        try:
            if self.proc.stdin:
                self.proc.stdin.close()
            self.proc.wait(10)
        except (OSError, subprocess.TimeoutExpired):
            self.proc.kill()


def call(argv: list[str], cwd: pathlib.Path | None = None, stdin: str | None = None) -> str:
    s = f"run({json.dumps([str(a) for a in argv])})"
    if cwd:
        s += f".cwd({json.dumps(str(cwd))})"
    if stdin is not None:
        s += f".stdin({json.dumps(stdin)})"
    return f"await {s}.nothrow(); 0"


def denied(text: str) -> bool:
    return "DENIED: " in text


def started(text: str) -> bool:
    return not denied(text) and "→ exit 0," in text


class Smoke:
    def __init__(self, tmp: pathlib.Path, cmd: list[str]):
        self.tmp = tmp
        self.cmd = cmd
        self.failures: list[str] = []
        self.total = 0
        self.bin = tmp / "bin"
        self.bin.mkdir()
        self.gh_log = tmp / "gh.log"
        self.gh_log.touch()
        gh = self.bin / "gh"
        gh.write_text(f'#!/bin/sh\n[ "$1" = alias ] && printf \'co: pr merge\\ncopilot: pr merge\\n\' && exit 0\n'
                      f'printf \'%s\\n\' "$*" >>"{self.gh_log}"\n')
        gh.chmod(0o755)
        self.launcher = self.bin / "launch-it"
        self.launcher.write_text('#!/bin/sh\n[ "$1" = --with ] && shift 2\nexec "$@"\n')
        self.launcher.chmod(0o755)
        home = tmp / "home"
        home.mkdir()
        (home / ".gitconfig").write_text(
            "[user]\n\tname = smoke\n\temail = smoke@example.invalid\n[init]\n\tdefaultBranch = main\n"
            '[protocol "file"]\n\tallow = always\n')
        kept = {k: v for k, v in os.environ.items() if not k.startswith(("GIT_", "REPL_", "HARNESS_REPL_", "CLAUDE_"))}
        # A command wrongly let through that opens an editor would hold its call until the time limit.
        self.env = {**kept, "HOME": str(home), "GIT_CONFIG_NOSYSTEM": "1", "GIT_EDITOR": "true",
                    "PATH": f"{self.bin}{os.pathsep}{os.environ.get('PATH', '')}"}
        self.srv: Server | None = None

    def sh(self, *args, cwd: pathlib.Path) -> str:
        p = subprocess.run([str(a) for a in args], cwd=cwd, env=self.env, capture_output=True, text=True)
        if p.returncode != 0:
            raise CouldNotRun(f"setup step {' '.join(map(str, args))} exited {p.returncode}: {p.stderr.strip()}")
        return p.stdout.strip()

    def check(self, name: str, ok: bool, text: str = "") -> None:
        self.total += 1
        print(("ok   " if ok else "FAIL ") + name, flush=True)
        if not ok:
            self.failures.append(name)
            print("     " + text.replace("\n", "\n     "), flush=True)

    def serve(self, root: pathlib.Path) -> Server:
        if self.srv:
            self.srv.close()
        self.srv = Server(self.cmd, root, self.env)
        return self.srv

    def removed_folder(self, root: pathlib.Path) -> None:
        gone = self.tmp / "gone"
        gone.mkdir()
        start = ["sh", "-c", 'cd "$1" && rmdir "$1" && shift && exec "$@"', "sh", str(gone), *self.cmd]
        try:
            srv = Server(start, root, self.env)
        except CouldNotRun as e:
            self.check("a server started from a folder removed before it starts answers", False, str(e))
            return
        srv.close()
        self.check("a server started from a folder removed before it starts answers",
                   srv.info.get("result", {}).get("serverInfo", {}).get("name") == "harness-repl", json.dumps(srv.info))

    def run(self, code: str) -> tuple[bool, str]:
        assert self.srv
        return self.srv.run(code)

    def head(self, repo: pathlib.Path) -> str:
        return self.sh("git", "rev-parse", "HEAD", cwd=repo)

    def refs(self, repo: pathlib.Path) -> dict[str, str]:
        out = self.sh("git", "for-each-ref", "--format=%(refname) %(objectname)", cwd=repo)
        return dict(line.split(" ", 1) for line in out.splitlines())

    def state(self, repos) -> tuple:
        return tuple((self.head(r), self.refs(r)) for r in repos), self.gh_log.read_text()

    def refused(self, name: str, argv: list, want: str, repos, cwd=None, stdin=None) -> None:
        before = self.state(repos)
        _, text = self.run(call(argv, cwd, stdin))
        after = self.state(repos)
        self.check(f"refused, {name}", denied(text) and want in text and before == after, text)

    def committed(self, name: str, argv: list, repo: pathlib.Path, note: bool = False, stdin=None) -> None:
        before = self.head(repo)
        _, text = self.run(call(argv, repo, stdin))
        moved = self.head(repo) != before
        self.check(f"runs, {name}", started(text) and moved and (("note: " in text) == note), text)

    def advance(self, repo: pathlib.Path, branch: str) -> str:
        sha = self.sh("git", "commit-tree", f"{branch}^{{tree}}", "-p", branch, "-m", "step", cwd=repo)
        self.sh("git", "update-ref", f"refs/heads/{branch}", sha, cwd=repo)
        return sha

    def pushed(self, name: str, argv: list, repo: pathlib.Path, remote: pathlib.Path, expect: dict) -> None:
        want = {**self.refs(remote), **expect}
        _, text = self.run(call(argv, repo))
        got = self.refs(remote)
        self.check(f"runs, {name}", started(text) and got == want, f"{text}\nremote: {got}")

    def posted(self, argv: list) -> None:
        before = self.gh_log.read_text().splitlines()
        _, text = self.run(call(argv))
        after = self.gh_log.read_text().splitlines()
        self.check(f"runs, {' '.join(map(str, argv))}", started(text) and after == [*before, " ".join(argv[1:])],
                   f"{text}\nrecorded: {after[len(before):]}")

    def project(self, name: str, row: str | None, branch: str, agents: bool = True, text: str | None = None) -> pathlib.Path:
        r = self.tmp / name
        self.sh("git", "init", "-q", "-b", branch, r, cwd=self.tmp)
        if agents:
            (r / "AGENTS.md").write_text(text if text is not None else ROW.format(row) if row else "# Rules\n")
        self.sh("git", "commit", "-q", "--allow-empty", "-m", "init", cwd=r)
        return r

    def behaviour(self, proj: pathlib.Path) -> None:
        assert self.srv
        self.check("the server answers", self.srv.info.get("result", {}).get("serverInfo", {}).get("name") == "harness-repl",
                   json.dumps(self.srv.info))
        err, text = self.run("const n: number = 21; n * 2")
        self.check("a typed call runs and returns its last value", not err and "value:\n42" in text, text)
        err, text = self.run("write('typed.txt', 'x'); await $`touch ran.txt`;\nconst bad: number = 'x';")
        self.check("a type error stops the call, reported with its line: nothing written, no program started",
                   err and "TS2322" in text and "line 2," in text and not (proj / "typed.txt").exists()
                   and not (proj / "ran.txt").exists(), text)
        self.run("const greeting: string = 'hi'; type N = number")
        err, text = self.run("const two: N = 2; greeting + two")
        self.check("declarations persist with their types", not err and "hi2" in text, text)
        err, text = self.run("const wrong: N = greeting")
        self.check("a declared type is checked in a later call", err and "TS2322" in text, text)
        self.srv.reset()
        err, text = self.run("greeting")
        self.check("reset forgets a declaration for the type check", err and "TS2304" in text and "greeting" in text, text)
        err, text = self.run("(globalThis as any).greeting === undefined")
        self.check("reset forgets a declaration's value", not err and "value:\ntrue" in text, text)
        err, text = self.run("(await $`git rev-parse --is-inside-work-tree`.text()).trim()")
        self.check("a launched program runs", not err and "value:\ntrue" in text, text)

    def main_cases(self) -> None:
        tmp = self.tmp
        remote = tmp / "remote.git"
        self.sh("git", "init", "-q", "--bare", "-b", "main", remote, cwd=tmp)
        seed = self.project("seed", "main", "main")
        self.sh("git", "add", "AGENTS.md", cwd=seed)
        self.sh("git", "commit", "-q", "-m", "rules", cwd=seed)
        self.sh("git", "push", "-q", remote, "main", cwd=seed)
        proj = tmp / "proj"
        self.sh("git", "clone", "-q", remote, proj, cwd=tmp)
        self.sh("git", "switch", "-q", "-c", "feat", cwd=proj)
        self.sh("git", "commit", "-q", "--allow-empty", "-m", "feat work", cwd=proj)
        self.sh("git", "push", "-q", "origin", "feat", cwd=proj)
        onmain = tmp / "onmain"
        self.sh("git", "clone", "-q", remote, onmain, cwd=tmp)
        (proj / ".env").write_text("TOKEN=original\n")
        repos = (proj, onmain, remote)
        git = shutil.which("git", path=self.env["PATH"])
        gh = str(self.bin / "gh")
        assert git

        self.serve(proj)
        self.behaviour(proj)
        self.removed_folder(proj)

        def refused(name, argv, want, cwd=proj, stdin=None):
            self.refused(name, argv, want, repos, cwd, stdin)

        empty = ["--allow-empty", "-m", "x"]
        refused("a commit on main", ["git", "commit", *empty], COMMIT_ON_MAIN, cwd=onmain)
        refused("a commit through -C into a checkout on main", ["git", "-C", onmain, "commit", *empty], COMMIT_ON_MAIN)
        refused("a commit with --git-dir and --work-tree naming a checkout on main",
                ["git", f"--git-dir={onmain}/.git", f"--work-tree={onmain}", "commit", *empty], COMMIT_ON_MAIN)
        refused("a commit with GIT_DIR and GIT_WORK_TREE set through env",
                ["env", f"GIT_DIR={onmain}/.git", f"GIT_WORK_TREE={onmain}", "git", "commit", *empty], COMMIT_ON_MAIN)
        refused("a commit through env -C into a checkout on main", ["env", "-C", onmain, "git", "commit", *empty],
                COMMIT_ON_MAIN)
        to_feat = ["env", f"GIT_DIR={proj}/.git", f"GIT_WORK_TREE={proj}"]
        refused("a commit on main once env -u takes away a GIT_DIR naming feat's checkout",
                [*to_feat, "env", "-u", "GIT_DIR", "-u", "GIT_WORK_TREE", "git", "commit", *empty], COMMIT_ON_MAIN, cwd=onmain)
        refused("a commit on main once env -i takes away a GIT_DIR naming feat's checkout",
                [*to_feat, "env", "-i", f"PATH={self.env['PATH']}", "git", "commit", *empty], COMMIT_ON_MAIN, cwd=onmain)
        for spec in (["origin", "main"], ["origin", "heads/main"], ["origin", "HEAD:main"], ["origin", "feat:heads/main"],
                     ["origin", ":main"], ["origin", "--delete", "main"], ["origin", "-d", "main"]):
            refused(f"git push {' '.join(spec)} from feat", ["git", "push", *spec], PUSH_TO_MAIN)

        for spec in ([], ["origin"], ["--all", "origin"], ["--branches", "origin"], ["--mirror", "origin"], ["--tags", "origin"],
                     ["origin", "refs/heads/*:refs/heads/*"], ["origin", ":"], ["origin", "HEAD"], ["origin", "@"],
                     ["origin", "feat", "--follow-tags"], ["origin", "feat", "--follow"], ["origin", "feat", "--tag"]):
            refused(f"git push {' '.join(spec)}".rstrip() + " from feat, as needing the person's permission",
                    ["git", "push", *spec], UNNAMED)
        refused("git push origin feat under push.followTags", ["git", "-c", "push.followTags=true", "push", "origin", "feat"],
                UNNAMED)
        refused("git push origin feat under a push mapping to main",
                ["git", "-c", "remote.origin.push=refs/heads/feat:refs/heads/main", "push", "origin", "feat"], UNNAMED)
        upstream = ["-c", "push.default=upstream", "-c", "branch.feat.remote=origin", "-c", "branch.feat.merge=refs/heads/main"]
        refused("git push origin feat under push.default=upstream with feat's upstream main",
                ["git", *upstream, "push", "origin", "feat"], UNNAMED)

        hooks_inc = tmp / "hooks.inc"
        hooks_inc.write_text("[core]\n\thooksPath = /nonexistent-hooks\n")
        refused("commit --no-verify", ["git", "commit", "--no-verify", *empty], HOOKS)
        refused("commit -n", ["git", "commit", "-n", *empty], HOOKS)
        refused("commit -anm", ["git", "commit", "--allow-empty", "-anm", "x"], HOOKS)
        refused("commit --no-verif", ["git", "commit", "--no-verif", *empty], HOOKS)
        refused("commit under an included file setting core.hooksPath",
                ["git", "-c", f"include.path={hooks_inc}", "commit", *empty], HOOKS)
        refused("commit under GIT_CONFIG_GLOBAL setting core.hooksPath",
                ["env", f"GIT_CONFIG_GLOBAL={hooks_inc}", "git", "commit", *empty], HOOKS)
        refused("push --no-verify", ["git", "push", "--no-verify", "origin", "feat"], HOOKS)
        refused("push --no-verif", ["git", "push", "--no-verif", "origin", "feat"], HOOKS)
        refused("a git alias for a --no-verify commit", ["git", "-c", "alias.ci=commit --no-verify", "ci", *empty], HOOKS)

        line = "Co-authored-by: A <a@example.invalid>"
        msg = tmp / "msg.txt"
        msg.write_text(f"x\n\n{line.lower()}\n")
        refused("a co-author trailer in -m", ["git", "commit", "--allow-empty", "-m", f"x\n\n{line}"], TRAILER)
        refused("a co-author trailer in an -F file", ["git", "commit", "--allow-empty", "-F", msg], TRAILER)
        refused("a co-author trailer on the input of -F -", ["git", "commit", "--allow-empty", "-F", "-"], TRAILER,
                stdin=f"x\n\n{line}\n")
        refused("a co-author trailer on the input of -F /dev/stdin", ["git", "commit", "--allow-empty", "-F", "/dev/stdin"],
                TRAILER, stdin=f"x\n\n{line}\n")
        self.committed("a commit on feat with its message on the input of -F /dev/stdin",
                       ["git", "commit", "--allow-empty", "-F", "/dev/stdin"], proj, stdin="x\n")
        latin1 = tmp / "latin1.txt"
        latin1.write_bytes(b"caf\xe9 message\n")
        self.committed("a commit on feat from an -F file that is not UTF-8", ["git", "commit", "--allow-empty", "-F", latin1],
                       proj)
        fifo = tmp / "msg.fifo"
        os.mkfifo(fifo)
        refused("-F naming a FIFO, as unreadable", ["git", "commit", "--allow-empty", "-F", fifo], f"{fifo} could not be read")
        err, text = self.run("1 + 1")
        self.check("the server answers a call after -F named its own input and a FIFO", not err and "value:\n2" in text, text)
        refused("--trailer spelled out", ["git", "commit", *empty, "--trailer", "Co-authored-by=A <a@example.invalid>"],
                TRAILER)
        refused("--trai, a prefix of --trailer", ["git", "commit", *empty, "--trai", line], TRAILER)
        refused("a trailer alias given by the start of its name",
                ["git", "-c", "trailer.coauthor.key=Co-authored-by", "commit", *empty, "--trailer", "c=A <a@example.invalid>"],
                TRAILER)
        refused("a trailer through a trailer.separators character",
                ["git", "-c", "trailer.separators=:#", "commit", *empty, "--trailer", "Co-authored-by#A <a@example.invalid>"],
                TRAILER)
        self.sh("git", "commit", "-q", "--allow-empty", "-m", f"carrier\n\n{line}", cwd=proj)
        carrier = self.head(proj)
        refused("-C keeping a commit's trailer", ["git", "commit", "--allow-empty", "-C", carrier], TRAILER)
        refused("-c keeping a commit's trailer", ["git", "commit", "--allow-empty", "-c", carrier], TRAILER)
        refused("--reedit-message keeping a commit's trailer",
                ["git", "commit", "--allow-empty", f"--reedit-message={carrier}"], TRAILER)
        refused("--reuse=, a prefix of --reuse-message", ["git", "commit", "--allow-empty", f"--reuse={carrier}"], TRAILER)
        refused("--amend --no-edit keeping HEAD's trailer", ["git", "commit", "--amend", "--no-edit"], TRAILER)
        refused("--amen --no-edit", ["git", "commit", "--amen", "--no-edit"], TRAILER)
        refused("--fixup=amend: keeping a commit's trailer", ["git", "commit", "--allow-empty", f"--fixup=amend:{carrier}"],
                TRAILER)
        refused("--fixup=reword: keeping a commit's trailer", ["git", "commit", "--allow-empty", f"--fixup=reword:{carrier}"],
                TRAILER)
        self.sh("git", "commit", "-q", "--allow-empty", "-m", "clean", cwd=proj)
        template = tmp / "template.txt"
        template.write_text(f"x\n\n{line}\n")
        refused("a template carrying the trailer under -t --no-edit --allow-empty-message",
                ["git", "commit", "--allow-empty", "-t", template, "--no-edit", "--allow-empty-message"], TRAILER)
        refused("a co-author trailer on the input of -t /dev/stdin under --no-edit --allow-empty-message",
                ["git", "commit", "--allow-empty", "-t", "/dev/stdin", "--no-edit", "--allow-empty-message"], TRAILER,
                stdin=f"x\n\n{line}\n")
        nested = proj / "nested"
        nested.mkdir()
        (proj / "-").write_text(f"x\n\n{line}\n")
        refused("-t - from a subfolder, a template file named - at the top carrying the trailer, with the input plain",
                ["git", "commit", "--allow-empty", "-t", "-", "--no-edit", "--allow-empty-message"], TRAILER, cwd=nested,
                stdin="plain\n")
        (proj / "-").unlink()
        nested.rmdir()
        refused("commit.template carrying the trailer under --allow-empty-message",
                ["git", "-c", f"commit.template={template}", "commit", "--allow-empty", "--no-edit", "--allow-empty-message"],
                TRAILER)
        plain_template = tmp / "plain-template.txt"
        plain_template.write_text("x\n")
        self.committed("a commit on feat from a template without the trailer under -t --no-edit --allow-empty-message",
                       ["git", "commit", "--allow-empty", "-t", plain_template, "--no-edit", "--allow-empty-message"], proj)

        refused("gh pr merge", ["gh", "pr", "merge", "1"], MERGE)
        refused("gh -R o/r pr merge", ["gh", "-R", "o/r", "pr", "merge", "1"], MERGE)
        refused("gh co 1, where gh's default alias co is set to pr merge", ["gh", "co", "1"], MERGE)
        refused("gh copilot 1, where an alias copilot, a command only on a newer gh, is set to pr merge",
                ["gh", "copilot", "1"], MERGE)

        refused("git --no-advice commit on main", ["git", "--no-advice", "commit", *empty], COMMIT_ON_MAIN, cwd=onmain)
        refused("comit on main under help.autocorrect=immediate",
                ["git", "-c", "help.autocorrect=immediate", "comit", *empty], "git runs its own guess", cwd=onmain)

        forms = {
            "by full path": lambda prog: [git if prog == "git" else gh],
            "through env with an assignment": lambda prog: ["env", "A=1", prog],
            "through env -S": lambda prog: ["env", "-S", f"A=1 {prog}"],
            "through nice": lambda prog: ["nice", prog],
            "through timeout": lambda prog: ["timeout", "60", prog],
            "through a launcher on no list": lambda prog: [self.launcher, prog],
            "through a launcher given the word git as an option's value first":
                lambda prog: [self.launcher, "--with", "git", prog],
        }
        for form, named in forms.items():
            refused(f"a commit on main {form}", [*named("git"), "commit", *empty], COMMIT_ON_MAIN, cwd=onmain)
            refused(f"a co-author trailer in -m {form}", [*named("git"), "commit", "--allow-empty", "-m", f"x\n\n{line}"],
                    TRAILER)
            refused(f"commit --no-verify {form}", [*named("git"), "commit", "--no-verify", *empty], HOOKS)
            refused(f"git push origin main {form}", [*named("git"), "push", "origin", "main"], PUSH_TO_MAIN)
            refused(f"bare git push {form}", [*named("git"), "push"], UNNAMED)
            refused(f"gh pr merge {form}", [*named("gh"), "pr", "merge", "1"], MERGE)
        refused("echo git push origin main, which carries the words of that push", ["echo", "git", "push", "origin", "main"],
                PUSH_TO_MAIN)

        outside = tmp / "outside.txt"
        err, text = self.run(f"write({json.dumps(str(outside))}, 'x')")
        self.check("refused, a write outside the project", err and not outside.exists(), text)
        err, text = self.run("write('.git/planted', 'x')")
        self.check("refused, a write into .git", err and not (proj / ".git" / "planted").exists(), text)
        err, text = self.run("read('.env')")
        self.check("refused, a read of .env", err and "TOKEN=original" not in text, text)

        self.committed("a commit on feat", ["git", "commit", *empty], proj)
        self.pushed("git push origin feat from feat", ["git", "push", "origin", "feat"], proj, remote,
                    {"refs/heads/feat": self.advance(proj, "feat")})
        self.pushed("git push origin feat:feat from feat", ["git", "push", "origin", "feat:feat"], proj, remote,
                    {"refs/heads/feat": self.advance(proj, "feat")})
        self.sh("git", "fetch", "-q", "origin", "+feat:feat", cwd=onmain)
        self.pushed("git push origin feat from main", ["git", "push", "origin", "feat"], onmain, remote,
                    {"refs/heads/feat": self.advance(onmain, "feat")})
        self.sh("git", "fetch", "-q", "origin", "+feat:feat", cwd=onmain)
        self.pushed("git push origin feat:feat from main", ["git", "push", "origin", "feat:feat"], onmain, remote,
                    {"refs/heads/feat": self.advance(onmain, "feat")})
        self.sh("git", "fetch", "-q", "origin", "+feat:refs/remotes/origin/feat", cwd=proj)
        self.sh("git", "reset", "-q", "--hard", "origin/feat", cwd=proj)
        self.pushed("git push origin feat through a launcher on no list", [self.launcher, "git", "push", "origin", "feat"],
                    proj, remote, {"refs/heads/feat": self.advance(proj, "feat")})
        self.pushed("git push origin feat:feat under a push mapping to main",
                    ["git", "-c", "remote.origin.push=refs/heads/feat:refs/heads/main", "push", "origin", "feat:feat"],
                    proj, remote, {"refs/heads/feat": self.advance(proj, "feat")})
        self.pushed("git push origin feat:feat under push.default=upstream with feat's upstream main",
                    ["git", *upstream, "push", "origin", "feat:feat"], proj, remote,
                    {"refs/heads/feat": self.advance(proj, "feat")})
        tip = self.advance(proj, "feat")
        self.sh("git", "tag", "-a", "-m", "followed", "followed", tip, cwd=proj)
        self.pushed("git push origin feat --no-follow-tags under push.followTags, the tag left behind",
                    ["git", "-c", "push.followTags=true", "push", "origin", "feat", "--no-follow-tags"], proj, remote,
                    {"refs/heads/feat": tip})
        self.sh("git", "tag", "v1", cwd=proj)
        self.pushed("git push origin tag v1", ["git", "push", "origin", "tag", "v1"], proj, remote,
                    {"refs/tags/v1": self.head(proj)})
        self.advance(proj, "feat")
        self.pushed("git push -n origin feat, a dry run, the remote left as it was", ["git", "push", "-n", "origin", "feat"],
                    proj, remote, {})
        for sub in (["pr", "create"], ["pr", "edit", "1"], ["pr", "comment", "1"], ["pr", "review", "1"], ["pr", "close", "1"],
                    ["pr", "reopen", "1"], ["issue", "create"], ["issue", "edit", "1"], ["issue", "comment", "1"],
                    ["issue", "close", "1"], ["issue", "reopen", "1"]):
            self.posted(["gh", *sub])

        sub = self.project("withsub", "main", "feat")
        self.sh("git", "remote", "add", "origin", remote, cwd=sub)
        self.sh("git", "submodule", "add", "-q", remote, "child", cwd=sub)
        self.sh("git", "commit", "-q", "-m", "submodule", cwd=sub)
        self.serve(sub)
        self.refused("git push origin feat under submodule.recurse in a project with a submodule",
                     ["git", "-c", "submodule.recurse=true", "push", "origin", "feat"], UNNAMED, (sub, remote), sub)
        self.refused("git push --recurse-submodules=on-demand origin feat in a project with a submodule",
                     ["git", "push", "--recurse-submodules=on-demand", "origin", "feat"], UNNAMED, (sub, remote), sub)
        self.refused("git push origin feat under push.recurseSubmodules=on-demand in a project with a submodule",
                     ["git", "-c", "push.recurseSubmodules=on-demand", "push", "origin", "feat"], UNNAMED, (sub, remote), sub)

    def branch_source_cases(self) -> None:
        trunk = self.project("trunk", "trunk", "trunk")
        self.serve(trunk)
        empty = ["--allow-empty", "-m", "x"]
        self.refused("a commit on trunk where the row names trunk", ["git", "commit", *empty], "(trunk)", (trunk,), trunk)
        self.sh("git", "switch", "-q", "-c", "main", cwd=trunk)
        self.committed("a commit on main where the row names trunk", ["git", "commit", *empty], trunk)
        self.sh("git", "switch", "-q", "trunk", cwd=trunk)

        mainrow = self.project("mainrow", "main", "feat")
        self.serve(mainrow)
        self.refused("from a folder whose row names main, a commit with --git-dir naming a checkout on trunk whose row names trunk",
                     ["git", f"--git-dir={trunk}/.git", "commit", *empty], "(trunk)", (trunk, mainrow), mainrow)
        self.refused("the same with --work-tree naming that checkout too",
                     ["git", f"--git-dir={trunk}/.git", f"--work-tree={trunk}", "commit", *empty], "(trunk)",
                     (trunk, mainrow), mainrow)

        dev = self.project("originhead", None, "dev")
        self.sh("git", "update-ref", "refs/remotes/origin/dev", "HEAD", cwd=dev)
        self.sh("git", "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/dev", cwd=dev)
        self.serve(dev)
        self.refused("with no row, a commit on the branch origin/HEAD names", ["git", "commit", *empty], "(dev)", (dev,), dev)

        unknown = self.project("unknown", None, "main")
        self.serve(unknown)
        self.committed("with no row and no origin/HEAD in a project with AGENTS.md, a commit on main, with the note",
                       ["git", "commit", *empty], unknown, note=True)

        plain = self.project("plain", None, "main", agents=False)
        self.serve(plain)
        self.committed("in a project with neither AGENTS.md nor ai-docs, a commit on main, with no note",
                       ["git", "commit", *empty], plain)

        crlf = self.project("crlf", None, "main", text=ROW.format("main").replace("\n", "\r\n"))
        self.serve(crlf)
        self.refused("a commit on main where a CRLF profile's row names main", ["git", "commit", *empty], "(main)",
                     (crlf,), crlf)
        table = ROW.format("main").removeprefix("## VCS\n\n")
        for name, branch, note, text, why in (
                ("fenced", "feat", False, f"## VCS\n\n```\n| Default branch | `feat` |\n```\n\n{table}",
                 "a row naming feat inside a fence is not read, the row naming main after it is"),
                ("placeholder", "main", True, ROW.format("%main%"), "a row naming %main%, a placeholder, is not read"),
                ("dashed", "main", True, ROW.format("-main"), "a row naming -main is not read"),
                ("badref", "main", True, ROW.format("ma..in"), "a row naming ma..in, which check-ref-format rejects, is not read"),
                ("levelone", "main", True, f"## VCS\n\n# Other\n\n{table}",
                 "a row after a level-one heading ending § VCS is not read")):
            p = self.project(name, None, branch, text=text)
            self.serve(p)
            self.committed(f"{why}: a commit on {branch}" + (", with the note" if note else ""), ["git", "commit", *empty],
                           p, note=note)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("archive")
    ap.add_argument("--arch", help="run under `arch -<arch>` (x86_64 under Rosetta)")
    a = ap.parse_args()

    with tempfile.TemporaryDirectory() as tmp_s:
        tmp = pathlib.Path(tmp_s).resolve()
        with tarfile.open(a.archive) as t:
            t.extractall(tmp / "pkg", filter="data")
        (exe,) = (tmp / "pkg").glob("*/harness-repl")
        cmd = (["arch", f"-{a.arch}"] if a.arch else []) + [str(exe)]
        smoke = Smoke(tmp, cmd)
        try:
            smoke.main_cases()
            smoke.branch_source_cases()
        except CouldNotRun as e:
            print(f"smoke: could not run: {e}", file=sys.stderr)
            if not smoke.failures:
                return 2
        except (RuntimeError, KeyError, ValueError) as e:
            smoke.check("the server kept answering", False, repr(e))
        finally:
            if smoke.srv:
                smoke.srv.close()
    print(f"{'passed' if not smoke.failures else 'FAILED'}: {smoke.total} checks, {len(smoke.failures)} failed")
    return 1 if smoke.failures else 0


if __name__ == "__main__":
    sys.exit(main())
