"""Read-only team totals over synthetic, already scoped evidence."""

import copy
import unittest
from lounge import team_rollup as team

DAY = 86400
END = 7 * DAY


def event(seq, at, kind, key, source, **values):
    return dict(
        device="A",
        registration="P",
        seq=seq,
        at=at,
        kind=kind,
        id=key,
        source=source,
        **values,
    )


def report(rows, **options):
    return team.rollup(
        rows, device="A", registration="P", phone="I", start=0, as_of=END, **options
    )


MOVE = event(
    2,
    0,
    "move",
    "x",
    "cache_receipt",
    proposal="K",
    volume="v",
    item="f",
    allocated_bytes=800,
    before_bytes=100,
    after_bytes=100,
    completed=True,
)
GRANT = event(
    4,
    2,
    "d3",
    "a",
    "empty_consent",
    move="x",
    volume="v",
    item="f",
    empty="e",
    phone="I",
    approved=True,
)
EMPTY = event(
    5,
    3,
    "empty",
    "e",
    "empty_receipt",
    move="x",
    volume="v",
    item="f",
    separate_approval="a",
    before_bytes=104,
    after_bytes=110,
    before_volume="v",
    after_volume="v",
    completed=True,
)
ROWS = [
    event(1, -1, "proposal", "K", "proposal_log", experience_refs=[]),
    MOVE,
    event(
        3,
        1,
        "readback",
        "o",
        "observer",
        move="x",
        volume="v",
        observer="O",
        free_bytes=104,
    ),
    GRANT,
    EMPTY,
]


class RollupTests(unittest.TestCase):
    def test_delta_requires_its_own_authorization_and_measurements(self):
        original = copy.deepcopy(ROWS)
        result = report(ROWS)
        self.assertEqual(result["earned"]["empty_delta_bytes"], 6)
        self.assertEqual(result["evidence"]["moved_bytes"], 800)
        self.assertEqual(result["evidence"]["readback_free_bytes"], {"o": 104})
        self.assertEqual(ROWS, original)
        self.assertEqual(report(reversed(ROWS * 2)), result)
        for rows in (ROWS[:-1], ROWS[:3] + [EMPTY], ROWS[:1] + ROWS[2:]):
            self.assertNotIn("empty_delta_bytes", report(rows)["earned"])

    def test_missing_does_not_mean_zero(self):
        self.assertEqual(report([])["earned"], {})
        self.assertEqual(report([])["spent"], {})
        for value, delta in [(104, 0), (101, -3)]:
            result = report(ROWS[:-1] + [dict(EMPTY, after_bytes=value)])
            self.assertEqual(result["earned"]["empty_delta_bytes"], delta)
        for value in [None, False, -1, 3.5]:
            result = report(ROWS[:-1] + [dict(EMPTY, after_bytes=value)])
            self.assertNotIn("empty_delta_bytes", result["earned"])

    def test_wrong_device_binding_source_or_empty_proof_is_not_enough(self):
        for changes in (
            dict(device="B"),
            dict(registration="Q"),
            dict(phone="J"),
            dict(approved=False),
            dict(source="move"),
            dict(empty="other"),
            dict(at=4),
            dict(item="other"),
            dict(volume="other"),
        ):
            rows = ROWS[:3] + [dict(GRANT, **changes), EMPTY]
            self.assertNotIn("empty_delta_bytes", report(rows)["earned"])
        for changes in (
            dict(before_volume="z"),
            dict(after_volume="z"),
            dict(item="other"),
            dict(completed=False),
            dict(separate_approval="other"),
        ):
            self.assertNotIn(
                "empty_delta_bytes",
                report(ROWS[:-1] + [dict(EMPTY, **changes)])["earned"],
            )
        self.assertNotIn(
            "empty_delta_bytes",
            report(ROWS + [dict(EMPTY, seq=6, after_bytes=900)])["earned"],
        )

    def test_real_attempts_survive_replay_past_epochs_and_wrong_sources(self):
        a = event(5, 0, "model", "a", "model_journal", model="M", input_bytes=5)
        b = dict(a, id="b", seq=6)
        rows = [
            a,
            b,
            dict(a, seq=7),
            dict(a, seq=6, device="B", input_bytes=9),
            dict(a, registration="other", input_bytes=10),
            dict(a, seq=8, id="out", at=END),
        ]
        r = report(rows)
        self.assertEqual(r["spent"], {"model_requests": 2, "model_input_bytes": 10})
        self.assertEqual(r["evidence"]["attempts"], ["a", "b"])
        self.assertEqual(r, report(reversed(rows * 2)))
        self.assertEqual(
            report([a, dict(b, input_bytes=None)])["spent"], {"model_requests": 2}
        )
        self.assertEqual(report([a, dict(b, seq=5)])["spent"], {})
        self.assertEqual(report([a, dict(b, source="proposal_log")])["spent"], {})

    def test_reused_experience_must_be_prior_authorized_and_scoped(self):
        h = event(
            1,
            -10,
            "experience",
            "H",
            "experience_log",
            agent="a",
            role="research",
            authorized=True,
        )
        p = event(2, 0, "proposal", "p", "proposal_log", experience_refs=["H", "H"])
        self.assertEqual(report([h, p])["earned"]["citing_proposals"], 1)
        for change in (
            dict(authorized=False),
            dict(registration="X"),
            dict(at=1),
            dict(device="B"),
        ):
            self.assertEqual(
                report([dict(h, **change), p])["earned"]["citing_proposals"], 0
            )
        self.assertNotIn(
            "citing_proposals", report([h, dict(p, experience_refs=None)])["earned"]
        )

    def test_first_matching_display_and_actual_user_choice(self):
        shown = event(
            2,
            -1,
            "shown",
            "c",
            "iphone_display",
            proposal="K",
            generation="g",
            digest="d",
            phone="I",
        )
        d = dict(
            shown,
            seq=4,
            kind="decision",
            source="iphone_decision",
            at=2,
            outcome="reject",
        )
        rows = [ROWS[0], shown, dict(shown, seq=3, at=0), d]
        self.assertEqual(
            report(rows)["spent"], {"iphone_seconds": 3, "rejected_proposals": 1}
        )
        for key in ("generation", "digest", "phone", "proposal", "registration"):
            self.assertEqual(
                report([ROWS[0], dict(shown, **{key: "other"}), d])["spent"],
                {"rejected_proposals": 1},
            )
        self.assertEqual(
            report([ROWS[0], shown, dict(d, outcome="expired")])["spent"], {}
        )
        self.assertNotIn(
            "iphone_seconds", report([ROWS[0], shown, dict(d, phone="other")])["spent"]
        )

    def test_regeneration_bounds_order_and_coverage(self):
        obs = event(8, DAY, "coverage", "cover", "continuous_observation", move="x")
        for at, n in ((0, 1), (DAY - 1, 1), (DAY, 0), (DAY + 1, 0)):
            r = event(7, at, "regen", "r", "regeneration", move="x")
            data = report(ROWS + [r, obs])
            self.assertEqual(data["spent"]["regenerated_proposals_observed"], n)
            self.assertNotIn(
                "regenerated_proposals_observed", report(ROWS + [r])["spent"]
            )
        self.assertNotIn(
            "regenerated_proposals_observed",
            report(ROWS + [obs, event(0, 0, "regen", "r", "regeneration", move="x")])[
                "spent"
            ],
        )
        self.assertNotIn(
            "regenerated_proposals_observed",
            report(ROWS + [dict(obs, at=DAY - 1)])["spent"],
        )

    def test_trial_has_no_inferred_verdict(self):
        for phase in ("running", "pending_24h"):
            trial = event(
                9, END, "trial", "trial", "cache_trial", state=phase, verdict=None
            )
            self.assertEqual(
                report(ROWS + [trial])["trial"], {"state": phase, "verdict": None}
            )
            self.assertIsNone(report([dict(trial, at=END + 1)])["trial"])
            self.assertIsNone(report([dict(trial, registration="Q")])["trial"])
            self.assertIsNone(report([dict(trial, verdict="keep")])["trial"])

    def test_overlap_counts_one_bad_proposal(self):
        self.assertEqual(
            team.bad_proposals(["a", "b", "a"], ["b", "c"]), ["a", "b", "c"]
        )

    def test_period_is_half_open_but_prior_links_still_count(self):
        rows = [
            dict(ROWS[0], at=-5),
            dict(MOVE, at=-4),
            dict(GRANT, at=-1),
            dict(EMPTY, at=0),
        ]
        rows += [
            event(
                20, END - 1, "model", "real", "model_journal", model="M", input_bytes=0
            ),
            event(21, END, "model", "next", "model_journal", model="M", input_bytes=90),
        ]
        data = report(rows)
        self.assertEqual(data["earned"], {"empty_delta_bytes": 6})
        self.assertNotIn("moved_bytes", data["evidence"])
        self.assertEqual(data["spent"], {"model_requests": 1, "model_input_bytes": 0})
        self.assertNotIn(
            "empty_delta_bytes", report(ROWS[:-1] + [dict(EMPTY, at=END)])["earned"]
        )
        with self.assertRaises(ValueError):
            report(rows, end=END + 1)

    def test_unadmitted_requests_do_not_create_spending(self):
        m = event(
            6,
            0,
            "model",
            "sent",
            "model_journal",
            model="M",
            input_bytes=10,
            attempt="sent",
        )
        blocked = dict(m, id="blocked", seq=7, attempt="blocked")
        self.assertEqual(report([blocked])["spent"], {})
        self.assertEqual(
            report([blocked, m])["spent"],
            {"model_requests": 1, "model_input_bytes": 10},
        )

    def test_ambiguous_regeneration_or_lost_coverage_is_not_a_measured_zero(self):
        obs = event(9, DAY, "coverage", "covered", "continuous_observation", move="x")
        regen = event(8, 2, "regen", "regen", "regeneration", move="x")
        for evidence in (
            [dict(obs, continuous=False)],
            [obs, dict(regen, reliable=False)],
            [obs, dict(regen, source="restore")],
        ):
            data = report(ROWS + evidence)
            self.assertNotIn("regenerated_proposals_observed", data["spent"])
            self.assertEqual(data["evidence"]["missing_moves"], ["x"])
        restored = event(8, 2, "restore", "restored", "restore_receipt", move="x")
        self.assertEqual(
            report(ROWS + [obs, restored])["spent"]["regenerated_proposals_observed"], 0
        )

    def test_zero_regeneration_after_full_follow_up_and_late_sample(self):
        t = END - 1
        move = dict(MOVE, at=t)
        later = event(20, t + 1, "regen", "r", "regeneration", move="x")
        cover = event(
            21, t + DAY, "coverage", "observed", "continuous_observation", move="x"
        )
        rows = [ROWS[0], move, later, cover]
        data = report(rows)
        self.assertEqual(data["evidence"]["pending_moves"], ["x"])
        self.assertNotIn("regenerated_proposals_observed", data["spent"])
        late = team.rollup(
            rows, device="A", registration="P", phone="I", start=0, as_of=t + DAY
        )
        self.assertEqual(late["spent"]["regenerated_proposals_observed"], 1)
        self.assertIsNone(late["trial"])

    def test_conflicts_cannot_overwrite_or_inflate_other_metrics(self):
        rows = ROWS + [
            dict(EMPTY, seq=11, before_bytes=0),
            event(10, 9, "model", "a", "model_journal", model="M", input_bytes=0),
        ]
        data = report(rows)
        self.assertEqual(data, report(reversed(rows)))
        self.assertEqual(data["conflicts"], ["empty"])
        self.assertEqual(data["spent"], {"model_requests": 1, "model_input_bytes": 0})
        self.assertNotIn("empty_delta_bytes", data["earned"])

    def test_forbidden_or_unlinked_empty_excludes_partial_total(self):
        moves = [dict(MOVE, id="y", seq=6, at=10)]
        grants = [dict(GRANT, id="b", seq=7, at=11, empty="e2", move="y")]
        e = dict(EMPTY, id="e2", seq=8, at=12, move="y", separate_approval="b")
        for changes in (
            dict(before_bytes=None),
            dict(item="other"),
            dict(separate_approval="a"),
            dict(separate_approval=[]),
            dict(move=[]),
        ):
            result = report(ROWS + moves + grants + [dict(e, **changes)])
            self.assertNotIn("empty_delta_bytes", result["earned"])
            self.assertEqual(result["evidence"]["empty_delta_bytes"], {"e": 6})

    def test_multiple_reasons_and_duplicate_displays_preserve_provenance(self):
        shown = event(
            6,
            4,
            "shown",
            "c",
            "iphone_display",
            proposal="K",
            generation="g",
            digest="d",
            phone="I",
        )
        d = dict(
            shown,
            seq=8,
            kind="decision",
            source="iphone_decision",
            at=8,
            outcome="reject",
        )
        rows = [ROWS[0], shown, dict(shown, seq=7, at=6), d, dict(d, seq=9)]
        result = report(rows)
        self.assertEqual(
            result["spent"], {"iphone_seconds": 4, "rejected_proposals": 1}
        )
        self.assertEqual(result["evidence"]["decision_proposals"], {"c": "K"})
        self.assertEqual(result["evidence"]["first_display_seq"], {"c": 6})

    def test_trial_snapshot_at_end_does_not_import_a_future_period(self):
        early = event(
            11, END - 1, "trial", "C7", "cache_trial", state="running", verdict=None
        )
        pending = dict(early, seq=12, at=END, state="pending_24h")
        other = dict(early, seq=13, at=END + 1, id="C7-other")
        data = team.rollup(
            [other, pending, early],
            device="A",
            registration="P",
            phone="I",
            start=0,
            as_of=END + 1,
        )
        self.assertEqual(data["trial"], {"state": "pending_24h", "verdict": None})
        self.assertEqual(
            report([pending, dict(pending, seq=14, state="unknown")])["trial"], None
        )

    def test_same_move_item_cannot_supply_two_empty_effects(self):
        rows = ROWS + [
            dict(GRANT, seq=7, at=10, id="a2", empty="e2"),
            dict(EMPTY, seq=8, at=12, id="e2", separate_approval="a2"),
        ]
        self.assertNotIn("empty_delta_bytes", report(rows)["earned"])
        self.assertNotIn(
            "empty_delta_bytes",
            report(ROWS[:1] + [dict(MOVE, approval="a")] + ROWS[2:])["earned"],
        )

    def test_bad_source_never_drops_a_link_and_reports_partial_regeneration(self):
        obs = event(10, DAY, "coverage", "cover", "continuous_observation", move="x")
        broken = event(11, 10, "regen", "bad", "regeneration", move=None)
        data = report(ROWS + [obs, broken])
        self.assertNotIn("regenerated_proposals_observed", data["spent"])
        self.assertEqual(data["evidence"]["missing_moves"], ["x"])
