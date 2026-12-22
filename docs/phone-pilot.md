# Verify a deadline change from a paired iPhone

This opt-in developer pilot covers one synthetic edit to `schedule.md`. The owner reviews
revision 2, changing the deadline from December 22 to December 27, 2026. The phone
can approve, reject or revoke. Only the enrolled AgentCottage executor can write.
The ordinary apps start with no shared executor. Keep the pilot off for personal data.

| MacLounge | AgentCottage | Input | Default |
| --- | --- | --- | --- |
| ML04 on ML03 `f1375cca` | AC04 `83e8fe88` | [Unchanged contract and fixture hashes](team-compatibility.md) | Adapter off |

## Prepare an isolated run

1. Use separate QA builds with distinct bundle IDs, registration stores, app locks,
   keychain services, bridge directories and ports. Use a disposable phone simulator
   for UI tests. Never point the UI test registration helper at a personal install.
2. Build AgentCottage at `83e8fe886e6112d219b44ba13a8a41e2295f7411`
   ([AC04](https://github.com/Two-Weeks-Team/agentcottage/pull/100)).
   Pin the approved local binary's SHA-256 independently of the request. Follow
   `tests/support/team_client.rs` and `tests/team_execution.rs` in that checkout
   to enroll a fresh test ledger and folder for **each** case. Initially the file
   contains exactly `Deadline 2026-12-22` without a newline. Appoint a worker and
   a different observer. Use the same `team.v1` contract on both sides.
3. Connect the QA apps by USB, complete one new registration and keep the phone
   in the foreground. Enable sharing only in the QA session. Check both apps'
   connection indicators. Confirm local network access for these two builds
   before testing Wi-Fi. A permission prompt or a Bonjour result alone cannot
   establish a successful exchange.

## Connect a trusted QA host

The host adapter is test infrastructure. The repository supplies these integration
points, with no automatic enrollment or discovery of an executable.

- Pass `TeamBridge(program, sha256, workspace, parent)` to
  `runner.handle(core, envelope, "team", team=bridge)`. Each call starts one
  pinned `bridge --stdio` child. Its private FD 3 reads a `team.parent.v1` header
  and a sequence-1 frame. Stdin carries one envelope and stdout returns one result.
  Build the expected frame from the reviewed scope, authenticated session, ledger
  clock and UTC. Never copy authority out of an incoming phone message.
  A disconnected or incompatible shared case stays on hold. Keep it out of the
  standalone queue.
- For a fresh `awaiting_decision` reply, bind `TeamPhone.paired` to a live callback
  returning the authorized prepare and paired decision header. Build a
  `TeamReceipt` from that prepare, the current generation and the two appointments.
  Present its card through `BridgeClient.presentTeam` with a current-registration
  check. Route matching replies to `choose` on a single serial loop. Invalidate
  the review on disconnect, lost access, correction or cancellation.
- In **Mac Agent**, compare the target, version and dates. Tap **Approve change**.
  The first decision opens a ten-second undo interval. **Revoke approval** stops
  it. When `gate()` returns a challenge, send it with the same card ID and digest.
  Pass the authenticated phone confirmation to `reply` within five seconds.
  The original decision and fresh parent proof go to AC04 together. Check that
  the file remained unchanged until confirmation.
- Feed each corresponding decision result to `TeamReceipt.receive`. Use `nil`
  for a lost result. Pass `after: .revocation` only for a known pre-start
  revoke, and `after: .confirmation` when a start proof was submitted. Losing
  the reply while waiting for confirmation defaults to a possible start.
- On recovery, call `statusRequest()` and keep the returned bytes with the
  matching child pipe. Pass its reply to `receiveStatus(_:for:generation:canRevoke:)`
  with those bytes and the current generation. Use a fresh request ID and a
  valid expiry while keeping the original operation and scope. Discard old
  callbacks. Never resend the approval.
- Before start, a lost rejection and a refused lookup can both return
  `denied` with `replay=false`. In that case repeat just the identical status
  request once, then deliver the result. A recorded rejection returns
  `denied` with `replay=true`. A failed lookup stays unconfirmed. Pass
  `canRevoke: true` only when `phone.recover_revocation(request, result)`
  returns true for that latest status exchange. Use the original prepare
  expiry for this lookup. A lost approval reply (`held` with reason
  `connection`) maps to `receive(nil)` on the card. The original phone
  session can then revoke within the remaining ten-second window, but
  lookup cannot recreate an approval or start proof. A live status check
  during an uninterrupted undo window preserves its existing state.
- After a possible start, supply the independent observer through the parent.
  Only matching start and readback receipts can display **Saved and verified**.
  Compare execution ID, dates, saved-by and read-by fields across both screens.

When the display switches to a team card, the phone includes any outstanding
standalone choice in that poll only. The Mac checks it against the latest
standalone card. With two challenges outstanding, the standalone challenge
has priority for sending. A reply to the current team nonce can still arrive
first. An ambiguous nonce cannot confirm either request.

## Route and fault checks

Run the table once over USB and once on the same Wi-Fi network. Leave the cable
connected. For the Wi-Fi pass, stop only the QA USB exchanges. Require Bonjour
registration on the phone, check the Mac's discovery or authenticated address
hint, and check `NWConnection.currentPath` for Wi-Fi on both peers. Require an
authenticated poll and reply on that route for each card. Restore USB exchanges
and verify three authenticated round trips. Keep network identifiers out of logs.

| Case | Action | Final card | Writes | Readback receipts |
| --- | --- | --- | ---: | ---: |
| normal | Approve and stay connected | verified | 1 | 1 |
| reject | Reject the current change | denied | 0 | 0 |
| revoke | Revoke inside the ten seconds | cancelled | 0 | 0 |
| late | Deliver a delayed revision 1 approval against revision 2 | held | 0 | 0 |
| disconnect | Drop the QA link before confirmation and reconnect | held | 0 | 0 |
| duplicate | Repeat approval, confirmation and status | verified | 1 | 1 |
| lost | Withhold the result after saving and query status | verified | 1 | 1 |
| blind | Withhold the observer during status | unknown | 1 | 0 |

For every row compare the actual file bytes, `team_writes`, `effect_receipts`
and `cost_receipts` with the two displays. Expect one attempt per write, zero
cost receipts and no pending decision controls after settlement. Record the
operation and execution IDs, route and hold reason. A write with no independent
receipt stays **Result unconfirmed**. Preserve its lock and use status only.
Never approve it again to obtain a receipt.

## Focused checks and recovery

With the [development environment](../README.md) ready, run these from the
repository root. The simulator test exercises the controls with a test Mac.

```sh
(cd lounge && python -m pytest -q tests/test_team_bridge.py tests/test_team_phone.py tests/test_phone_confirm.py)
swift test --filter TeamReceiptTests/testReceiptReconciliation
```

After generating the Xcode project, set `TEST_SIM_UDID` to the disposable
simulator's identifier. The physical checks require the separate host and QA
builds described above.

```sh
xcodebuild test -project MacLounge.xcodeproj -scheme MacLoungePhone \
  -destination "platform=iOS Simulator,id=${TEST_SIM_UDID:?}" \
  -only-testing:MacLoungePhoneUITests/DashboardTests/testTeamReviewAndReadback
```

To stop, block new starts, invalidate pending phone intent and detach the
channel with `presentTeam(nil)`. Preserve the ledger and any unsettled locks.
Recover started work through the compatible AC04 status path. For standalone use,
return to the ML03 app at `f1375cca5ae09bb5fb83ca02c8e143a0a985ca1d` with
the adapter disabled. Keep the shared database out of older clients. Remove
only test registrations and disposable synthetic data after recording evidence.
