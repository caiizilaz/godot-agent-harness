#!/usr/bin/env python3
"""Install or check the shared Godot kit (kit/godot/) in a game repo.

kit/godot/ is the one source of the test, lint, screenshot and temp-sweep tools that several
Godot projects copy. A fix made once here reaches every project through `install`; `check`
fails when a project's copy drifted, so a bug is never fixed in one copy and left in the others.

  tools/kit/sync.py check   ../my-game          # exit 1 when a file is missing, changed or not executable
  tools/kit/sync.py check   ../my-game --json   # the same, as JSON (for dashboards)
  tools/kit/sync.py install ../my-game          # copy every kit file over the project's copy
  tools/kit/sync.py list                        # the kit files and their SHA-256

Per-project settings live in the project's own tools/kit.env (never copied or checked).
"""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import sys

KIT = Path(__file__).resolve().parents[2] / "kit" / "godot"
# Kit documentation stays in the harness; everything else is copied as-is.
NOT_COPIED = {"README.md"}


def kit_files(kit: Path = KIT) -> list[Path]:
    """Kit files relative to the kit folder, sorted so output is stable."""
    return sorted(p.relative_to(kit) for p in kit.rglob("*")
                  if p.is_file() and p.name not in NOT_COPIED and "__pycache__" not in p.parts)


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def is_executable(path: Path) -> bool:
    return bool(path.stat().st_mode & 0o111)


def check(target: Path, kit: Path = KIT) -> list[dict]:
    """One row per kit file: ok, missing, changed or not_executable."""
    rows = []
    for rel in kit_files(kit):
        source, copy = kit / rel, target / rel
        if not copy.is_file():
            state = "missing"
        elif digest(copy) != digest(source):
            state = "changed"
        elif is_executable(source) and not is_executable(copy):
            state = "not_executable"
        else:
            state = "ok"
        rows.append({"file": str(rel), "state": state})
    return rows


def install(target: Path, kit: Path = KIT) -> list[str]:
    """Copy every kit file into target, keeping the source's executable bit. Returns what changed."""
    changed = []
    for row in check(target, kit):
        if row["state"] == "ok":
            continue
        source, copy = kit / row["file"], target / row["file"]
        copy.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, copy)
        shutil.copymode(source, copy)
        changed.append(row["file"])
    return changed


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = parser.add_subparsers(dest="op", required=True)
    for name in ("check", "install"):
        cmd = sub.add_parser(name)
        cmd.add_argument("target", type=Path)
        cmd.add_argument("--json", action="store_true")
    sub.add_parser("list")
    args = parser.parse_args(argv)

    if args.op == "list":
        for rel in kit_files():
            print(f"{digest(KIT / rel)}  {rel}")
        return 0
    if not (args.target / "project.godot").is_file():
        print(f"FAIL {args.target} has no project.godot", file=sys.stderr)
        return 2
    if args.op == "install":
        changed = install(args.target)
        print(json.dumps(changed) if args.json else "\n".join(f"installed {f}" for f in changed) or "up to date")
        return 0
    rows = check(args.target)
    bad = [r for r in rows if r["state"] != "ok"]
    if args.json:
        print(json.dumps({"target": str(args.target.resolve()), "ok": not bad, "files": rows}, indent=2))
    else:
        for r in rows:
            print(f"{r['state']:<15} {r['file']}")
        print("kit: in sync" if not bad else f"kit: {len(bad)} file(s) differ from {KIT}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
