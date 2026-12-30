# Changelog

## Unreleased

Everything merged after 0.2.0: the template hardening (PR #2), the tower-defense example kickoff (PR #3),
the portable-harness overhaul (PR #4, CX-OVERHAUL) and one maintenance fix (CARE-20261213).

### Shared Godot kit (`kit/godot/`)

- Added: one shared copy of `tools/test.sh`, `tools/lint.sh`, `tools/shot.sh` and `tools/ci/sweep_tmp.py` for Godot
  games that use script-style tools. `tools/kit/sync.py install <game>` copies it; `check <game>` fails on drift.
  Per-game settings stay in the game's `tools/kit.env`.
- Fixed in the shared copy: the missing-import check found nothing on Linux; a Godot process that hung without
  output was never timed out; a full run with fewer suites than processes failed. Each has a regression test
  in `tools/tests/test_kit.py`; `tools/kit/smoke.py` (check `kit-godot`) runs the kit with the real Godot.
- Added from a game's copy: the import is skipped when nothing it reads changed (`FORCE_IMPORT=1` forces it);
  Godot runs under `nice` (`TEST_NICE`); `shot.sh` deletes a stale PNG before capturing and its log after a clean one.

### Harness CLI (`tools/harness.py`)

- Added: a failed check prints the last 40 lines of its log, so the reason is readable where the log file is not.
- Added: `inspect`, `doctor` and `check [ids…]` driven by `harness.json` (schema version 1, unknown keys rejected).
  Each check names an adapter, a literal argv, a working directory, a timeout and a log cap.
  `check` writes `results.json` plus one log per check to a fresh temporary directory and exits non-zero
  when a required check did not pass.
- Added: a `command` adapter for any runtime (argv run without a shell) and a `godot` adapter
  (`import`, `test`, `capture`) that checks the exact engine version, imported outputs, the suite summary
  and that a capture produced a new PNG.
- Added: a bounded process runner: process-group timeout and log cap, so a hung or log-flooding run fails
  instead of filling the disk.
- Fixed: a failed import, a non-zero suite exit or a `SCRIPT ERROR` printed after the summary can no longer
  be reported as a pass.
- Fixed: `inspect` and `doctor` no longer create an empty evidence directory; only `check` and `godot` allocate one
  (CARE-20261213, regression test in `tools/tests/test_cli.py`).
- Added: `examples/typescript/` (`--config examples/typescript/harness.json check`) shows the harness without Godot.

### Existing scripts

- Changed: `tools/test.sh` and `tools/shot.sh` are now thin wrappers over `harness.py godot test|capture`;
  their arguments are unchanged. Imported caches are checked without being deleted.
- Changed: `tools/agents/new-worktree.sh` validates the checkout identity and base before reusing a worktree,
  keeps dirty files, and accepts `--offline` (no fetch) and `--skip-import` (non-Godot projects).

### Checks and CI

- Fixed: on macOS the runner crashed with `PermissionError` when a check's processes had all exited before cleanup
  (the kernel answers EPERM for a group of zombies); seen as a one-off failure of `test_missing_import_output`.
- Fixed: the CLI tests left two evidence folders in the system temp folder on every run; they now stay in the test's own folder.
- Added: Python suite `tools/tests/` (47 tests with the kit) for the CLI, config, runner, Godot adapter, workflow and worktree logic.
- Added: `tests/test_repo_docs.gd` fails when a rule file names a path that does not exist or a script agents run
  loses its executable bit (PR #2).
- Added: CI job `tooling` on Ubuntu and macOS runs `harness.py check tooling typescript docs`.
  The overhaul passed every CI job on GitHub on 2026-11-14 (PR #4 and its merge to `main`).
- Added: `tools/docs/check_locales.py` checks that Thai, English and Simplified Chinese guides match in revision
  and command snippets.

### Documentation

- Added: quickstart, migration and rollback, troubleshooting and case-study guides in Thai, English and Simplified Chinese;
  solo and team workflows; role profiles that follow capabilities rather than provider names;
  the adapter contract (`docs/architecture/adapter-contract.md`).
- Added: `benchmarks/` with a reproducible runner-correctness pilot and its protocol. It measures the runner only,
  not agent token or time savings.
- Added: `docs/release-readiness.md`, the overhaul plan and evidence (`docs/overhaul/`), and `website-patch/`,
  a reviewable patch for the separate company website.
- Changed: README rewritten around the harness CLI. Its claim that the template never passed Linux CI was corrected (PR #2).

### Example game

- Added: decision D2 (a simple tower defense as the worked example), task briefs CX-1..5, AG-1 and the board rows (PR #3).

## 0.2.0 (2026-11-05)

- Fixed: the CI workflow read `tools/ci/godot-version.txt` and ran `tools/ci/setup_godot.py`, neither of which was in the template.
  Both are added; `setup_godot.py` checks the SHA-512 of the Godot download.
- Added `tests/test_engine_version.gd`: project settings, CI version file, engine reference and installed editor must agree.
- Board task-id prefixes are one list (`ID_PREFIXES` in `tests/test_status_board.gd`) instead of a regex repeated in two places.
- README: supported platforms, a Thai quick start, how to brief Antigravity and Claude Code, what to do when Actions will not start,
  a case study of the game this came from, and the real problems each piece fixed.
- Added `CONTRIBUTING.md`, this changelog, an issue template, and steps for updating the engine reference.

## 0.1.0 (2026-11-05)

First public version: test runner, lint and pre-commit hook, `tools/shot.sh`, worktree script, board and decision tests,
Godot 4.7 engine reference, agent rule files.
