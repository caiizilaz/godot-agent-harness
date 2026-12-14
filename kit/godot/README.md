# Shared Godot kit

One source for the tools that several Godot games copy into their own `tools/` folder.
Fix a bug here once, then `install` it into every game; `check` fails in any game whose copy drifted.

| File | What it does |
|---|---|
| `tools/test.sh` | Imports the project (retries a crashed import, checks every imported file exists, skips the import when nothing it reads changed), then runs `tests/run_tests.gd` in up to 4 processes with a time limit and a log-size cap per process. |
| `tools/lint.sh` | Pinned gdlint from `tools/ci/requirements.txt` in a cached venv; `--changed` lints only what you touched. |
| `tools/shot.sh` | Runs a scene in a real window, saves a PNG, fails on runtime errors, a missing PNG or a blank frame. |
| `tools/ci/sweep_tmp.py` | Removes the temp folders a killed or timed-out run left behind. |

`harness.py` (the config-driven runner in this repo) is the newer way to run checks.
This kit is for games that already use `tools/test.sh`-style scripts and want one shared copy.

## Use it in a game

```sh
python3 <harness>/tools/kit/sync.py install ../my-game   # copy the kit files
python3 <harness>/tools/kit/sync.py check ../my-game     # exit 1 if any copy differs
```

Then review `git diff` in the game and commit there. Never edit a kit file inside a game:
change it here, run `python3 -m unittest tools/tests/test_kit.py` and `python3 tools/kit/smoke.py`, then install again.

The game provides, and the kit never overwrites:

- `tools/kit.env` (optional): `KIT_NAME=mygame` names the temp folders, the import stamp and the lint venv
  (default `godot`); `KIT_LINT_DIRS="scripts scenes tests tools"` sets what a full lint covers.
- `tools/ci/requirements.txt` with the pinned `gdtoolkit`.
- `tests/run_tests.gd`: prints `== <suite>` before each suite and `<passed>/<total> passed` last,
  runs only the suites named after `--`, and drops the ones in `TEST_SKIP` (comma-separated).
- `tools/godot/capture.gd` for `shot.sh`: prints `CAPTURE_OK` once the PNG is saved, `CAPTURE_FAIL` otherwise.
- Optional `tests/slow_suites.txt` (skipped by `--fast`) and `tests/suite_weights.tsv` (balances the processes).

## Environment

`GODOT` (engine path) · `SUITE_TIMEOUT` (seconds per process, default 600) · `LOG_CAP_BYTES` (default 50 MB) ·
`IMPORT_TRIES` (default 3) · `FORCE_IMPORT=1` · `TEST_JOBS` / `--jobs` · `TEST_NICE` (default 10, `0` = normal priority) ·
`KEEP_TEST_LOG=1` (keep the log of a passing run) · `GDLINT_VENV` (lint venv path) · `SHOT_RES` (default 1920x1080).

## Fixed here compared with the copies games had (2026-12)

- The missing-import check found nothing on Linux (`xargs -0 command grep`: Linux has no `command` executable),
  so a broken import passed there. Regression test: `test_missing_import_fails_without_a_command_executable`.
- A Godot process that hung without printing was never timed out: the runner blocked on `read()` and only
  checked the deadline between outputs. Regression test: `test_silent_hang_is_killed_at_the_deadline`.
- A full run with fewer suites than processes counted the empty processes as failures.
  Regression test: `test_full_run_with_fewer_suites_than_processes_passes`.
