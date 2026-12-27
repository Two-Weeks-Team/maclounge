"""Synthetic records only. No tools, approvals, device reads or real trial clock."""

import json
import tempfile
import unittest
from contextlib import contextmanager
from pathlib import Path

from cottage import store
from lounge import cache_trial as rule


class Ledger:
    """Use the shipped SQLite schema with the small Core.tx/q surface."""

    def __init__(self, path):
        self.db = store.open_current(store.prepare(path))

    @contextmanager
    def tx(self):
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            yield

    def q(self, sql, *args):
        return self.db.execute(sql, args).fetchall()


CHANGE = '{"cache.min_idle_days":3}'
HISTORY = [
    rule.Past("h1", "A", 604800, 100, True, 86399, complete=True),
    rule.Past("h2", "A", 691200, 200, True, 86401, complete=True),
    rule.Past("h3", "A", 259200, 400, True, 60, complete=True),
]
BASE = [
    rule.Move("a", "A", 1, 1, -432000, -345601, -345600),
    rule.Move("b", "A", 2, 1, -259200, -172799, -172799),
]
XY = [
    rule.Move("x", "A", 3, 2, 0, 86399, 86400),
    rule.Move("y", "A", 4, 2, 86400, None, 172800),
]


class TrialTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name) / "synthetic.db"
        self.reopen()

    def reopen(self):
        if hasattr(self, "db"):
            self.db.db.close()
        self.db = Ledger(self.path)
        self.addCleanup(self.db.db.close)
        self.a = rule.Trial(self.db, "A")

    def start(self):
        self.a.propose(CHANGE, "p", "research", "source", -300)
        self.a.review("p", 2, "review", True, -240)
        self.a.simulate("p", "source", 1, HISTORY, -120)
        self.assertEqual(self.a.survey(-1, current=1)["days"], 7)
        self.a.activate("p", 1, 0)
        self.assertEqual(self.a.survey(0, current=2)["days"], 3)

    def test_late_member_reopens_without_extending_or_reverting_twice(self):
        self.start()
        end = rule.WEEK
        late = rule.Move("last", "A", 5, 2, end - 1, None, end)
        first = self.a.assess(2, end, BASE + XY + [late], complete=True)
        self.assertEqual(first["after"]["rate"], [1, 2])
        self.assertEqual(first["after"]["unripe"], ["last"])
        self.assertIsNone(first["decision"])
        self.assertEqual(self.a.survey(end, current=2)["days"], 7)
        self.reopen()
        update = rule.Move("last", "A", 5, 2, end - 1, 608400, 691199)
        final = self.a.assess(2, 691199, [update], complete=True)
        self.assertEqual(final["after"]["rate"], [2, 3])
        self.assertEqual(final["decision"], "rollback")
        self.assertEqual(self.a.assess(1, 691200, [], complete=True), final)
        self.assertEqual(self.a.read()["end"], end)
        self.assertEqual(self.a.survey(691200, current=1)["days"], 7)

    def test_exact_day_excluded(self):
        self.start()
        edge = rule.Move("edge", "A", 5, 2, 172800, 259200, 259200)
        final = self.a.assess(2, rule.WEEK, BASE + XY + [edge], complete=True)
        self.assertEqual(final["before"]["rate"], [1, 2])
        self.assertEqual(final["after"]["rate"], [1, 3])
        self.assertEqual(final["decision"], "keep")
        self.assertEqual(self.a.survey(rule.WEEK, current=2)["days"], 3)

    def test_closed_rule_and_no_writes_on_rejection(self):
        self.assertEqual({v.value for v in rule.TeamRuleKey}, {"cache.min_idle_days"})
        for key in (
            "delete_approval",
            "terminate_approval",
            "budget",
            "access_scope",
            "audit_required",
            "team_allowlist",
            "unknown",
        ):
            for raw in ({key: False}, {key: False, **json.loads(CHANGE)}):
                with self.assertRaises(ValueError):
                    self.a.propose(json.dumps(raw), "p", "a", "ref", 0)
        for raw in (
            "2",
            "4",
            "7",
            "8",
            "3.0",
            "true",
            '"3"',
            '3,"cache.min_idle_days":3',
        ):
            with self.assertRaises(ValueError):
                self.a.propose(
                    '{"cache.min_idle_days":' + raw + "}", "p", "a", "ref", 0
                )
        self.assertIsNone(self.a.read())

    def test_separate_reviewer_and_exact_revision_required(self):
        with self.assertRaises(ValueError):
            self.a.propose(CHANGE, "p", "research", "", -300)
        self.a.propose(CHANGE, "p", "research", "source", -300)
        with self.assertRaises(ValueError):
            self.a.activate("p", 1, 0)
        for args in (
            ("p", 2, "research"),
            ("p", 2, "research "),
            ("other", 2, "r"),
            ("p", 1, "r"),
        ):
            with self.assertRaises(ValueError):
                self.a.review(*args, True, -240)
        self.a.review("p", 2, "r", False, -240)
        self.reopen()
        self.assertFalse(self.a.propose(CHANGE, "p2", "new", "source", 3456000))
        with self.assertRaises(ValueError):
            self.a.simulate("p", "source", 1, HISTORY, 0)
        self.assertFalse(self.a.read()["review"]["agree"])
        self.assertNotIn("start", self.a.read())

    def test_no_simulation_or_wrong_history_cannot_activate(self):
        self.a.propose(CHANGE, "p", "research", "source", -300)
        self.a.review("p", 2, "review", True, -240)
        for ref, version, rows in [
            ("wrong", 1, HISTORY),
            ("source", 2, HISTORY),
            ("source", 1, []),
            ("source", 1, HISTORY + [rule.Past("h1", "A", 604800, 0, True, 1, True)]),
            (
                "source",
                1,
                HISTORY + [rule.Past("h4", "A", 604800, 8, True, None, False)],
            ),
        ]:
            with self.assertRaises(ValueError):
                self.a.simulate("p", ref, version, rows, -120)
        with self.assertRaises(ValueError):
            self.a.activate("p", 1, 0)
        self.assertNotIn("start", self.a.read())
        self.a.simulate("p", "source", 1, HISTORY, -120)
        with self.assertRaises(ValueError):
            self.a.activate("p", 2, 0)

    def test_simulation_is_not_an_effect_or_real_start(self):
        rows = HISTORY + [
            HISTORY[0],
            rule.Past("young", "A", 259199, 1, True, 60, complete=True),
            rule.Past("busy", "A", 777600, 1, False, 60, complete=True),
            rule.Past("other", "B", 777600, 1, True, 60, complete=True),
        ]
        self.a.propose(CHANGE, "p", "research", "source", -300)
        self.a.review("p", 2, "review", True, -240)
        preview = self.a.simulate("p", "source", 1, rows, -120)
        self.assertEqual(
            [(r["candidates"], r["bytes"], r["regenerated"]) for r in preview],
            [(2, 300, 1), (3, 700, 2)],
        )
        self.assertNotIn("start", self.a.read())
        self.assertFalse(self.a.propose(CHANGE, "new", "other", "source", 100))
        self.assertEqual(self.a.read()["members"], {})

    def test_one_rollback_same_receipts_reordered_and_restarted(self):
        self.start()
        z = rule.Move("z", "A", 5, 2, 172800, 172801, 259200)
        rows = BASE + XY + [z, XY[0], z]
        first = self.a.assess(2, rule.WEEK - 1, rows, complete=True)
        self.assertIsNone(first["decision"])
        self.reopen()
        result = self.a.assess(2, rule.WEEK, reversed(rows), complete=True)
        self.assertEqual(result["decision"], "rollback")
        self.reopen()
        self.assertFalse(self.a.propose(CHANGE, "new", "other", "source", 3456000))
        self.assertEqual(self.a.assess(1, 3456000, rows, complete=True), result)
        self.assertEqual(
            [x["action"] for x in self.a.read()["events"]].count("rollback"), 1
        )

    def test_end_is_exclusive_and_late_new_members_cannot_reopen_window(self):
        self.start()
        last = rule.Move("last", "A", 5, 2, 604799, None, 604800)
        outside = rule.Move("outside", "A", 6, 2, 604800, None, 604800)
        self.a.assess(2, 604800, BASE + XY + [last, outside], complete=True)
        report = self.a.assess(
            2,
            691199,
            [
                rule.Move("late", "A", 7, 2, 604798, None, 691199),
                rule.Move("last", "A", 5, 2, 604799, 608400, 691199),
            ],
            complete=True,
        )
        self.assertEqual(set(self.a.read()["members"]), {"a", "b", "x", "y", "last"})
        self.assertTrue(report["conflict"])
        self.assertIsNone(report["decision"])

    def test_different_revision_never_overwritten(self):
        self.start()
        report = self.a.assess(3, rule.WEEK, BASE + XY, complete=True)
        self.assertTrue(report["superseded"])
        self.assertIsNone(report["decision"])
        self.assertIsNone(self.a.survey(rule.WEEK, current=2))
        self.assertIsNone(
            self.a.assess(2, rule.WEEK + 1, [], complete=True)["decision"]
        )

    def test_ambiguous_receipt_time_gap_and_restoration(self):
        self.start()
        extra = [
            rule.Move("same", "A", 5, 2, 2, 2, 86402, ordered=True),
            rule.Move("unproved", "A", 6, 2, 3, 3, 86403),
            rule.Move("restored", "A", 7, 2, 4, None, 50, reliable=False),
            rule.Move("gap", "A", 8, 2, 5, None, 51),
        ]
        report = self.a.assess(2, rule.WEEK, BASE + extra, complete=True)
        self.assertEqual(report["after"]["rate"], [1, 1])
        self.assertEqual(report["after"]["missing"], ["gap", "restored", "unproved"])
        self.assertIsNone(report["decision"])

    def test_wrong_device_and_previous_window_boundary(self):
        self.start()
        rows = [
            rule.Move("a", "A", 1, 1, -604800, None, -518400),
            rule.Move("b", "A", 2, 1, -604801, -604799, -518401),
            rule.Move("a", "B", 1, 1, -604800, -604799, -518400),
        ]
        result = self.a.assess(2, rule.WEEK, rows + XY, complete=True)
        self.assertEqual(result["before"]["rate"], [0, 1])
        self.assertEqual(result["decision"], "rollback")
        self.assertIsNone(rule.Trial(self.db, "B").read())

    def test_conflicting_keys_or_evidence_do_not_decide(self):
        self.start()
        rows = (
            BASE
            + XY
            + [
                rule.Move("x", "A", 3, 2, 0, None, 86400),
                rule.Move("other", "A", 4, 2, 1, None, 86401),
                rule.Move("z", "A", 5, 1, 2, None, 86402),
            ]
        )
        result = self.a.assess(2, rule.WEEK, rows, complete=True)
        self.assertTrue(result["conflict"])
        self.assertEqual(result["after"]["missing"], ["x", "y"])
        self.assertIsNone(result["decision"])

    def test_unaudited_or_incomplete_manifest_is_not_a_verdict(self):
        self.db.q(
            "INSERT INTO store_items VALUES(?,?,?)", "owner", "A", '{"fixed":true}'
        )
        self.start()
        result = self.a.assess(2, rule.WEEK, BASE + XY)
        self.assertIsNone(result["decision"])
        self.assertEqual(
            self.db.q("SELECT data FROM store_items WHERE ns='owner'")[0][0],
            '{"fixed":true}',
        )
        for table in ("approval_requests", "approval_decisions", "receipts", "events"):
            self.assertEqual(self.db.q(f"SELECT COUNT(*) FROM {table}")[0][0], 0)

    def test_duplicate_observation_has_no_new_history_and_time_cannot_rewind(self):
        self.start()
        self.a.assess(2, 200000, BASE + XY)
        state = self.a.read()
        self.a.assess(2, 200000, reversed(BASE + XY))
        self.assertEqual(self.a.read(), state)
        with self.assertRaises(ValueError):
            self.a.assess(2, 100000, [])
        self.assertEqual(self.a.read(), state)

    def test_missing_review_on_restart_cannot_supply_three_days(self):
        self.start()
        state = self.a.read()
        del state["review"]
        self.db.q(
            "UPDATE store_items SET data=? WHERE ns=?", json.dumps(state), rule.NS
        )
        self.reopen()
        with self.assertRaises(ValueError):
            self.a.survey(0, current=2)

    def test_no_implied_negative_when_preview_coverage_unknown(self):
        incomplete = rule.Past("unknown", "A", 604800, 1, True, None)
        with self.assertRaises(ValueError):
            rule.preview("A", HISTORY + [incomplete])

    def test_conflicting_receipt_identity_not_claimed_as_measured(self):
        self.start()
        wrong = rule.Move("alien", "A", 3, 2, 100, None, 86500)
        report = self.a.assess(2, rule.WEEK, BASE + XY + [wrong], complete=True)
        self.assertTrue(report["conflict"])
        self.assertIsNone(report["decision"])
        self.assertEqual(report["after"]["rate"], [0, 1])

    def test_tick_before_activation_or_after_external_change_cannot_offer_shorter_age(
        self,
    ):
        self.start()
        self.assertIsNone(self.a.survey(-1, current=2))
        self.assertIsNone(self.a.survey(0, current=3))
        self.assertEqual(self.a.survey(rule.WEEK, current=2)["days"], 7)
        self.assertNotIn("verdict", self.a.read())

    def test_out_of_order_coverage_does_not_lose_confirmed_regeneration(self):
        self.start()
        self.a.assess(2, 172800, BASE + XY)
        state = self.a.read()
        self.a.assess(2, 172800, [rule.Move("x", "A", 3, 2, 0, None, 50)])
        self.assertEqual(self.a.read(), state)
        with self.assertRaises(ValueError):
            self.a.assess(
                2, 172800, [rule.Move("future", "A", 5, 2, 172801, None, None)]
            )
        self.assertEqual(self.a.read(), state)

    def test_same_second_preview_needs_proven_event_order(self):
        history = [rule.Past("sim", "A", 604800, 1, True, 0, complete=True)]
        with self.assertRaises(ValueError):
            rule.preview("A", history)
        proven = rule.Past("sim", "A", 604800, 1, True, 0, complete=True, ordered=True)
        self.assertEqual(rule.preview("A", [proven])[0]["regenerated"], 1)

    def test_busy_duplicate_cannot_disappear_from_the_comparison(self):
        conflicting = rule.Past("h1", "A", 604800, 100, False, 86399, complete=True)
        with self.assertRaises(ValueError):
            rule.preview("A", HISTORY + [conflicting])
