"""Shared Godot kit (kit/godot/): run its scripts in a throwaway project against a fake Godot."""
import contextlib
import io
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
from kit import sync  # noqa: E402

# Prints what tests/run_tests.gd prints: "== <suite>" per suite, then "<passed>/<total> passed".
# FAKE_FAIL names a suite that fails, FAKE_HANG hangs silently, FAKE_CALLS counts imports.
FAKE_GODOT = '''#!{python}
import os, sys, time
args = sys.argv[1:]
if "--import" in args:
    calls = os.environ.get("FAKE_CALLS")
    if calls:
        with open(calls, "a") as f:
            f.write("import\\n")
    if os.environ.get("FAKE_IMPORT_WRITES"):
        for rel in os.environ["FAKE_IMPORT_WRITES"].split(","):
            os.makedirs(os.path.dirname(rel), exist_ok=True)
            open(rel, "w").close()
    sys.exit(0)
if os.environ.get("FAKE_HANG"):
    time.sleep(600)
names = args[args.index("--") + 1:] if "--" in args else []
if not names:
    names = sorted(f[:-3] for f in os.listdir("tests") if f.startswith("test_") and f.endswith(".gd"))
skip = set(filter(None, os.environ.get("TEST_SKIP", "").split(",")))
names = [n for n in names if n not in skip]
failed = 0
for name in names:
    print("== " + name, flush=True)
    if name == os.environ.get("FAKE_FAIL"):
        print("FAIL " + name + ": broken", flush=True)
        failed += 1
print("%d/%d passed" % (len(names) - failed, len(names)), flush=True)
'''


class KitTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.project = self.tmp / "game"
        (self.project / "tests").mkdir(parents=True)
        (self.project / "project.godot").write_text("[application]\n")
        for name in ("test_a", "test_b"):
            (self.project / "tests" / f"{name}.gd").write_text("extends RefCounted\n")
        sync.install(self.project)
        self.fake = self.tmp / "godot"
        self.fake.write_text(FAKE_GODOT.format(python=sys.executable))
        self.fake.chmod(0o755)
        self.env = {**os.environ, "GODOT": str(self.fake), "TMPDIR": str(self.tmp),
                    "IMPORT_TRIES": "1", "TEST_NICE": "0"}

    def run_kit(self, *args, env=None, timeout=60):
        # Own process group, killed whole on timeout: a runner regression must not leave a fake Godot behind.
        proc = subprocess.Popen(["bash", "tools/test.sh", *args], cwd=self.project,
                                env={**self.env, **(env or {})}, stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE, text=True, start_new_session=True)
        try:
            out, err = proc.communicate(timeout=timeout)
        except subprocess.TimeoutExpired:
            os.killpg(proc.pid, signal.SIGKILL)
            proc.communicate()
            raise
        return subprocess.CompletedProcess(proc.args, proc.returncode, out, err)

    def test_full_run_with_fewer_suites_than_processes_passes(self):
        # Default full run uses 4 processes; 2 suites used to count 2 empty shards as failures.
        result = self.run_kit()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("2/2 passed", result.stdout)

    def test_failing_suite_fails_the_run(self):
        for jobs in ("1", "4"):
            result = self.run_kit("--jobs", jobs, env={"FAKE_FAIL": "test_b"})
            self.assertEqual(result.returncode, 1, jobs)
            self.assertIn("1/2 passed", result.stdout)

    def test_named_suite_runs_alone(self):
        result = self.run_kit("test_a")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("1/1 passed", result.stdout)

    def test_silent_hang_is_killed_at_the_deadline(self):
        # The old runner blocked on read(), so a Godot that hung without output was never timed out.
        start = time.monotonic()
        result = self.run_kit("--jobs", "1", env={"FAKE_HANG": "1", "SUITE_TIMEOUT": "2"}, timeout=40)
        self.assertLess(time.monotonic() - start, 30)
        self.assertNotEqual(result.returncode, 0)
        log = next(self.tmp.glob("godot-test.*/suite.log")).read_text()
        self.assertIn("timed out after 2 s", log)

    def test_missing_import_fails_without_a_command_executable(self):
        # Linux has no /usr/bin/command; "xargs -0 command grep" then matched nothing and the check passed.
        bin_dir = self.tmp / "bin"
        bin_dir.mkdir()
        for tool in ("bash", "find", "xargs", "grep", "wc", "tr", "perl", "python3", "mktemp", "cat",
                     "rm", "mv", "sort", "head", "tail", "awk", "nice", "dirname", "sleep", "kill", "env"):
            found = shutil.which(tool)
            if found:
                (bin_dir / tool).symlink_to(found)
        (self.project / "icon.png.import").write_text('dest_files=["res://.godot/imported/icon.ctex"]\n')
        result = self.run_kit("--jobs", "1", env={"PATH": str(bin_dir)})
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("import did not complete", result.stderr)
        fixed = self.run_kit("--jobs", "1", env={"PATH": str(bin_dir),
                                                 "FAKE_IMPORT_WRITES": ".godot/imported/icon.ctex"})
        self.assertEqual(fixed.returncode, 0, fixed.stdout + fixed.stderr)

    def test_unchanged_project_skips_the_import(self):
        calls = self.tmp / "calls"
        env = {"FAKE_CALLS": str(calls)}
        (self.project / ".godot").mkdir()
        self.assertEqual(self.run_kit("--import-only", env=env).returncode, 0)
        self.assertEqual(self.run_kit("--import-only", env=env).returncode, 0)
        self.assertEqual(calls.read_text().count("import"), 1)
        self.assertEqual(self.run_kit("--import-only", env={**env, "FORCE_IMPORT": "1"}).returncode, 0)
        (self.project / "new.tres").write_text("[gd_resource]\n")
        self.assertEqual(self.run_kit("--import-only", env=env).returncode, 0)
        self.assertEqual(calls.read_text().count("import"), 3)

    def test_fast_skips_listed_slow_suites_and_works_without_the_list(self):
        self.assertIn("2/2 passed", self.run_kit("--fast").stdout)
        (self.project / "tests/slow_suites.txt").write_text("# slow\ntest_b\n")
        result = self.run_kit("--fast")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("1/1 passed", result.stdout)

    def test_passing_run_leaves_no_log_folder(self):
        self.assertEqual(self.run_kit().returncode, 0)
        self.assertEqual(list(self.tmp.glob("godot-test.*")), [])

    def test_kit_env_names_the_temp_folders(self):
        (self.project / "tools/kit.env").write_text("KIT_NAME=mygame\n")
        self.run_kit(env={"FAKE_FAIL": "test_a"})
        self.assertEqual(len(list(self.tmp.glob("mygame-test.*"))), 1)


class SweepTests(unittest.TestCase):
    def test_removes_only_this_runs_prefixed_entries(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            marker = folder / "started"
            marker.touch()
            for name in ("mygame-save-4242-7", "mygame-bindings-4242.json", "mygame-save-42420",
                         "other-save-4242", "mygame-save-999"):
                (folder / name).mkdir() if "." not in name else (folder / name).touch()
            script = ROOT / "kit/godot/tools/ci/sweep_tmp.py"
            out = subprocess.run([sys.executable, str(script), "--prefix", "mygame-", "--newer", str(marker),
                                  "--dir", tmp, "4242"], capture_output=True, text=True, check=True)
            self.assertEqual(out.stdout.strip(), "2")
            self.assertEqual(sorted(p.name for p in folder.iterdir()),
                             ["mygame-save-42420", "mygame-save-999", "other-save-4242", "started"])
            # A prefix this short would match other programs' files: nothing is removed.
            out = subprocess.run([sys.executable, str(script), "--prefix", "m", "--newer", str(marker),
                                  "--dir", tmp, "999"], capture_output=True, text=True, check=True)
            self.assertEqual(out.stdout.strip(), "0")


class SyncTests(unittest.TestCase):
    def setUp(self):
        quiet = contextlib.redirect_stdout(io.StringIO())
        quiet.__enter__()
        self.addCleanup(quiet.__exit__, None, None, None)
        err = contextlib.redirect_stderr(io.StringIO())
        err.__enter__()
        self.addCleanup(err.__exit__, None, None, None)
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.project = Path(tmp.name)
        (self.project / "project.godot").write_text("")

    def test_check_reports_missing_changed_and_not_executable(self):
        self.assertEqual(sync.main(["check", str(self.project)]), 1)
        sync.install(self.project)
        self.assertEqual(sync.main(["check", str(self.project)]), 0)
        (self.project / "tools/lint.sh").write_text("#!/bin/sh\n")
        (self.project / "tools/shot.sh").chmod(0o644)
        states = {r["file"]: r["state"] for r in sync.check(self.project)}
        self.assertEqual(states["tools/lint.sh"], "changed")
        self.assertEqual(states["tools/shot.sh"], "not_executable")
        self.assertEqual(states["tools/test.sh"], "ok")
        self.assertEqual(sorted(sync.install(self.project)), ["tools/lint.sh", "tools/shot.sh"])
        self.assertEqual(sync.main(["check", str(self.project)]), 0)

    def test_project_settings_and_readme_are_not_kit_files(self):
        names = [str(p) for p in sync.kit_files()]
        self.assertNotIn("README.md", names)
        self.assertNotIn("tools/kit.env", names)
        self.assertIn("tools/test.sh", names)

    def test_refuses_a_folder_that_is_not_a_godot_project(self):
        (self.project / "project.godot").unlink()
        self.assertEqual(sync.main(["check", str(self.project)]), 2)


if __name__ == "__main__":
    unittest.main()
