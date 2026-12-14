#!/usr/bin/env bash
# Shared Godot kit file: edit it in godot-agent-harness kit/godot/, never in a game repo
# (tools/kit/sync.py check fails on any drift). Per-project settings go in tools/kit.env.
#
# Import the project, then run the headless suite. Use this instead of calling godot directly.
#
# Why a script: on a fresh worktree Godot 4.7 can segfault halfway through --import (seen
# reimporting a font) and still leave a .godot/ behind. The suite then runs against
# missing assets and logs the same error millions of times, which looks like a hang (10+ min,
# 9 GB log). This script checks every imported file exists, retries the import, and caps the
# suite's run time and log size so a broken run fails fast.
#
#   tools/test.sh              # import, then run all suites
#   tools/test.sh test_shop test_i18n   # only these suites (seconds, not minutes)
#   tools/test.sh --fast       # every suite except the slow ones in tests/slow_suites.txt (optional file)
#   tools/test.sh --jobs 4     # the same suites split over 4 Godot processes (TEST_JOBS=4 also works)
#                              # a full run (no suites named) uses 4 by default; --jobs 1 for one process
#                              # before a merge: the full run, never --fast
#   tools/test.sh --save-weights   # a full run that then rewrites tests/suite_weights.tsv from its timings
#   tools/test.sh --import-only
#   FORCE_IMPORT=1 tools/test.sh   # import even when nothing it reads changed
#   GODOT=~/godot/godot tools/test.sh
#
# Contract with tests/run_tests.gd: it prints "== <suite>" before each suite and "<passed>/<total> passed"
# last, runs only the suites named after "--", and drops the suites listed in TEST_SKIP (comma-separated).
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
# Per-project settings (KIT_NAME, KIT_LINT_DIRS); absent = defaults below.
# shellcheck disable=SC1091
[ -f tools/kit.env ] && . tools/kit.env

GODOT="${GODOT:-godot}"
IMPORT_TRIES="${IMPORT_TRIES:-3}"
SUITE_TIMEOUT="${SUITE_TIMEOUT:-600}"    # seconds for each Godot process, hung or not
LOG_CAP_BYTES="${LOG_CAP_BYTES:-50000000}"
# The machine is shared with other projects and agents: Godot runs at lower priority (TEST_NICE=0 turns it off).
TEST_NICE="${TEST_NICE:-10}"
KIT_NAME="${KIT_NAME:-godot}"
LOG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/$KIT_NAME-test.XXXXXX")"

# Every run used to leave its log folder here and, when a run timed out or was killed,
# the save folders its suites made (28,000 folders had piled up in one game's temp folders). On the way out:
# the save folders of this run's Godot processes are removed (tools/ci/sweep_tmp.py; tests/run_tests.gd
# only gets to clear its own when it ends normally), and the log folder goes too when everything passed.
# A failed run keeps its log; KEEP_TEST_LOG=1 keeps it always.
KEEP_LOG="${KEEP_TEST_LOG:-}"
finish() {
	local code=$? pids
	trap - EXIT INT TERM
	pids="$(cat "$LOG_DIR"/*.pid 2>/dev/null | tr '\n' ' ')"
	if [ "$code" -ge 128 ]; then
		# Interrupted: the suites' Godot processes must not run on with nobody reading them.
		# shellcheck disable=SC2086
		[ -n "$pids" ] && kill $pids 2>/dev/null
		wait 2>/dev/null
	fi
	# shellcheck disable=SC2086
	[ -n "$pids" ] && python3 tools/ci/sweep_tmp.py --prefix "$KIT_NAME-" --newer "$LOG_DIR/started" \
		--dir /tmp --dir "${TMPDIR:-/tmp}" $pids >/dev/null
	if [ "$code" -eq 0 ] && [ -z "$KEEP_LOG" ]; then
		rm -rf "$LOG_DIR"
	fi
	exit "$code"
}
: >"$LOG_DIR/started"
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Every dest_files entry in a *.import file must exist under .godot/imported.
# Plain grep after xargs: "command" is a shell builtin with no executable on Linux, so
# "xargs -0 command grep" found nothing there and the check always reported 0 missing.
missing_imports() {
	find . -name '*.import' -not -path './.godot/*' -print0 \
		| xargs -0 grep -h '^dest_files=' \
		| command grep -o 'res://[^"]*' \
		| while read -r res; do [ -e "./${res#res://}" ] || echo "$res"; done
}

# Godot's own log goes next to the suite log (--log-file), not into the player's save folder
# (user://logs under the game's user folder), so a test run leaves nothing there.

# Kills the command after $1 seconds. Perl ships on macOS and Ubuntu; coreutils timeout does not on macOS.
with_timeout() {
	local secs="$1"; shift
	perl -e 'alarm shift; exec @ARGV' "$secs" "$@"
}

# An import with nothing to do still costs a Godot start and a full scan (~60 s on a loaded machine).
# The stamp covers what an import reads: every file Godot imports or loads as a resource (path, size,
# mtime) and every script's path + class_name line (a new or renamed class needs the import's class
# cache; editing a script body does not). Same stamp as the last good import and nothing missing ->
# the import is skipped. FORCE_IMPORT=1 forces it.
STAMP=".godot/$KIT_NAME-import.stamp"
import_stamp() {
	python3 - <<'PY'
import hashlib, os, re
h = hashlib.sha256()
skip_dirs = {".godot", ".git", "build", "shots", "docs"}
plain = (".md", ".json", ".tsv", ".txt", ".sh", ".py", ".mjs", ".pid", ".env")
class_re = re.compile(rb"^class_name[ \t]+\S+", re.M)
for root, dirs, files in os.walk("."):
    dirs[:] = sorted(d for d in dirs if d not in skip_dirs)
    for name in sorted(files):
        path = os.path.join(root, name)
        if name.endswith(".gd"):
            with open(path, "rb") as f:
                found = class_re.search(f.read())
            h.update(path.encode() + b"|" + (found.group(0) if found else b"") + b"\n")
        elif not name.endswith(plain):
            st = os.stat(path)
            h.update(f"{path}|{st.st_size}|{int(st.st_mtime)}\n".encode())
print(h.hexdigest())
PY
}

import_project() {
	local try missing stamp
	stamp="$(import_stamp)"
	if [ -z "${FORCE_IMPORT:-}" ] && [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$stamp" ] \
		&& [ "$(missing_imports | wc -l | tr -d ' ')" = 0 ]; then
		return 0
	fi
	for ((try = 1; try <= IMPORT_TRIES; try++)); do
		with_timeout 600 nice -n "$TEST_NICE" "$GODOT" --headless --path . --log-file "$LOG_DIR/import.godot.log" --import >"$LOG_DIR/import.log" 2>&1
		missing="$(missing_imports | wc -l | tr -d ' ')"
		if ! command grep -q 'Program crashed' "$LOG_DIR/import.log" && [ "$missing" = 0 ]; then
			import_stamp >"$STAMP"
			return 0
		fi
		echo "import try $try: crashed or $missing imported files missing; clearing .godot and retrying" >&2
		rm -rf .godot
	done
	echo "FAIL import did not complete after $IMPORT_TRIES tries (log: $LOG_DIR/import.log)" >&2
	return 1
}

# Flags come first; what is left names suites.
JOBS="${TEST_JOBS:-}"
FAST=0
SAVE_WEIGHTS=0
while [ $# -gt 0 ]; do
	case "$1" in
		--fast) FAST=1; shift ;;
		--jobs) JOBS="${2:-1}"; shift 2 ;;
		--save-weights) SAVE_WEIGHTS=1; shift ;;
		*) break ;;
	esac
done
# One process took 8-10 minutes for a large game's full gate; four take about a third of that.
# Four is also about the most one project should run at once on a machine shared with other projects.
# Named suites stay in one process.
if [ -z "$JOBS" ]; then
	if [ $# -eq 0 ]; then JOBS=4; else JOBS=1; fi
fi
case "$JOBS" in *[!0-9]*|0) JOBS=1 ;; esac
SLOW_LIST=tests/slow_suites.txt
WEIGHTS=tests/suite_weights.tsv
if [ "$FAST" = 1 ] && [ -f "$SLOW_LIST" ]; then
	TEST_SKIP="$(command grep -v '^#' "$SLOW_LIST" | tr -s '\n' ',')"
	export TEST_SKIP
fi

# Imports whenever anything the import reads changed (see import_stamp), so new assets are always picked up.
import_project || exit 1
[ "${1:-}" = "--import-only" ] && exit 0

# Runs the suites named after the two paths (all when none) and writes the log and the timings.
# Line-buffered PTY, so the time of each suite is measured as it runs.
run_suites() {
python3 - "$SUITE_TIMEOUT" "$LOG_CAP_BYTES" "$1" "$2" nice -n "$TEST_NICE" "$GODOT" --headless --path . --log-file "$1.godot.log" -s tests/run_tests.gd -- "${@:3}" <<'EOF'
import pty, os, sys, time, re, select, signal

timeout = int(sys.argv[1])
log_cap = int(sys.argv[2])
log_path = sys.argv[3]
timing_path = sys.argv[4]
cmd = sys.argv[5:]

master, slave = pty.openpty()
pid = os.fork()
if pid == 0:
    os.close(master)
    os.dup2(slave, 1)
    os.dup2(slave, 2)
    os.close(slave)
    os.execvp(cmd[0], cmd)
    sys.exit(1)

os.close(slave)
# tools/test.sh sweeps this process's temp folders when the run ends, however it ends.
with open(log_path + ".pid", "w") as pid_f:
    pid_f.write(f"{pid}\n")

start_time = time.time()
current_suite = ""
suite_start = start_time
records = []
bytes_written = 0
line_buf = ""
deadline = start_time + timeout

timed_out = False
with open(log_path, "wb") as log_f:
    while True:
        # Wait for output at most until the deadline: a blocking read never returned from a
        # Godot that hung without printing, so the timeout never fired.
        left = deadline - time.time()
        if left <= 0:
            timed_out = True
            break
        try:
            ready, _, _ = select.select([master], [], [], min(left, 1.0))
        except InterruptedError:
            continue
        if not ready:
            continue
        try:
            raw = os.read(master, 1024)
            if not raw:
                break
            raw_clean = raw.replace(b"\r\n", b"\n").replace(b"\r", b"")
            bytes_written += len(raw_clean)
            if bytes_written <= log_cap:
                log_f.write(raw_clean)
                log_f.flush()
            text = raw_clean.decode("utf-8", errors="replace")
            line_buf += text
            while "\n" in line_buf:
                line, line_buf = line_buf.split("\n", 1)
                line = line.strip("\r")
                match = re.match(r"^==\s+(\S+)", line)
                if match:
                    now = time.time()
                    if current_suite:
                        elapsed = now - suite_start
                        records.append((current_suite, elapsed))
                    current_suite = match.group(1)
                    suite_start = now
        except OSError:
            break

    if current_suite:
        elapsed = time.time() - suite_start
        records.append((current_suite, elapsed))

    if timed_out:
        log_f.write(f"\nFAIL suite run timed out after {timeout} s (SUITE_TIMEOUT)\n".encode())
    try:
        os.kill(pid, signal.SIGTERM)
    except OSError:
        pass
    # A Godot that ignores SIGTERM is killed after 5 s instead of holding the run open.
    for _ in range(50):
        try:
            if os.waitpid(pid, os.WNOHANG)[0]:
                break
        except OSError:
            break
        time.sleep(0.1)
    else:
        try:
            os.kill(pid, signal.SIGKILL)
            os.waitpid(pid, 0)
        except OSError:
            pass

    records.sort(key=lambda x: x[1], reverse=True)
    with open(timing_path, "w") as tf:
        for name, dur in records:
            tf.write(f"{name}\t{dur:.2f}\n")

    log_f.write(b"\n--- Top 10 slowest suites ---\n")
    for i, (name, dur) in enumerate(records[:10]):
        log_f.write(f"{i+1:2d}. {name:<35} {dur:6.2f}s\n".encode("utf-8"))
EOF
}

if [ "$JOBS" -gt 1 ] && [ $# -eq 0 ]; then
	# One Godot process per group. Suites are dealt out heaviest first to the lightest group
	# (weights in tests/suite_weights.tsv), so the groups finish at about the same time and
	# together run every suite exactly once.
	groups="$(python3 - "$JOBS" "$WEIGHTS" "${TEST_SKIP:-}" <<'PY'
import os, sys
jobs = int(sys.argv[1])
weights = {}
if os.path.exists(sys.argv[2]):
    for line in open(sys.argv[2]):
        if line.strip() and not line.startswith("#"):
            name, seconds = line.split("\t")
            weights[name] = float(seconds)
skipped = {name for name in sys.argv[3].split(",") if name}
suites = sorted(f[:-3] for f in os.listdir("tests") if f.startswith("test_") and f.endswith(".gd"))
suites = [s for s in suites if s not in skipped]
loads = [0.0] * jobs
groups = [[] for _ in range(jobs)]
for suite in sorted(suites, key=lambda s: (-weights.get(s, 1.0), s)):
    lightest = loads.index(min(loads))
    groups[lightest].append(suite)
    loads[lightest] += weights.get(suite, 1.0)
for group in groups:
    print(" ".join(group))
PY
)"
	shard=0
	while IFS= read -r group; do
		shard=$((shard + 1))
		[ -z "$group" ] && { echo "0/0 passed" >"$LOG_DIR/suite.$shard.log"; continue; }
		# shellcheck disable=SC2086
		run_suites "$LOG_DIR/suite.$shard.log" "$LOG_DIR/timings.$shard.tsv" $group &
	done <<<"$groups"
	wait
	# Fewer suites than processes: $(...) drops the trailing empty groups, so count the shards started.
	JOBS="$shard"
	passed=0
	total=0
	for ((shard = 1; shard <= JOBS; shard++)); do
		line="$(command grep -E '^[0-9]+/[0-9]+ passed$' "$LOG_DIR/suite.$shard.log" | tail -1)"
		if [ -z "$line" ]; then
			echo "FAIL shard $shard/$JOBS gave no summary line (timed out, crashed or hit the log cap): $LOG_DIR/suite.$shard.log"
			total=$((total + 1))
			continue
		fi
		passed=$((passed + ${line%%/*}))
		rest="${line#*/}"
		total=$((total + ${rest%% *}))
	done
	cat "$LOG_DIR"/suite.*.log >"$LOG_DIR/suite.log"
	cat "$LOG_DIR"/timings.*.tsv >"$LOG_DIR/timings.tsv" 2>/dev/null
	command grep -vE '^[0-9]+/[0-9]+ passed$' "$LOG_DIR/suite.log" >"$LOG_DIR/suite.tmp" && mv "$LOG_DIR/suite.tmp" "$LOG_DIR/suite.log"
	echo "$passed/$total passed" >>"$LOG_DIR/suite.log"
else
	# In the background and waited for, like the shards above: bash runs the INT/TERM trap only
	# between commands, so a foreground suite would hold a stop request until it had finished.
	run_suites "$LOG_DIR/suite.log" "$LOG_DIR/timings.tsv" "$@" &
	wait
fi

command grep -E '^FAIL' "$LOG_DIR/suite.log" | head -50
[ "$FAST" = 1 ] && echo "fast run: skipped $(command grep -vc '^#' "$SLOW_LIST" 2>/dev/null || echo 0) slow suites ($SLOW_LIST); run without --fast before a merge"
summary="$(command grep -E '^[0-9]+/[0-9]+ passed$' "$LOG_DIR/suite.log" | tail -1)"
script_errors="$(command grep -c 'SCRIPT ERROR' "$LOG_DIR/suite.log")"
# A passing run with no script error has nothing to read: its log folder is removed on the way out.
log_note="Log: $LOG_DIR/suite.log"
if [ -n "$summary" ] && [ "${summary%%/*}/${summary%%/*} passed" = "$summary" ] && [ "$script_errors" = 0 ] && [ -z "$KEEP_LOG" ]; then
	log_note="Log removed (all passed; KEEP_TEST_LOG=1 keeps it)"
else
	KEEP_LOG=1
fi
echo "${summary:-no summary line (timed out, crashed or hit the log cap)}, $script_errors SCRIPT ERROR. $log_note"
if [ -s "$LOG_DIR/timings.tsv" ]; then
	echo "Slowest suites:"
	sort -k2 -rn "$LOG_DIR/timings.tsv" | head -10 | awk '{printf "  %-35s %6.2fs\n", $1, $2}'
fi

# Stale weights put a quarter more work on one process than the
# lightest, and the run waits for the slowest. A full green run can refresh them from its own timings.
green="${summary%%/*}"
if [ "$SAVE_WEIGHTS" = 1 ] && [ $# -eq 0 ] && [ "$FAST" = 0 ] && [ -n "$summary" ] && [ "$summary" = "$green/$green passed" ] && [ -s "$LOG_DIR/timings.tsv" ]; then
	{
		command grep '^#' "$WEIGHTS" 2>/dev/null
		sort -k2 -rn "$LOG_DIR/timings.tsv" | awk -F'\t' '$2 >= 5 { sub(/\.gd$/, "", $1); printf "%s\t%.0f\n", $1, $2 }'
	} >"$LOG_DIR/weights.tsv"
	mv "$LOG_DIR/weights.tsv" "$WEIGHTS"
	echo "$WEIGHTS rewritten from this run's timings"
fi

if [ -z "$summary" ]; then
	exit 1
fi
passed="${summary%%/*}"
rest="${summary#*/}"
total="${rest%% *}"
[ "$passed" = "$total" ]
