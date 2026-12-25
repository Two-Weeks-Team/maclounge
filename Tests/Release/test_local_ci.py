"""The merge status may only reuse a complete run for the same tree."""

from importlib.util import module_from_spec, spec_from_file_location
import json
import os
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
from unittest import TestCase
from unittest.mock import patch

spec = spec_from_file_location(
    "local_ci", Path(__file__).resolve().parents[2] / "Scripts/local-ci.py"
)
ci = module_from_spec(spec)
with patch.object(sys, "path", [str(Path(spec.origin).parent), *sys.path]):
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
            "preview": "a" * 64,
        }
        self.status = {
            "state": "success",
            "context": ci.CONTEXT,
            "description": "Four jobs and two replays passed. Preview " + "a" * 64,
        }

    def check(self):
        return ci.check_merge(self.pr, self.commit, "merge", self.report, self.status)

    def test_same_tree(self):
        self.assertEqual(self.check(), "head")

    def test_publish_refuses_a_missing_checkout_or_skipped_preview(self):
        with TemporaryDirectory() as tmp, patch.object(
            ci, "LOGS", Path(tmp)
        ), patch.object(ci, "output", return_value="b" * 40), patch.object(
            ci, "status"
        ) as post, patch.object(
            ci, "job", side_effect=lambda name, *_: (name, 0)
        ):
            for repo in ("", tmp):
                post.reset_mock()
                with self.subTest(repo=bool(repo)), patch.dict(
                    os.environ, MACLOUNGE_PREVIEW_AGENTCOTTAGE=repo
                ):
                    with self.assertRaises(SystemExit):
                        ci.run_all(True)
                    self.assertEqual(
                        [c.args[1] for c in post.call_args_list], ["pending", "failure"]
                    )

    def test_merge_refuses_missing_or_previous_preview(self):
        for previous in (None, "b" * 64):
            with self.subTest(previous=previous), self.assertRaises(SystemExit):
                ci.check_merge(
                    self.pr,
                    self.commit,
                    "merge",
                    {**self.report, "preview": previous},
                    self.status,
                )

    def test_merge_rechecks_the_logs_before_publishing(self):
        with TemporaryDirectory() as tmp, patch.object(ci, "api") as api, patch.object(
            ci, "output", return_value="tree"
        ), patch.object(ci, "status") as post:
            directory = Path(tmp)
            (directory / "result.json").write_text(json.dumps(self.report))
            api.side_effect = [self.pr, self.commit, {"statuses": [self.status]}]
            with self.assertRaises(SystemExit):
                ci.verify_merge(74, directory)
            post.assert_not_called()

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
