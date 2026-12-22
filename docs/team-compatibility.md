# Reading AgentCottage team.v1 cases

MacLounge ML03 uses the [AC03 merge](https://github.com/Two-Weeks-Team/agentcottage/commit/d1e375cf0b9fd7b56cc125dea7622078bf458d48) at `d1e375cf0b9fd7b56cc125dea7622078bf458d48`. The MacLounge base is `139842fe7bc28167abae8477870ffd12706930ea`. Joint execution remains disabled.

| AC03 input | SHA-256 of the original bytes |
| --- | --- |
| [contracts/team-v1.json](https://github.com/Two-Weeks-Team/agentcottage/blob/d1e375cf0b9fd7b56cc125dea7622078bf458d48/contracts/team-v1.json) | `de322856d9c2dca9e42203c8cba4cc9b34300d49685c540d34e0b8cfb6923213` |
| [fixtures/team-v1.json](https://github.com/Two-Weeks-Team/agentcottage/blob/d1e375cf0b9fd7b56cc125dea7622078bf458d48/fixtures/team-v1.json) | `7f595cd133aabdf9b0ae8f5c6553893ff71d26ddde7da765e9745799168ebffc` |

Run these commands at the MacLounge repository root.

```sh
shasum -a 256 lounge/fixtures/team/team-v1.json
swift test --filter TeamCaseTests
```

The [local copy](../lounge/fixtures/team/team-v1.json) contains the same three valid and five invalid envelopes used by the [Rust test](https://github.com/Two-Weeks-Team/agentcottage/blob/d1e375cf0b9fd7b56cc125dea7622078bf458d48/tests/team_wire.rs). The Swift tests check the file hash before reading the vectors. Separate tests cover 18 UTC boundaries, duplicate fields, integer spelling and device changes. UTC uses Gregorian dates from year 0001 through 9999 with whole seconds and a final Z.

`TeamCase.decode` checks one message. An unknown version or malformed message puts the preview on hold. A valid message yields a read-only preview. A source digest identifies evidence. It cannot supply the missing text or authorize access to it.

`TeamCase.Trace` checks an ordered sequence of previously accepted requests in memory. Inspect and prepare stay on the original device. The owner's first accepted decision binds the decision device, including for revocation. Status and cancel can use either device. An identical request ID must retain the entire decoded message. These checks cannot admit a request, perform a write or replace authentication, expiry and live access checks in the ledger. Keep the joint connection off if the versions differ. The independent room workflow stays available.

## ML05 local source preview

Use the [walkthrough](team-preview.en.md) or [한국어 안내](team-preview.md) to inject the current MacLounge commit. Each generated `preview-manifest.json` identifies the exact tested pair. The AC05 tree keeps the two team.v1 hashes above.

| Pinned source | Verified local boundary |
| --- | --- |
| [AgentCottage 5e0bce12](https://github.com/Two-Weeks-Team/agentcottage/commit/5e0bce12bda8ce00d8de520525cc527b5ad1f63d) | Synthetic document receipts survive executor handoff. The local Rust API requires both handoff capabilities. |
| [HandoffV1](https://github.com/Two-Weeks-Team/agentcottage/blob/5e0bce12bda8ce00d8de520525cc527b5ad1f63d/contracts/handoff-v1.json) | SHA-256 `e98e5b4423e7ca93e88fbfc5cb54e791ea0a8a8d9d96304e179bfe25b8bb0a64`. A recipient sees the offer snapshot separately from fresh ledger status. |
| [Reviewer checklist](https://github.com/Two-Weeks-Team/agentcottage/blob/5e0bce12bda8ce00d8de520525cc527b5ad1f63d/fixtures/skill-checklist-v1.json) | SHA-256 `2d80a6f88042a01bafe1346f210160fc9f701d78cda93e859ffe29b713711a72`. The practice sheet uses an in-memory example. AC05 tests a separate profile overlay. |

The trusted host supplies identity, term, connection generation and ledger time. Neither a packet nor its digest confers access. The debug preview cannot transfer an appointment. No new team.v1 action or remote handoff endpoint is assumed.
