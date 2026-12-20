# How MacLounge handles a change

[Project overview](../README.md) · [Run the demo](../README.md#try-the-agent) · [Lounge setup](../lounge/README.md) · [Approval commands](../lounge/README.md#service-and-control)

Start with a question the system has to answer twice. **Is this still what the user approved?** The agent checks the source while drafting. The Mac checks the request again before acting. A newer message can arrive between those checks.

## Where the code runs

| Boundary | Owner | What crosses it |
| --- | --- | --- |
| Registered device | [MacLink](../Apps/Mac/MacLink.swift) and [PhoneLink](../Apps/iPhone/PhoneLink.swift) | System readings, requested actions and optional Lounge cards and responses. Registration starts on USB. Local Wi-Fi is optional. |
| Native app to service | [BridgeClient](../Apps/Mac/LoungeBridge/BridgeClient.swift) and [cottaged](../lounge/crates/cottaged/src/main.rs) | The Mac app uses the local `cottaged.sock` socket. The iPhone does not open the database. |
| Durable state | [Rust core](../lounge/crates/cottage-core), [Python bindings](../lounge/crates/cottage-py) and [Python layer](../lounge/python/cottage) | Events, evidence, decisions, approvals and receipts live in the Mac ledger. The reference backend lets tests compare outcomes. |
| Workflow | [Flow definitions](../lounge/flows) and [compiler](../lounge/python/lounge/graph/compile.py) | LangGraph connects reading, meeting, focus and storage steps. The active node limits what the agent can call. |
| Local editor | [Canvas](../lounge/canvas/src.tsx) and [FastAPI server](../lounge/python/lounge/server.py) | Inspect and edit workflows on the Mac. The service listens on loopback. A one-off fixture run exits after exporting its trace. |

## From an event to a decision

```mermaid
flowchart TD
    E["New event"] --> V{"New and current?"}
    V -->|No| R["Keep history without repeating work"]
    V -->|Yes| B["Invalidate superseded work"]
    B --> F{"Only a greeting or thanks?"}
    F -->|Yes| S["Silent"]
    F -->|No| M["Select model and allowed reads"]
    M --> D{"Can the agent decide?"}
    D -->|Irrelevant| S
    D -->|User input needed| Q["Ask one question"]
    D -->|Unresolved conflict| H["Hold and record the reason"]
    D -->|Proposed action| C{"Evidence checks pass?"}
    C -->|No after allowed retry| H
    C -->|Yes| A["Prepare a local draft"]
    A --> N["Apply attention and notification rules"]
    N --> U["Request approval if the flow requires it"]
```

The diagram shows the main branches. A hold can also happen before any model call, for example when the configured budget is exhausted. Read [source handling](../lounge/python/lounge/sources.py), [routing](../lounge/python/lounge/model_route.py), the [tool guard](../lounge/python/lounge/agent.py) and [evidence checks](../lounge/python/lounge/retrieval.py) in that order.

| Verdict | Example | What to inspect |
| --- | --- | --- |
| `silent` | A thank-you adds no task. | The previous commitment should survive. |
| `ask` | A relevant application requires a personal qualification that is unknown. | The question should be limited to that qualification. |
| `hold` | Two sources disagree and neither explicitly corrects the other. | Look for the reason and any scheduled recheck. |
| `act` | The corrected deadline is supported by the latest mail. | Check the draft and citations separately from any approval or execution receipt. |

## Data and permissions

- **Public posts.** The public reading flow excludes private record search. A profile can influence relevance. A feedback hint needs matching explicit labels on at least two distinct posts in the same account within 14 days. It stays separate from source evidence. See [notification policy](../lounge/python/lounge/notify_policy.py).
- **Mail and meetings.** [Connections](../lounge/python/lounge/connections.py) limit the local MCP reader to the granted account and tools. A full upcoming-meeting brief requires both calendar and mail citations. Without access, the agent can quote complete reminder lines and list topics to confirm. No mail content is inferred from the reminder.
- **Resuming.** [Scheduled checks](../lounge/python/lounge/service.py) skip meetings past a known start time. Date-only meetings expire after that day. A missing start cannot establish expiry. This safeguard applies to rechecks, so an initially late reminder may still be processed.
- **Model and export boundaries.** Live inference can transfer source material to the configured provider. Only share traces made from synthetic inputs. The [offline demo](../README.md#try-the-agent) has no live model traffic.
- **Attention.** An explicit deadline or meeting within 30 minutes can interrupt focus if the exception is on. Other focused cards wait for a grouped update. Outside focus, saved rules can apply quiet hours, spacing and daily limits. The default digest time for rate-limited items is 09:00.

## What approval means

1. A request binds the proposed content to the evidence used. Editing it requires a new decision. A newer revision blocks the old request or pending action.
2. Approval opens a ten-second cancellation window. For an iPhone approval the [phone session](../lounge/python/lounge/phone_confirm.py) must also confirm automatically after the window. A lost confirmation puts work on hold.
3. The [runner](../lounge/python/lounge/runner.py) checks current evidence. The [file executor](../lounge/python/lounge/executor.py) records a plan before publishing local output. If the result is uncertain, recovery must resolve it before another attempt.

A draft, approval and receipt answer three different questions. What was proposed? Which version did the person accept? What did the executor actually do? In the demo, completed receipts describe mock output. The optional [Codex Mac Agent](../Sources/MacLoungeHost/MacAgent.swift) and native file operations are separate features that can change the Mac.

## Trace a behavior back to a test

| Change to try | Regression coverage |
| --- | --- |
| Correct an already approved task or replay an older revision | [Revisions](../lounge/tests/test_revisions.py) |
| Withdraw access and resume with the right account | [Reminder-only preparation](../lounge/tests/test_notice_only.py) · [Connectors](../lounge/tests/test_connectors.py) |
| Challenge a quote or omit a source | [Claims](../lounge/tests/test_claims.py) · [Public citations](../lounge/tests/test_public_uncited.py) |
| Defer a card, change a daily limit or lose the phone session | [Attention](../lounge/tests/test_attention.py) · [Notifications](../lounge/tests/test_notifications.py) · [Phone confirmation](../lounge/tests/test_phone_confirm.py) |
| Interrupt execution and recover the ledger | [Recovery](../lounge/tests/test_recovery.py) |

For the synthetic demo, start with [the export checker](../lounge/tests/check_export.py). It requires four verdict types and matches each mock receipt to an approval by request ID and content digest. For longer-running workflows, [the improvement step](../lounge/python/lounge/graph/improve.py) compares alternatives for small internal meetings. The user can inspect, approve and roll back the proposed change.
