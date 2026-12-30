"""What the GitHub workflows must keep: one check to wait for, a limit on every job, and no costly machine that starts by itself."""
from pathlib import Path
import re
import unittest

FOLDER = Path(__file__).resolve().parents[2] / ".github/workflows"


def jobs(text):
    """Name -> body of every job. Only the block style of this repository is understood; anything else fails."""
    body = text.split("\njobs:\n")[1]
    parts = re.split(r"(?m)^  ([\w-]+):\n", body)
    assert all(line.startswith(("  #", "    ")) or not line for line in "".join(parts[::2]).splitlines()), "unknown layout"
    return dict(zip(parts[1::2], parts[2::2]))


class WorkflowFiles(unittest.TestCase):
    def test_merge_gate_needs_every_other_job(self):
        all_jobs = jobs((FOLDER / "tests.yml").read_text(encoding="utf-8"))
        gate = all_jobs.pop("merge-gate", "")
        self.assertTrue(gate, "tests.yml has no job merge-gate")
        needs = re.search(r"(?m)^    needs: \[(.+)\]$", gate)
        self.assertEqual(set(needs[1].split(", ")), set(all_jobs))
        self.assertRegex(gate, r"(?m)^    if: always\(\)$")
        self.assertIn("""      - env:
          RESULTS: ${{ join(needs.*.result, ' ') }}
        run: |
          echo "$RESULTS"
          for result in $RESULTS; do test "$result" = success; done
""", gate)

    def test_every_job_runs_its_command(self):
        """merge-gate only reads that the other jobs passed."""
        all_jobs = jobs((FOLDER / "tests.yml").read_text(encoding="utf-8"))
        for name, command in {"shard": "tools/test.sh", "lint": 'GDLINT_VENV="$RUNNER_TEMP/gdlint" tools/lint.sh',
                              "tooling": "python3 tools/harness.py check tooling typescript docs"}.items():
            self.assertRegex(all_jobs[name], r"(?m)^      (- |  )run: " + re.escape(command) + "$", name)
            self.assertNotRegex(all_jobs[name], r"(?m)^      (- |  )if:", name)

    def test_every_job_has_a_time_limit(self):
        for file in sorted(FOLDER.iterdir()):
            for name, job in jobs(file.read_text(encoding="utf-8")).items():
                self.assertEqual(len(re.findall(r"(?m)^    timeout-minutes: [1-9]\d?$", job)), 1, f"{file.name}: {name}")

    def test_only_linux_starts_by_itself(self):
        for name, job in jobs((FOLDER / "tests.yml").read_text(encoding="utf-8")).items():
            machine = re.search(r"(?m)^    runs-on: (.+)$", job)[1]
            if name == "tooling":
                self.assertEqual(machine, "${{ matrix.os }}")
                self.assertIn("""        os: ${{ fromJSON(github.event_name == 'workflow_dispatch' && '["ubuntu-latest", "macos-latest"]' || '["ubuntu-latest"]') }}\n""", job)
            else:
                self.assertEqual(machine, "ubuntu-latest", name)

    def test_no_failure_is_hidden(self):
        for file in FOLDER.iterdir():
            self.assertNotRegex(file.read_text(encoding="utf-8"), r"continue-on-error|\|\| *true")


if __name__ == "__main__":
    unittest.main()
