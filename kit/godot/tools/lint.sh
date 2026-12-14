#!/usr/bin/env bash
# Shared Godot kit file: edit it in godot-agent-harness kit/godot/, never in a game repo
# (tools/kit/sync.py check fails on any drift). Per-project settings go in tools/kit.env.
#
# Run the same pinned gdlint as CI. Installs it once into a cache venv, so agents never
# need gdtoolkit on PATH and never lint with a different version than CI.
#
#   tools/lint.sh              # lint everything CI lints
#   tools/lint.sh --changed    # .gd files changed vs origin/main (+ staged, unstaged, untracked), while you work
#   tools/lint.sh a.gd b.gd    # lint only these files (the pre-commit hook uses this)
#   GDLINT_VENV=/tmp/gdlint tools/lint.sh   # venv somewhere else (CI)
set -euo pipefail

cd "$(dirname "$0")/.."
# shellcheck disable=SC1091
if [ -f tools/kit.env ]; then
	. tools/kit.env
fi
KIT_NAME="${KIT_NAME:-godot}"
KIT_LINT_DIRS="${KIT_LINT_DIRS:-scripts scenes components tests tools}"
VENV="${GDLINT_VENV:-${XDG_CACHE_HOME:-$HOME/.cache}/$KIT_NAME-gdlint}"
REQS=tools/ci/requirements.txt

if [ ! -x "$VENV/bin/gdlint" ] || ! cmp -s "$REQS" "$VENV/requirements.txt"; then
	python3 -m venv "$VENV"
	"$VENV/bin/pip" install -q --disable-pip-version-check -r "$REQS"
	cp "$REQS" "$VENV/requirements.txt"
fi

# tests/run_tests.gd discovers suites on disk; a hand-listed suite array is the old merge-conflict hotspot.
if grep -qE 'res://tests/test_|\bSUITES\b' tests/run_tests.gd; then
	echo "tests/run_tests.gd must not list suites by hand (it auto-discovers tests/test_*.gd)" >&2
	exit 1
fi

changed_files() {
	local base
	base="$(git merge-base HEAD origin/main 2>/dev/null || git merge-base HEAD main 2>/dev/null || git rev-parse HEAD)"
	{
		git diff --name-only --diff-filter=ACMR "$base" -- '*.gd'
		git diff --name-only --diff-filter=ACMR --cached -- '*.gd'
		git ls-files --others --exclude-standard -- '*.gd'
	} | sort -u | grep -v '^addons/' | while read -r f; do [ -f "$f" ] && echo "$f"; done
}

if [ "${1:-}" = "--changed" ]; then
	files=()
	while IFS= read -r f; do files+=("$f"); done < <(changed_files)
	if [ "${#files[@]}" -eq 0 ]; then
		echo "lint: no changed .gd files"
		exit 0
	fi
	"$VENV/bin/gdlint" "${files[@]}"
elif [ "$#" -gt 0 ]; then
	"$VENV/bin/gdlint" "$@"
else
	# Only the folders this project has: find fails on a missing one, and pipefail would fail the lint.
	dirs=()
	for d in $KIT_LINT_DIRS; do
		if [ -d "$d" ]; then
			dirs+=("$d")
		fi
	done
	if [ "${#dirs[@]}" -eq 0 ]; then
		echo "lint: none of KIT_LINT_DIRS exist ($KIT_LINT_DIRS)" >&2
		exit 1
	fi
	# One gdlint over every file of a large game took 11-16 s; four at once take a third.
	# xargs exits non-zero when any batch has a problem, and every problem is still printed.
	find "${dirs[@]}" -name '*.gd' -print0 \
		| xargs -0 -r -n 60 -P 4 "$VENV/bin/gdlint"
fi
