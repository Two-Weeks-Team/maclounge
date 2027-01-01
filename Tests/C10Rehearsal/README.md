# Rehearse a record upgrade without installing either app

Use a Mac with this project's Swift toolchain and Python 3.10 or newer. Run from
the checkout root. The script generates all inputs in a temporary directory.
It has no option for an installed ledger. It builds a small, separate SwiftPM
executable using MacFreeSpace. Keep its entry point out of the apps and XCTest.

```sh
python3 Tests/C10Rehearsal/rehearse.py
swift test -j 1 --filter 'CacheLedgerRetentionTests|CacheReceiptSampleTests|PhoneCacheApprovalTests/testLostKeepReply|SavedRoomLookTests|PhoneSharingTests|DiskSettingsSaveTests|DiskCheckpointTests'
```

For the historical comparison, the checkout must also contain commits
`2f92e634214b723296e2af42b361e61d56e3b300` (original v1) and
`689be65ddde423f861d615d8ef7978e22158d011` (extended v1).
Use a full local history of main and this branch. The extended reader is
pinned to the C9 parent so it remains reachable after the branch update.
The command uses local Git archives without fetching or switching branches.
A missing commit stops the comparison with HOLD before either reader builds.
A candidate-only run cannot establish compatibility with older versions.

```sh
python3 Tests/C10Rehearsal/rehearse.py --history
```

## Read the evidence

The history run opens the same 23 copies with the original, extended and
candidate readers, checks the original reader again, then reopens the candidate.
Each reader checks pinned input digests, decoded fields and unchanged bytes.
Repetition must produce identical reports. The earlier rewrite examples are
synthetic before and after pairs, not requests to write through an old app.
The last check requires the reader to refuse a missing input set.

* **history-unproven** — plain v1 bytes can also be the result of erasing a
  refusal and its sequence. Even the count of cleaned folders can match.
  Require an independent record of origin and answers before proceeding.
* **preserve-separately** — a successful read does not prove that another
  writer will keep the fields. Extended v1 is protected as v3 on a successful
  write. Both older readers reject v3. A first write can be retried on a known
  failure. A missing ledger beside an unexplained lock must stay on hold.
* **hold** or discarded fields — stop. An unreadable record, a pending action,
  a lost reply without a matching durable result or a missing counter cannot
  establish that a request is safe to repeat.

Exit zero means the expected format comparisons passed, including refusals.
The final HOLD is intentional. These checks cannot certify an installation,
grant permission or start a trial. The tests exercise typed rule and weekly
samples separately. A recorded move is not a measurement of recovered space.

## Recovery order for a later isolated installation rehearsal

1. First identify the accepted main revision and both signed previous apps.
   Use only a separate QA registration. If either build, registration, scope
   or storage format is uncertain, stop before replacement.
2. Pause both writers and delivery. Reconcile outstanding replies by their
   original IDs without replay. Keep a consistent recovery point for both
   sides, including their registration binding, settings, room preference,
   sharing state, receipts, locks, spent and pending decisions, sequence,
   observations and rule history. Preserve related database journals together.
   Keep a separate witness of the last saved choices. A stale legacy goal
   and a combined checkpoint can disagree. A failed save can leave old bytes
   intact. Do not infer the latest choice from those bytes alone.
3. A partial replacement, incompatible reader or unconfirmed result stops
   both sides. Preserve the newer state separately. Never expose it to an
   older writer. If reverting would lose later decisions or effects, keep the
   compatible candidate and reconcile first. Do not clear or recreate a store.
4. Only with a verified compatible pair and matching recovery point, restore
   both binaries and their paired state while stopped. Reopen read-only.
   Compare registration, revocations, settings, exact answers, sequence and
   observation times against the independent evidence. With a different
   registration, never carry over an old room look or answer.
5. Recheck the candidate on a separate copy before resuming communication.
   Stop on any mismatch, missing proof or duplicate effect. Keep long-running
   observations separate from this rehearsal and never fill a gap.
