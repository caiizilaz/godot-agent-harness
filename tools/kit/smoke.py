#!/usr/bin/env python3
"""Run the shared kit's test.sh with the real Godot on a copy of this repo's Godot project.

The unit tests (tools/tests/test_kit.py) use a fake Godot; this proves the kit works with the
engine and the real tests/run_tests.gd. Needs the pinned Godot (GODOT or `godot` on PATH).

  python3 tools/kit/smoke.py
"""
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
from kit import sync  # noqa: E402


def main() -> int:
    files = subprocess.run(["git", "ls-files", "-z"], cwd=ROOT, capture_output=True, check=True).stdout
    with tempfile.TemporaryDirectory(prefix="kit-smoke-") as tmp:
        copy = Path(tmp) / "project"
        for rel in filter(None, files.decode().split("\0")):
            source = ROOT / rel
            if not source.is_file():
                continue
            target = copy / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(source.read_bytes())
            target.chmod(source.stat().st_mode)
        # The copy is a git repo too: some suites read the board and decisions through git paths.
        subprocess.run(["git", "init", "-q"], cwd=copy, check=True)
        installed = sync.install(copy)
        print("installed:", ", ".join(installed))
        env = {**os.environ, "TMPDIR": tmp}
        result = subprocess.run(["bash", "tools/test.sh"], cwd=copy, env=env, timeout=900)
        if result.returncode != 0:
            print("FAIL kit tools/test.sh with the real Godot", file=sys.stderr)
            return 1
        # Same venv as this repo's own tools/lint.sh, so the smoke never installs a second gdlint.
        venv = os.environ.get("GDLINT_VENV") or str(Path(os.environ.get("XDG_CACHE_HOME", Path.home() / ".cache"))
                                                       / "godot-agent-gdlint")
        lint = subprocess.run(["bash", "tools/lint.sh"], cwd=copy, env={**env, "GDLINT_VENV": venv}, timeout=300)
        if lint.returncode != 0:
            print("FAIL kit tools/lint.sh", file=sys.stderr)
            return 1
        leftovers = [p.name for p in Path(tmp).iterdir() if p.name.endswith(".pid") or "-test." in p.name]
        if leftovers:
            print("FAIL a passing run left temp entries:", leftovers, file=sys.stderr)
            return 1
        print("kit smoke: passed with the real Godot")
    return 0


if __name__ == "__main__":
    sys.exit(main())
