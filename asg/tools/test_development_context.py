"""Run with python3 -B asg/tools/test_development_context.py from the repository root."""

import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest

import development_context as ctx


SAMPLE = """## Coding engine development phase
Apply the current priorities.
| ID | Capability | Priority | Initial dependency | Acceptance evidence |
| CE01 | Loop | P0 | Local journal | Preserve operations |
| CE02 | Roles | P1 | CE01 | Isolate work |
### Existing requirements and implementation gaps
## Completion and selection rules
Resume existing work.
### Current local development model
Obsolete model reference
### Owner-authorized implementation and platform-validation separation — date
Separate live acceptance.
### Owner priority and pending tracking — date
Keep platform work pending.
| old tracking table |
### Owner-authorized coordinated development — date
Check the lease.
## Ordered feature queue
- [x] F01 Done
- [ ] F22 Pending
  - Scope: catalog
  - Acceptance: retain selection
  - Validation: run tests
- [ ] F23 Final
## Post-current-queue marketplace and universal work — date
**Selection gate:** wait for prerequisites
**Execution order:** resolve dependencies
### Child feature ledger
- [ ] F25 Gated
  **Acceptance:** explicit
## Adding new tasks
Deduplicate first.
## History
""" + "historical entry\n" * 12 + "new requirement evidence\n"


def docs(requirements=SAMPLE):
    return {ctx.REQ: requirements, ctx.MEMORY: "recent memory", ctx.PROGRESS: "recent progress"}


class OverviewTest(unittest.TestCase):
    def test_only_collapse_exact_repeats(self):
        row = "receipts " * 16
        data = docs()
        data[ctx.MEMORY] = row
        data[ctx.PROGRESS] = row + "\n" + row + "changed"
        result = ctx.render("test", data)
        self.assertIn("L1 = AGENT_MEMORY.md:L1", result)
        self.assertIn("changed", result)

    def test_engine(self):
        result = ctx.render("test", docs(), "CE02")
        self.assertIn("Isolate work", result)
        self.assertNotIn("Preserve operations", result)
        with self.assertRaises(ValueError):
            ctx.render("test", docs(), "CE03")
        with self.assertRaises(ValueError):
            ctx.render("test", docs(SAMPLE.replace("CE02", "CE01")))

    def test_refresh_includes_evidence_and_changed_rules(self):
        key = ctx.render("test", docs()).split("Overview key ")[1].split()[0]
        refresh = ctx.render("test", docs(SAMPLE + "latest entry"), since=key)
        self.assertIn("latest entry", refresh)
        self.assertNotIn("Keep platform work pending", refresh)
        changed = ctx.render("test", docs(SAMPLE.replace("F22 Pending", "F22 Blocked")), since=key)
        self.assertIn("F22 Blocked", changed)

    def test_queue_rules_and_recent_evidence(self):
        result = ctx.render("test", docs())
        for phrase in ("F22 Pending", "F23 Final", "Check the lease", "Selection gate",
                       "Deduplicate first", "new requirement evidence", "recent memory", "recent progress"):
            self.assertIn(phrase, result)
        for omitted in ("F25 Gated", "F01 Done", "old tracking table", "Obsolete model"):
            self.assertNotIn(omitted, result)
        self.assertLess(result.index("F22 Pending"), result.index("F23 Final"))

    def test_utf8_budget_and_size_count(self):
        inputs = {k: v + "\n" + "🧭" * 10000 for k, v in docs().items()}
        result = ctx.render("test", inputs)
        self.assertEqual(result.count("[line truncated]"), 3)
        self.assertLessEqual(len(result.encode()), ctx.LIMIT)
        self.assertEqual(int(re.search(r"output\s+(\d+) bytes", result)[1]), len(result.encode()))

    def test_invalid_layout_or_oversize_rules_fail(self):
        for bad in [SAMPLE.replace(title, "-") for title in ctx.HEADINGS] + [
            SAMPLE + ctx.HEADINGS[0], SAMPLE.replace("F23", "F22"),
            SAMPLE.replace("**Selection gate:**", ""), SAMPLE.replace("F23", "unexpected"),
            SAMPLE.replace("Resume existing work.", "x" * ctx.LIMIT),
        ]:
            with self.subTest(bad=bad[:75]), self.assertRaises(ValueError):
                ctx.render("test", docs(bad))

    def test_feature_is_bounded_and_excludes_neighbors(self):
        long = SAMPLE.replace("  - Scope:", "  - old record\n" * 3000 + "  - Scope:")
        result = ctx.render("test", docs(long), "F22")
        self.assertRegex(result, r"F22 L\d+–\d+")
        self.assertIn("Acceptance: retain selection", result)
        self.assertIn("Validation: run tests", result)
        for omitted in ("old record", "F23 Final", "recent memory"):
            self.assertNotIn(omitted, result)
        self.assertIn("Gated child", ctx.render("test", docs(), "F25"))
        with self.assertRaises(ValueError):
            ctx.render("test", docs(), "F99")
        with self.assertRaises(ValueError):
            ctx.render("test", docs(long.replace("Acceptance:", "Note:")), "F22")


class OwnersTest(unittest.TestCase):
    def setUp(self):
        self.row = dict(status="active", task="unit", owner="worker", worktree="/work",
                        expires=42, expired=True, scope=["asg/tools"], requirement="F56")
        self.lock = dict(task="unit", head="a" * 40, base="b" * 40)

    def test_keeps_occupied_slots_and_integration(self):
        rows = [{"status": "released"}, {"status": "reconciled"}] * 2000
        rows += [dict(self.row, extra="omit this"), dict(self.row, task="two", expired=False)]
        data = json.loads(ctx.owners(dict(claims=rows, integration=self.lock)))
        self.assertEqual(data["integration"], self.lock)
        self.assertEqual(data["retired_omitted"], 4000)
        self.assertEqual([x["expired"] for x in data["active"]], [True, False])
        self.assertEqual(data["active"][0]["scope"], ["asg/tools"])
        self.assertNotIn("omit this", str(data))

    def test_rejects_uncertain_ownership(self):
        for bad in [{}, {"claims": []}, dict(claims=[], integration=self.lock),
                    dict(claims=[self.row, self.row], integration=None)]:
            with self.assertRaises(ValueError):
                ctx.owners(bad)
        for change in [dict(status="unknown"), dict(expired=None), dict(scope=[]),
                       dict(scope=["x" * ctx.LIMIT]), dict(expires=float("nan"))]:
            with self.assertRaises(ValueError):
                ctx.owners(dict(claims=[dict(self.row, **change)], integration=None))

    def test_cli_accepts_only_complete_status(self):
        args = [sys.executable, "-B", ctx.__file__, "--owners"]
        for payload in ("", "invalid", '{"claims":[]}'):
            result = subprocess.run(args, input=payload, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(result.stdout, "")
        result = subprocess.run(args, input='{"claims":[],"integration":null}',
                                text=True, capture_output=True, check=True)
        self.assertEqual(json.loads(result.stdout)["active"], [])


class GitTest(unittest.TestCase):
    def test_ref_and_worktree_are_distinct(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp).resolve()

            def git(*args):
                return subprocess.check_output(["git", "-C", str(repo), *args], text=True).strip()

            def run(*args):
                return subprocess.run([sys.executable, "-B", ctx.__file__, "--repo", str(repo), *args],
                                      capture_output=True, text=True)

            git("init", "-q")
            for name, data in docs().items():
                file = repo / name
                file.parent.mkdir(parents=True, exist_ok=True)
                file.write_text(data, encoding="utf-8")
            git("add", "asg")
            git("-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                "-c", "core.hooksPath=/dev/null", "commit", "-qm", "fixture", "--no-gpg-sign")
            (repo / ctx.MEMORY).write_text("local edit", encoding="utf-8")
            status = git("status", "--short")
            committed = run("--ref", "HEAD")
            self.assertEqual(committed.returncode, 0, committed.stderr)
            self.assertIn(git("rev-parse", "HEAD"), committed.stdout)
            self.assertNotIn("local edit", committed.stdout)
            local = run("--ref", "WORKTREE")
            self.assertIn("WORKTREE", local.stdout)
            self.assertIn("local edit", local.stdout)
            for args in ([], ["--ref", "unknown"]):
                self.assertNotEqual(run(*args).returncode, 0)
            self.assertEqual(status, git("status", "--short"))
            (repo / ctx.PROGRESS).unlink()
            self.assertNotEqual(run("--ref", "WORKTREE").returncode, 0)
            self.assertEqual(run("--ref", "HEAD", "--feature", "F22").returncode, 0)


if __name__ == "__main__":
    unittest.main()
