"""The merge status may only reuse a complete run for the same tree."""

from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
from unittest import TestCase

spec = spec_from_file_location(
    "local_ci", Path(__file__).resolve().parents[2] / "Scripts/local-ci.py"
)
ci = module_from_spec(spec)
spec.loader.exec_module(ci)


class LocalCI(TestCase):
    def setUp(self):
        self.pr = {
            "merged": True,
            "head": {"sha": "head"},
            "base": {"ref": "main"},
            "merge_commit_sha": "merge",
        }
        self.commit = {
            "sha": "merge",
            "parents": [{"sha": "base"}, {"sha": "head"}],
            "commit": {"tree": {"sha": "tree"}},
        }
        self.report = {
            "sha": "head",
            "tree": "tree",
            "jobs": {"apps": 0, "replay": 0, "socket": 0, "docker": 0},
        }
        self.status = {"state": "success", "context": ci.CONTEXT}

    def check(self):
        return ci.check_merge(self.pr, self.commit, "merge", self.report, self.status)

    def test_same_tree(self):
        self.assertEqual(self.check(), "head")

    def test_reject_incomplete_or_stale_results(self):
        for field, value in [
            ("sha", "other"),
            ("tree", "other"),
            ("jobs", {"apps": 0}),
            ("jobs", {**self.report["jobs"], "socket": 1}),
        ]:
            with self.subTest(field=field, value=value), self.assertRaises(SystemExit):
                ci.check_merge(
                    self.pr,
                    self.commit,
                    "merge",
                    {**self.report, field: value},
                    self.status,
                )

    def test_reject_other_parent_or_tip(self):
        for changes in [
            {"sha": "other"},
            {"parents": [{"sha": "base"}]},
            {"parents": [{"sha": "base"}, {"sha": "other"}]},
        ]:
            with self.subTest(changes=changes), self.assertRaises(SystemExit):
                ci.check_merge(
                    self.pr,
                    {**self.commit, **changes},
                    "merge",
                    self.report,
                    self.status,
                )

    def test_reject_unmerged_or_wrong_base(self):
        for changes in [
            {"merged": False},
            {"base": {"ref": "other"}},
            {"merge_commit_sha": "other"},
        ]:
            with self.subTest(changes=changes), self.assertRaises(SystemExit):
                ci.check_merge(
                    {**self.pr, **changes},
                    self.commit,
                    "merge",
                    self.report,
                    self.status,
                )

    def test_reject_missing_failed_or_unrelated_status(self):
        for state in [
            None,
            {**self.status, "state": "failure"},
            {**self.status, "context": "other"},
        ]:
            with self.subTest(state=state), self.assertRaises(SystemExit):
                ci.check_merge(self.pr, self.commit, "merge", self.report, state)
