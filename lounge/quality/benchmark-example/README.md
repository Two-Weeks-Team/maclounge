# Comparison runs: how to record and judge them

`lounge benchmark` judges recorded comparison trials against a plan locked before the first trial. The rules come
from docs/research/2026-12-15-lounge-32-benchmark.md.

## Status today

No comparison has been run. Nothing here is a result.

- No competitor account, real group room or participant is available, so every product arm is `no_access` or
  `not_run` (`lounge benchmark` with no arguments lists them from quality/room-cases.csv).
- Real devices (iPhone, Windows, Android) and real accounts have not been tested. The January follow-up checks have not
  run either.
- Until real trials exist, no claim of speed, quality or cost over another product is made.

## Before any trial: lock the plan

`plan.json` fixes, for every trial, `trial_id`, `arm` (the product), `case_family`, `case_hash` and `pair_id`.
The plan also fixes the axis, the lounge arm, `participants`, `min_pairs` (from a pilot), `development_hashes` and
`locked_at`. Results may not change any of these afterwards.

`pair_id` names the comparison, not the case: the same participant and difficulty, with a different case of that
difficulty crossed to each product. Pairs are matched by `pair_id`, never by `case_hash`.

## Each trial: one row of trials.jsonl

The fields are those of rule 5 in the benchmark document, plus `pair_id` and `access`
(`available`, `no_access`, `account_limited`, `unsupported` or `untestable`).

- A product that could not be reached is recorded with `task_complete: null` and `exclusion_reason` equal to its
  access. It is `NOT_RUN`, never a loss.
- A reachable product may not be excluded for any reason.
- `task_complete` and `fee_known` are true or false; times, costs and counts are numbers of at least 0.
- `verified_facts` lies between 0 and `required_facts`.
- A run where a person carried messages has `mode` other than `auto`.

## Run

```sh
lounge benchmark --plan quality/benchmark-example/plan.json --trials quality/benchmark-example/trials.jsonl
```

A result set that breaks the plan exits with status 2 and the reason. Otherwise each product gets PASS, FAIL, HOLD or
NOT_RUN with the numbers behind it:

- `supported`: share of its planned trials it could run.
- `completion`: correct completions only (done, every required fact verified, nothing critical).
- `median_saving`, `lower_bound`, `p`, `p_holm` over all pairs.
- `auto_only_pairs` and `auto_only_median_saving`: the same without any pair where a person carried messages.
- `scope`: one participant's results describe that person's cases only and are never generalised.

The example's numbers are invented to show the shape. Run as is, it judges Muse HOLD (three pairs, fewer than the
twelve locked) and Pickle NOT_RUN.
