# MacLounge

**Your Mac checks what changed and drafts a reply. You decide on your Mac or iPhone.**

[![LangChain 1.7.0](https://img.shields.io/badge/LangChain-1.7.0-0B5553?style=flat-square)](lounge/python/lounge/agent.py)
[![LangGraph 1.3.3](https://img.shields.io/badge/LangGraph-1.3.3-126657?style=flat-square)](lounge/python/lounge/graph/compile.py)
[![Deep Agents 0.7.53](https://img.shields.io/badge/Deep_Agents-0.7.53-17664B?style=flat-square)](lounge/python/lounge/agent.py)
[![LangSmith 0.18.0](https://img.shields.io/badge/LangSmith-0.18.0-2A5A80?style=flat-square)](lounge/python/lounge/evaluation.py)
[![Agent Skills 5 skills](https://img.shields.io/badge/Agent_Skills-5_skills-405677?style=flat-square)](lounge/python/skills)
[![AgentEvals 0.0.9](https://img.shields.io/badge/AgentEvals-0.0.9-534D81?style=flat-square)](lounge/tests/test_local_evaluation.py)

<p align="center">
  <a href="docs/images/agent/room.webp"><img src="docs/images/agent/room.webp" width="23%" alt="iPhone living room with a sleeping cat, live Mac memory chart and disk space"></a>
  <a href="docs/images/agent/mac-review.webp"><img src="docs/images/agent/mac-review.webp" width="46%" alt="Mac Lounge window showing a proposed client reply and a choice to approve or reject"></a>
  <a href="docs/images/agent/request.webp"><img src="docs/images/agent/request.webp" width="23%" alt="The same draft on iPhone 13 with Approve and Reject controls"></a>
</p>

The TV in the cat’s room shows live Mac activity. The Mac and iPhone 13 show the same pending reply about a December 17 proposal. This USB test used a separate synthetic example from the deadline change below. Select a screen to zoom in. “Connect Mac Agent” is for [optional Mac commands](#ask-the-maclounge-cat).

[Watch the demo](#a-deadline-changes) · [Replay it locally](#try-the-agent) · [Hackathon entry](#hackathon-contribution) · [Technology map](docs/architecture.md#technology-map) · [Results](docs/evaluation.md) · [Build the apps](#build-and-connect)

## A deadline changes

**You approved a reply promising delivery on December 22. Then the deadline moved to December 27.**

MacLounge blocks the old approval, checks the follow-up email and drafts a correction. Changing the draft requires another decision. In this replay you reject it. Nothing is sent.

<p align="center">
  <a href="https://github.com/Two-Weeks-Team/maclounge/raw/e89d118988ed3b2b0f4ccd79e883b373934d929d/docs/demo/review.mp4">
    <picture>
      <source media="(prefers-reduced-motion: reduce)" srcset="docs/demo/deadline.webp">
      <img src="docs/demo/review.webp" width="760" alt="A follow-up email moves the deadline from December 22 to 27. MacLounge blocks the approved reply, checks the new draft and records a rejection.">
    </picture>
  </a>
</p>

[Download the captioned demo (MP4, 2 min 17 s)](https://github.com/Two-Weeks-Team/maclounge/raw/e89d118988ed3b2b0f4ccd79e883b373934d929d/docs/demo/review.mp4) · [Still frame](docs/demo/deadline.webp) · [See the decision flow](#decision-flow)

The demo replays recorded model calls on synthetic mail and calendar data. The captions are in English. The original messages and drafts stay in Korean. There is no audio.

At **02:01**, a separate test shows a real Mac and iPhone 13 connected over USB. An automated test taps Reject on a synthetic request. The Mac records the rejection with no delivery.

## Hackathon contribution

**ComBba · [2026 LangChain Personal Agent Hackathon](https://aifactory.space/ko/competitions/9326) · [Build 153](https://github.com/Two-Weeks-Team/maclounge/tree/834382ba5ac73c5c70d2601c178acdcf0679eb54)**

The original app paired a spare iPhone with a Mac and displayed live readings in a cat’s living room. For [this entry](https://github.com/Two-Weeks-Team/maclounge/issues/32), I built **Lounge**, a personal agent using LangChain Deep Agents. It reads permitted sources, decides when to stay quiet and prepares drafts. I added a workflow editor, notification rules and a Mac ledger that checks which version you approved.

| Judging criterion | What happened | Where to check |
| --- | --- | --- |
| Usefulness · 30 | Across four comparisons of two deadline changes, the median was 5.5 manual steps vs. 4 with Lounge. Reusing the old reply could take just a one-digit edit. We did not time people. | [Correction handling](lounge/tests/test_revisions.py) · Submission PDF p. 4 |
| Judgment · 25 | In 720 decisions after fixes, the agent stayed quiet on all 440 inputs labeled for silence. Earlier runs had errors. | [Decision rules](docs/architecture.md#from-an-event-to-a-decision) · [Results and limits](#what-we-tested) |
| Task completion · 20 | The calendar identified the meeting. The email supplied the new date. The draft kept the same owner and recipient and went back for review. | Demo 00:21–00:59 · [Agent tools](lounge/python/lounge/agent.py) |
| Personalization · 15 | After seeing errors, we refined four profiles and reran the same 20 posts. Extra checklists fell from four to zero. The researcher kept the paper review while the founder focused on funding applications. | [Relevance tests](lounge/tests/test_task_context.py) · Submission PDF p. 5 |
| Control and traceability · 10 | The old approval could not authorize the edit. Rejecting the replacement left zero deliveries, even after a late approval. | Demo 01:13–02:01 · [Approval checks](docs/architecture.md#what-approval-means) |

The numbers beside the criteria are their weights. The measurements come from the submitted evaluation on repeated synthetic cases. The PDF references are for reviewers with the submission. The linked tests and [offline demo](#try-the-agent) are public.

| What you want to do | Where to start |
| --- | --- |
| Watch a build, inspect disk space or open a folder from the phone | [Mac and iPhone apps](#build-and-connect) · Pair over USB, then optionally use local Wi-Fi. No model required. |
| Check a revised deadline or review a meeting draft | [Lounge](lounge/README.md) · Run the separate agent service or try a scripted workflow without an account. |
| Ask the cat to arrange a window | [Mac Agent](#ask-the-maclounge-cat) · Optional Codex CLI integration. Review the proposed Mac action before running it. |

## One paper, four different jobs

Only the researcher needed to review a paper. The founder, developer and team lead each got an unnecessary checklist. We narrowed the founder’s work to funding applications and made each role’s responsibilities explicit.

<p align="center">
  <a href="docs/images/agent/profiles-before.webp"><img width="48%" src="docs/images/agent/profiles-before.webp" alt="Before, all four profiles got a checklist. Three were unnecessary."></a>
  <a href="docs/images/agent/profiles-after.webp"><img width="48%" src="docs/images/agent/profiles-after.webp" alt="After, only the researcher got a checklist."></a>
</p>

These two views show **one synthetic post** in the submission’s replay viewer. The researcher keeps the checklist. The other three agents stay quiet. Across the same 20 posts we used to refine the profiles, extra checklists fell from four to zero. [See the intermediate setting and eight additional posts](docs/evaluation.md#where-the-agent-changed).

## Try the agent

From the repository root, build the demo and its test image with Docker. Building downloads dependencies. Both examples below run offline without keys, a phone or personal data.

```sh
docker build -t maclounge:demo ./lounge
docker build -t maclounge:review -f lounge/tests/Dockerfile.review ./lounge
docker run --rm --network none maclounge:review
```

Look for `old=blocked date=Dec27 decision=reject new_receipts=0` twice and **2 passed**. The [replay test](lounge/tests/test_deadline_replay.py) feeds [seven recorded tool calls](lounge/tests/fixtures/deadline.jsonl) into the workflow. Rust and the Python reference ledger each check the same draft hash, refuse the outdated date and block a late approval. The edit and rejection are scripted.

**Score 33 recorded cases with LangSmith and AgentEvals** in a separate container.

```sh
docker run --rm --network none maclounge:review lounge eval --engine langsmith-local --out /tmp/score
```

Check for `"controls_caught":true` and `"count":33,"passed":33`. Wait for **exit code 0** after the additional ledger tests. Criteria that also need browser or device tests remain partially verified in Docker. [How local scoring works](lounge/README.md#local-evaluation).

<details>
<summary>Explore a different workflow with mock receipts and a rollback</summary>


Use the demo image above and Python 3 on macOS or Linux.

```sh
out="$(mktemp -d)"
docker run --rm --network none --user "$(id -u):$(id -g)" \
  -v "$out:/out" maclounge:demo lounge run --replay --fixtures demo
python3 lounge/tests/check_export.py "$out/runs.jsonl"
```

Expected output from the checker is **27 records, 18 events and 2 mock receipts**. Open `$out/runs.jsonl` to follow the tools, evidence, decisions and approvals. Look for three rejected internal follow-ups, a proposed switch to notes and a rollback. The demo writes only to its temporary output directory on the host.

[Run the meeting example, compare ledger backends or start the local editor](lounge/README.md#run-without-a-key)

</details>

## Architecture

[![macOS 14+ and iOS 17+](https://img.shields.io/badge/macOS_14%2B-iOS_17%2B-405567?style=flat-square)](Package.swift)
[![SwiftUI](https://img.shields.io/badge/SwiftUI-native-C74B25?style=flat-square)](Apps)
[![Python 3.12 demo](https://img.shields.io/badge/Python-3.12-306998?style=flat-square)](lounge/README.md)
[![Rust ledger](https://img.shields.io/badge/Rust-SQLite-714937?style=flat-square)](lounge/crates)
[![MIT license](https://img.shields.io/badge/license-MIT-475568?style=flat-square)](LICENSE)

[![MCP · read only](https://img.shields.io/badge/MCP-read_only-226959?style=flat-square)](lounge/python/lounge/connections.py)
[![Middleware · tool limits](https://img.shields.io/badge/Middleware-tool_limits-226959?style=flat-square)](lounge/python/lounge/agent.py)
[![Zod · contracts](https://img.shields.io/badge/Zod-contracts-226959?style=flat-square)](lounge/canvas/contracts.ts)
[![Agentic RAG · evidence](https://img.shields.io/badge/Agentic_RAG-evidence-226959?style=flat-square)](lounge/python/lounge/retrieval.py)
[![Sandbox · isolated jobs](https://img.shields.io/badge/Sandbox-isolated_jobs-226959?style=flat-square)](lounge/python/lounge/sandbox.py)

**[Follow all eleven technologies from implementation to tests](docs/architecture.md#technology-map)** · [Decision flow](#decision-flow) · [iPhone dashboard](#what-it-does) · [What we tested](#what-we-tested)

The Mac owns the work history. The phone displays live readings and, when sharing is enabled, lets you respond to review cards. The standalone demo bypasses both apps.

```mermaid
flowchart TB
    Phone["iPhone · dashboard and review cards"] <-->|USB or local Wi-Fi| Mac["Mac · menu bar and LoungeBridge"]
    Mac --- Metrics["System readings and Mac actions"]
    Mac <-->|Local socket| Store[("Mac ledger · SQLite")]
    Sources["Events and permitted sources"] --> Agent["Lounge · LangGraph and Deep Agents"]
    Agent <-->|Evidence and drafts| Store
    Canvas["Local flow editor"] <--> Agent
    Store --> Gate["Check approval and current revision"]
    Gate --> File["Local output file"]
```

| Component | Technology and responsibility |
| --- | --- |
| [Mac](Apps/Mac) and [iPhone](Apps/iPhone) | SwiftUI for the interfaces, [MacLoungeKit](Sources/MacLoungeKit) for shared messages and [MacLoungeHost](Sources/MacLoungeHost) for Mac operations. |
| [Bridge](Apps/Mac/LoungeBridge) and [ledger](lounge/crates) | The Mac talks to `cottaged` over a Unix socket. Rust and a Python reference implementation use SQLite with write-ahead logging. |
| [Workflows](lounge/flows) and [agent](lounge/python/lounge/agent.py) | Python, LangGraph and LangChain Deep Agents run the steps, limit tools and pause for review. MCP provides optional read-only access to mail and calendars. |
| [Flow editor](lounge/canvas) | React, TypeScript and React Flow display editable workflows through a [local server](lounge/python/lounge/server.py). |
| [Native tests](Tests) and [agent tests](lounge/tests) | XCTest, pytest, Rust tests and Playwright cover device interactions, policies, persistence and the editor. A separate LangSmith local evaluation checks recorded behavior. |

## Decision flow

**A follow-up email moves an agreed deadline from the 22nd to the 27th.** You already approved the old draft. The correction stops that pending action. The agent checks the sources, prepares a replacement and asks you to review it again.

```mermaid
sequenceDiagram
    participant S as Source
    participant L as Mac ledger
    participant A as Agent
    participant U as You
    S->>L: Correction arrives before execution
    L->>L: Block the old approval
    L->>A: Check the updated event
    A->>S: Read permitted calendar and mail
    S-->>A: Corrected deadline
    A->>L: Return draft and evidence
    L->>L: Check citations and revision
    L->>U: Request review of the new draft
    U->>L: Try the old date again
    L-->>U: Refuse the unsupported date
    U->>L: Edit the wording with the correct date
    L-->>U: Issue a fresh request for this version
    alt Reject the edited draft
        U->>L: Reject the request
        L->>L: Record rejection without execution
        U->>L: Try to approve after rejection
        L-->>U: Deny the late approval
    else Approve instead
        U->>L: Approve this version
        L->>L: Allow cancellation for 10 seconds
        opt Approval came from iPhone
            L->>L: Require confirmation from the same session
        end
        L->>L: Recheck before local output
    end
```

This is one synthetic correction scenario. The Lounge executor produces a local file. It does not deliver mail, update a calendar or run a Mac command. Native Mac Actions and the optional Codex integration have separate controls.

- **Stay quiet.** Record duplicates and simple thanks without asking a model. Hold conflicting evidence for review.
- **Personalize.** A paper review can matter to a researcher and stay quiet for a founder focused on funding applications. A missing eligibility fact can trigger one question when the activity fits.
- **Choose a model.** Routine changes take the lightweight route. More involved inputs can start on the precise route. An uncertain lightweight decision can escalate once.
- **Respect focus.** Defer ordinary cards while focused, then group them. A configurable exception lets an explicitly imminent meeting or deadline through.

[Follow the checks in code](docs/architecture.md) · [Configure model routes and budgets](lounge/README.md#notification-baseline)

## What it does

<p align="center">
  <a href="https://www.linkedin.com/feed/update/urn:li:activity:7538983720821837824/">
    <picture>
      <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/one-room.webp">
      <img src="docs/images/one-room-motion.webp" alt="On a real iPhone, the cat jumps onto the TV showing live Mac CPU history. The shelf shows free disk space, and the bowls track CPU and memory." width="288">
    </picture>
  </a>
  <br>
  <a href="https://www.linkedin.com/feed/update/urn:li:activity:7538983720821837824/">Watch the 16-second demo on LinkedIn</a> · <a href="docs/images/one-room.webp">Still frame</a>
</p>

I wanted a cat on my desk without one walking across my work. The iPhone I used for automated tests was already plugged in, so I gave it a living room. The TV plots my Mac’s CPU and memory history. As the Mac gets busier, the food and water levels drop. Tap a bowl to see the numbers.

<details>
<summary>Explore the living room, disk review, Mac actions and connection options</summary>

- **Inspect disk space on your Mac.** Open **Inspect Disk Space…** from the MacLounge window or menu bar. Compare downloads, review storage categories, or estimate compression savings. [Disk Space](docs/disk-space.md) works without pairing. Live scans require Python 3.14 from python.org or Homebrew.

- **Check the living room.** A registered iPhone always opens on the living room, in portrait or landscape and at any text size. The TV shows live history once a compatible Mac connects. Tap the food bowl for CPU or water for memory. Each number shows usage and each bowl holds the percentage left. A dash means the reading is unavailable. Memory Pressure (Normal, Warning, or Critical) shows under the TV. Tap the cat to pet it, or tap the yarn ball once to draw its gaze and twice to bring it over to play.
- **Watch the light change.** The room follows your Mac’s appearance. iPhone display brightness subtly affects the room. The window estimates daylight and the Moon’s position and phase for Seoul without requesting your location.
- **Follow one graph.** The TV switches between CPU and memory history every five seconds. Tap the TV title and choose **Keep CPU** or **Keep Memory** to follow one graph, or **Automatic** to resume switching. Tapping a bowl also keeps its graph. The iPhone remembers your choice when you reopen the app. Choose a 10-, 30-, or 60-minute view. Gaps show periods without readings.
- **Decorate the living room.** On the Mac, open **Decorate Lounge…** and choose Terracotta or Sage. Drag the cushion, paper box and yarn ball to swap their places, or use **Move to…**. Click **Save**. The Mac shows **Applied on iPhone** once the phone confirms the layout. The theme colors the iPhone room's walls and floor, and the cat rests on the cushion, sits in the box and plays at the yarn ball where you put them. With Reduce Motion on, the cat keeps the same day as still poses. Choose **Invite to Your Mac** to send the cat across the desk. To keep the cat on your iPhone, open **Settings → Cat Visits** on your Mac and turn on **Keep Cat Visits Quiet**.
- **Find large files.** Turn on **Show Disk Space on iPhone** on your Mac. On your iPhone, tap the drive in the room, then **Review Files**. Select a file from your favorite folder and tap **Show in Finder**. To move it, review the selected file and destination drive before confirming.
- **Switch folders.** Choose a new **Favorite Folder** on your Mac. The previous file list and any open move confirmation close on your iPhone at the next update. Tap **Review Files** for the new folder. A move already in progress continues.
- **Get a low space alert.** Choose a free space threshold on your Mac. If space stays below it for two minutes, tap the storage alert on your iPhone to open the same file review.
- **Run a Mac action.** Open **Mac Actions** from the menu to choose **Open Folder**, **Show All Windows**, or **Capture Screen**. Use the Mac app to choose the folder that **Open Folder** opens.
- **Stay connected.** Register once over USB. With local network access and both devices on the same Wi-Fi network, MacLounge can switch to Wi-Fi when you unplug and return to USB when you plug back in. On the iPhone, a checkmark beside the cable or Wi-Fi icon shows a live connection. Tap the icon for the full status.
- **See readings on the Mac too.** The MacLounge window and menu bar menu show the connection status, current CPU usage, and memory pressure.

[How the companion artwork works](docs/cat-companion-art.md)

</details>

## Build and connect

To run MacLounge today, build from source with macOS 14 or later, an iPhone with iOS 17 or later, Xcode, XcodeGen, and a data-capable USB cable.

```sh
git clone https://github.com/Two-Weeks-Team/maclounge.git
cd maclounge
xcodegen generate
open MacLounge.xcodeproj
```

1. Run the **MacLoungeMac** scheme on your Mac.
2. In the **MacLoungePhone** target's **Signing & Capabilities**, select your development team. Connect and trust the iPhone, turn on Developer Mode, and run **MacLoungePhone** from Xcode with the iPhone selected.
3. Tap **Show Registration Code** on the iPhone. On the Mac, select the USB device, enter the code, and click **Register**.
4. For Wi-Fi fallback, allow local network access when prompted and keep both devices on the same network. USB works with local network access off.

### Bring the cat to your desktop

Choose **Invite to Your Mac** on the iPhone. Click and hold to pet the cat, touch its tail, or drag and release it. Right-click for **Feed**, **Play with Pointer**, **Show All Moves** and other [activities](docs/cat-companion-art.md). Click to stop pointer play. To end the visit, choose **Go Home** or tap **Call Home** on the iPhone. The typing animation uses time since the last key press and reads no key content.

### Ask the MacLounge cat

Install Codex CLI on the Mac, run `codex login`, then open **Mac Agent…**. Ask a question or try “Move Safari to the left half of the screen.” To ask from your registered iPhone, turn on **Allow iPhone requests** and choose **… → Mac Agent** on the phone. Quitting MacLounge turns this off.

Each request sends your text and the cat’s current visit status to Codex. The cat lives on the iPhone and works on the Mac. Use **Invite to Your Mac** on the phone to start a visit.

Review the target window or the entire AppleScript before pressing **Run on Mac** or **Run & Share Result**. Scripts run with your Mac account’s permissions. Cancel anything you don’t understand. Window control needs **Accessibility** and macOS may ask for **Automation** access to individual apps. For phone requests, the reply or a short preview of the result goes back to the registered iPhone.

### If readings stop

Keep MacLounge open on both devices and your iPhone unlocked. While waiting or paused, tap the question mark beside the status at the top left of the room for **Connection Help**. Reconnect with a USB data cable or join the same Wi-Fi network. If Wi-Fi fails, check Local Network access for MacLounge on iPhone and on macOS where available. Your registration survives a disconnect. **Updates Paused** shows when the last readings arrived and whether they came over USB or Wi-Fi. Keep **Connection Help** open to see when live readings return. Mac actions become available again when live readings resume.

## Permissions and data

- **Lounge.** Replays use fixtures. Live mode can send source text to the selected model provider. Public posts cannot search private mail or calendars. Treat traces, exported arguments and local databases as private. [Inspect data boundaries](docs/architecture.md#data-and-permissions).

- The Mac sends readings to the registered iPhone over USB or local Wi-Fi. Turn on **Show Disk Space on iPhone** to show **Disk Free / Total** for the Mac's home volume.
- With sharing on, **Review Files** requests the favorite folder name, the names, sizes and modification dates of up to eight files, and available destination drive details. Even small files can be included. The iPhone also receives the results of Finder and move requests. **Inspect Disk Space…** runs separately on the Mac and keeps its scan results there.
- If MacLounge can’t confirm the Finder selection, open **System Settings → Privacy & Security → Automation** on your Mac. Turn on **Finder** under **MacLounge**, then tap **Show in Finder** again on your iPhone.
- To have the cat point to the selected file, open **Settings → Cat Visits** on your Mac. Under **Point to Files in Finder**, check Accessibility access. Keep Finder in front while the cat points. Switching to another app ends the pointing visit. **Show in Finder** works even if you leave this off.
- To use **Capture Screen**, open **Screen Recording Settings…** in the Mac app and click **Open Screen Recording Settings**. Enable MacLounge in System Settings and reopen it if macOS asks. Captures stay on the Mac in **Pictures/MacLounge**.

## What we tested

The app and the agent have different test environments. The correction replay and the physical phone test used separate synthetic requests.

| Check | Observation | Scope |
| --- | --- | --- |
| [Device connection](https://github.com/Two-Weeks-Team/maclounge/pull/2) | 3,383 authenticated updates in one hour | MacBook Pro and iPhone 13 over USB. [Wi-Fi recovery](https://github.com/Two-Weeks-Team/maclounge/pull/3) was tested separately. |
| Physical device review | A scripted rejection on iPhone 13 reached the Mac over USB. No receipts or deliveries followed. | Separate synthetic meeting on QA apps. The deadline example above was replayed separately. |
| Agent decisions · December submission record | 440 silent, 169 act, 80 hold and 31 ask across 720 decisions | Repeated synthetic cases across development revisions after fixes. These counts describe behavior. They do not estimate real-world accuracy. |
| Draft checks | 165 of 169 drafts had no structured claims. The checker detected all 845 injected examples. | Five fixed unsupported expressions applied to each draft. Free-form factual accuracy remains unmeasured. |

The [evaluation guide](docs/evaluation.md) breaks down the model routes, costs, slow responses and earlier failures. The decision counts and draft checks come from the submission’s evaluation notes. The raw submission logs are outside this repository. The Docker demo above exercises a smaller, scripted set. It does not reproduce those model runs or device measurements. [Earlier results and limitations (Korean)](lounge/EVIDENCE.md)

## Project status

The iPhone and Mac apps are available to build from source. Distribution work is tracked in [M3](https://github.com/Two-Weeks-Team/maclounge/milestone/3). See the [roadmap (Korean)](docs/ROADMAP.md), [milestones](https://github.com/Two-Weeks-Team/maclounge/milestones) and [release procedure](docs/RELEASE.md).

[![Local CI on macOS](https://img.shields.io/badge/local_CI-macOS-14665B?style=flat-square)](docs/local-ci.md)
[![Main commit history](https://img.shields.io/badge/main-commit_checks-44546A?style=flat-square)](https://github.com/Two-Weeks-Team/maclounge/commits/main/)

[Local CI](docs/local-ci.md) runs four jobs on a maintainer’s Mac. The badges link to instructions and commit history. Open a commit’s checks for its actual result. GitHub-hosted workflows run only on manual dispatch.

## Contribute

1. [Open an issue](https://github.com/Two-Weeks-Team/maclounge/issues) with the platform, expected behavior and a minimal reproduction. Use synthetic data and remove secrets and personal paths.
2. For native changes, run `swift test` and exercise the affected screens with the **MacLoungePhone** UI tests. For agent changes, follow the [Lounge checks](lounge/README.md#verification-and-regenerating-material).
3. Open a pull request with the change, commands run, results and anything you could not verify. Include screenshots for visual changes.

[MIT license](LICENSE) · MacLounge is an independent open-source project. Mac, macOS, and iPhone are trademarks of Apple Inc.
