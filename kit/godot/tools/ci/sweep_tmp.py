#!/usr/bin/env python3
"""Remove the temp folders one test or tool run left behind.

Shared Godot kit file: edit it in godot-agent-harness kit/godot/, never in a game repo.

Suites and tools keep their save folders in the system temp folders, named after the project
and the Godot process id ("<name>-save-<pid>-<seed>", "<name>-bindings-<pid>.json").
tests/run_tests.gd clears its own when it ends, but a run that timed out or was killed never
gets there, so tools/test.sh calls this for every Godot process it started.

  tools/ci/sweep_tmp.py --prefix NAME- --newer MARKER --dir /tmp --dir "$TMPDIR" PID [PID ...]

Removes entries directly inside each --dir whose name starts with PREFIX, has one of the
PIDs as a whole "-", "_" or "." separated token, and was changed at or after MARKER was
(a file the run made when it started). Older entries with the same number belong to an
earlier process that had the same id and are left alone. Prints how many it removed.
"""
import argparse
import os
import re
import shutil


def leftovers(folder, pids, since, prefix):
    """Names in `folder` that start with `prefix`, belong to one of `pids` and are not older than `since`."""
    found = []
    try:
        names = sorted(os.listdir(folder))
    except OSError:
        return found
    for name in names:
        if not name.startswith(prefix):
            continue
        if not pids.intersection(re.split(r"[-_.]", name)):
            continue
        try:
            if os.lstat(os.path.join(folder, name)).st_mtime < since:
                continue
        except OSError:
            continue
        found.append(name)
    return found


def sweep(folders, pids, since, prefix):
    removed = 0
    seen = set()
    for folder in folders:
        real = os.path.realpath(folder)
        if real in seen:
            continue
        seen.add(real)
        for name in leftovers(real, pids, since, prefix):
            path = os.path.join(real, name)
            if os.path.isdir(path) and not os.path.islink(path):
                shutil.rmtree(path, ignore_errors=True)
            else:
                try:
                    os.remove(path)
                except OSError:
                    pass
            removed += not os.path.lexists(path)
    return removed


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--prefix", required=True, help='project temp-name prefix, e.g. "mygame-"')
    parser.add_argument("--newer", required=True, help="file made when the run started")
    parser.add_argument("--dir", action="append", required=True, help="temp folder to sweep")
    parser.add_argument("pids", nargs="*")
    args = parser.parse_args()
    pids = {pid for pid in args.pids if pid.isdigit()}
    # An empty or one-character prefix would match other programs' temp files.
    if not pids or len(args.prefix) < 2:
        print(0)
        return
    # One second of slack: some file systems round a folder's time down.
    print(sweep(args.dir, pids, os.lstat(args.newer).st_mtime - 1.0, args.prefix))


if __name__ == "__main__":
    main()
