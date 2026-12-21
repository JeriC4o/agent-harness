#!/usr/bin/env python3
"""Build the REPL server for one platform and pack it with TypeScript 7's tsc.

The release workflow runs this, and so does a person testing by hand: the same
steps both times. Output: <out>/harness-repl-<version>-<platform>.tar.gz and a
.sha256 file beside it.

    python3 package.py --target aarch64-apple-darwin --platform darwin-arm64 --out dist
"""

import argparse
import base64
import hashlib
import json
import os
import pathlib
import shutil
import subprocess
import sys
import tarfile
import tempfile
import tomllib
import urllib.request

HERE = pathlib.Path(__file__).resolve().parent
REPO = HERE.parent.parent


def fail(msg: str, code: int = 1) -> None:
    print(f"package.py: {msg}", file=sys.stderr)
    sys.exit(code)


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--target", required=True, help="Rust target triple")
    ap.add_argument("--platform", required=True, help="darwin-arm64, darwin-x64, …")
    ap.add_argument("--out", required=True)
    a = ap.parse_args()

    version = tomllib.loads((HERE / "Cargo.toml").read_text())["package"]["version"]
    tag = os.environ.get("GITHUB_REF_NAME", "")
    if tag.startswith("repl-v") and tag != f"repl-v{version}":
        fail(f"tag {tag} does not match the version in Cargo.toml, {version}")
    lock = json.loads((HERE / "tsc.lock.json").read_text())
    pin = lock["platforms"].get(a.platform)
    if pin is None:
        fail(f"tsc.lock.json has no tsc for {a.platform}")

    build = subprocess.run(["cargo", "build", "--release", "--locked", "--target", a.target], cwd=HERE)
    if build.returncode != 0:
        fail(f"cargo build exited {build.returncode}")
    target_dir = pathlib.Path(os.environ.get("CARGO_TARGET_DIR", HERE / "target"))
    binary = target_dir / a.target / "release" / "harness-repl"

    with urllib.request.urlopen(pin["tarball"], timeout=120) as r:
        data = r.read()
    algo, want = pin["integrity"].split("-", 1)
    got = base64.b64encode(hashlib.new(algo, data).digest()).decode()
    if got != want:
        fail(f"tsc tarball for {a.platform}: {algo} is {got}, the lock says {want}; not used")

    name = f"harness-repl-{version}-{a.platform}"
    out = pathlib.Path(a.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    archive = out / f"{name}.tar.gz"
    with tempfile.TemporaryDirectory() as tmp_s:
        tmp = pathlib.Path(tmp_s)
        (tmp / "tsc.tgz").write_bytes(data)
        with tarfile.open(tmp / "tsc.tgz") as t:
            t.extractall(tmp / "npm", filter="data")
        src = tmp / "npm" / "package"
        dst = tmp / name
        dst.mkdir()
        shutil.copy2(binary, dst / "harness-repl")
        # tsc looks for its lib.*.d.ts files beside itself.
        for f in (src / "lib").iterdir():
            shutil.copy2(f, dst / f.name)
        shutil.copy2(src / "LICENSE", dst / "TYPESCRIPT-LICENSE")
        shutil.copy2(src / "NOTICE.txt", dst / "TYPESCRIPT-NOTICE.txt")
        shutil.copy2(REPO / "LICENSE", dst / "LICENSE")
        if a.platform.startswith("linux-"):
            # Named in the server's message when AppArmor stops bubblewrap.
            shutil.copy2(HERE / "apparmor-bwrap.sh", dst / "apparmor-bwrap.sh")
        for exe in ("harness-repl", "tsc"):
            (dst / exe).chmod(0o755)
        with tarfile.open(archive, "w:gz") as t:
            t.add(dst, arcname=name)

    digest = hashlib.sha256(archive.read_bytes()).hexdigest()
    (out / f"{name}.tar.gz.sha256").write_text(f"{digest}  {name}.tar.gz\n")
    print(f"{archive.name}  {archive.stat().st_size} bytes  sha256 {digest}")


if __name__ == "__main__":
    main()
