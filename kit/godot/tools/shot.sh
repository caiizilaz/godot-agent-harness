#!/usr/bin/env bash
# Shared Godot kit file: edit it in godot-agent-harness kit/godot/, never in a game repo
# (tools/kit/sync.py check fails on any drift). The scene side is the project's own
# tools/godot/capture.gd: it prints CAPTURE_OK when the PNG is saved, CAPTURE_FAIL otherwise.
#
# Run a scene in a real window, save a screenshot, and report runtime errors. A change the
# player can see is not done until it was looked at in the running game (CLAUDE.md "Checks");
# headless tests cannot tell a menu drawn off-screen from a correct one.
#
#   tools/shot.sh                                   # main scene -> shots/main.png
#   tools/shot.sh res://scenes/Main.tscn shots/menu.png 3
#   SHOT_RES=1280x720 tools/shot.sh main shots/small.png
#
# Exits non-zero when the scene logs SCRIPT ERROR / ERROR, the PNG is missing, or the frame is
# one flat colour (nothing rendered; checked in capture.gd). Needs a display: run it on your machine, not in CI.
set -uo pipefail

GODOT="${GODOT:-godot}"
scene="${1:-main}"
out="${2:-shots/$(basename "${scene%.tscn}").png}"
wait="${3:-1.5}"
res="${SHOT_RES:-1920x1080}"

cd "$(dirname "$0")/.." || exit 1
mkdir -p "$(dirname "$out")"
tools/test.sh --import-only || exit 1
# Remove a stale PNG first: a failed run must never leave last time's picture looking like this one's.
rm -f "$out"

log="$(mktemp "${TMPDIR:-/tmp}/shot.XXXXXX")"
perl -e 'alarm shift; exec @ARGV' 120 "$GODOT" --path . --resolution "$res" \
	-s tools/godot/capture.gd -- "$scene" "$out" "$wait" >"$log" 2>&1
status=$?

# Count only what the scene logged while it ran: everything after CAPTURE_OK is Godot's
# shutdown noise (leaked resources, allocator pages), not a problem in the game.
errors="$(awk '/CAPTURE_OK/{exit} {print}' "$log" \
	| command grep -E 'SCRIPT ERROR|^ERROR|CAPTURE_FAIL' | sort | uniq -c | sort -rn | head -20)"
if [ -n "$errors" ]; then
	echo "runtime errors (count, message):"
	echo "$errors"
fi
if [ "$status" -ne 0 ] || [ ! -s "$out" ]; then
	echo "FAIL no screenshot (exit $status). Log: $log" >&2
	exit 1
fi
command grep -h 'CAPTURE_OK' "$log"
if [ -n "$errors" ]; then
	echo "Log: $log" >&2
	exit 1
fi
# A clean capture has nothing left to read in its log.
rm -f "$log"
