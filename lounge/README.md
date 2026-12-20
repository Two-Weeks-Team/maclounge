# Lounge · MacLounge #32

[MacLounge](../README.md) · [Architecture and decisions](../docs/architecture.md) · [Quick Docker demo](../README.md#try-the-agent)

[Field checks and earlier records](H5.md) cover the earlier device tests and the live model baseline.

[Follow-up review guide](REVIEW.md) explains Docker reproduction, the Swift socket test, optional read access and how to prepare material for independent reviewers.

The lounge finds evidence in documents and meetings you read and prepares drafts. During focus it holds cards that are not urgent. If you keep declining follow-up emails for internal meetings, it proposes turning them into notes. **The current reproduction covers synthetic inputs and mock execution only.** [Evidence](EVIDENCE.md) separates versions, results and what was not verified. H5.md, REVIEW.md and EVIDENCE.md are development records written in Korean.

## Run without a key

Start at the repository root. Use macOS or Linux, Python 3.12, Rust stable and Node 22.12 or later. Installing dependencies needs internet access. Run the three command blocks below in the same shell. requirements.lock pins every runtime Python dependency with its hashes. maturin and pytest are installed separately for building and testing. Cargo.lock pins the Rust crates and canvas/package-lock.json pins the npm packages.

```sh
python3.12 -m venv .venv
unset CONDA_PREFIX
. .venv/bin/activate
export LANGSMITH_TRACING=false LANGCHAIN_TRACING_V2=false
export LOUNGE_HOME="$(mktemp -d)"
cd lounge
python -m pip install --require-hashes -r requirements.lock
python -m pip install maturin==1.16.0 pytest
(cd canvas && npm ci && npm run build)
maturin develop --locked --extras eval
cargo build --locked -p cottaged
export PATH="$PWD/target/debug:$PATH"
lounge init --preset 1
lounge doctor
```

```sh
work="$(mktemp -d)"
lounge run --replay --fixtures meeting --out "$work/meeting"
lounge run --replay --fixtures demo --out "$work/demo"
python tests/check_export.py "$work/demo/runs.jsonl"
LOUNGE_REF=1 lounge run --replay --fixtures demo --out "$work/reference"
python tests/check_export.py "$work/reference/runs.jsonl"
lounge eval --out "$work/eval"
cat "$work/eval/metrics.json"
```

Each fixture writes to a new temporary database under its output path and exports `runs.jsonl`. Use a new path for each run. Data does not mix with the long-running service, which keeps its own `LOUNGE_HOME`. Output can contain source text and arguments, so share synthetic examples only.

- `meeting` reads the earlier state, the calendar and the mail, makes a grounded decision and draft, and simulates the user's approval. It moves the test clock 11 seconds past the approval and creates exactly one file.
- `demo` covers a document read for 120 seconds and revisited, before and after a meeting, focus and the daily report, questions and silence. After the user declines internal-meeting emails three times, it simulates the night and the next morning. It reviews and approves the before-and-after path in which seven of nine meeting drafts change, then compares the next meeting's note with the email draft after the change is undone. The expected output is 27 lines, including 18 events and the flow history, and two mock receipts.
- `eval` compares against [sealed synthetic expectations](quality/SEALED): 120 decisions, the same 20 documents for each profile, 20 improvement cases and separate stress cases. All 12 improvement tests expect the proposal to be held. These results do not stand for independent reviewers' judgments, real success rates, time saved or model speed.

## Local evaluation

Continue in `lounge/` with the environment and temporary `work` directory above. The `eval` extra installs AgentEvals. Allow several minutes for both ledgers. The [Docker alternative](../README.md#try-the-agent) includes the same fixtures.

```sh
python -m pytest -qs tests/test_deadline_replay.py
lounge eval --engine langsmith-local --out "$work/local-evaluation"
```

1. **Correct a date.** The [Q14 replay](tests/test_deadline_replay.py) pairs the synthetic case in [live_cases.json](tests/fixtures/live_cases.json) with [recorded tool arguments](tests/fixtures/deadline.jsonl). Source names resolve to the IDs created in this run. Quotes remain unchanged. The graph uses a local test model and a synthetic MCP server. Both ledgers must produce the same draft hash, block the old approval, require a new decision after an edit and reject a late approval.
2. **Score trajectories.** The [local evaluation](python/lounge/evaluation.py) freezes 33 cases, seals the ledgers and runs LangSmith locally with uploads off. AgentEvals checks required and allowed tools, ordered approvals and reads whose order can vary. The ledger checks decisions, citations and effects separately. The report in `evaluation.json` should show 33 passes and `controls_caught` set to true.
3. **Check the exit status.** The command then runs additional pytest checks on the Rust and reference ledgers. Inspect `criteria.json` and `criteria-*.xml` in the output directory. Some criteria also depend on browser or device tests. Those remain partial here. The [full local CI](../docs/local-ci.md) runs those suites separately.

These commands do not call a model provider. The [December measurements](../docs/evaluation.md) used live models on synthetic inputs.

## Notification baseline

See the [hackathon requirements and acceptance table](../docs/superpowers/plans/2026-12-16-lounge-hackathon.md) for the order of H0–H5 and T01–T10. Read it with the [implementation order of the eleven technologies](../docs/superpowers/plans/2026-12-16-lounge-langchain.md) and the [separate local LangSmith evaluation](EVIDENCE.md#langsmith-로컬-분리-평가). The separate evaluation checks a method under development. The commands below run the existing synthetic replay.

Items A–I in the [notification acceptance criteria](../docs/superpowers/plans/2026-12-16-lounge-notifications.md) are checked in order. [Counterexamples and results for the baseline](EVIDENCE.md) are recorded separately. After the installation above, run these in `lounge/` with synthetic data. Passing the existing tests alone does not show that further counterexamples are resolved.

```sh
(
  set -e
  unset LOUNGE_LIVE_DECISION LOUNGE_MODEL
  export LOUNGE_HOME="$(mktemp -d)"
  LOUNGE_REF=1 python -m pytest -p no:cacheprovider -q -rs tests/test_revisions.py tests/test_attention.py tests/test_dates.py tests/test_claims.py::test_every_scene_passes_and_checks tests/test_rooms.py::test_the_rule_picks_chatgpt_by_default_and_never_falls_back tests/test_live_decision.py
  LOUNGE_REF=1 lounge scenes --out "$LOUNGE_HOME/ref"
  env -u LOUNGE_REF lounge scenes --out "$LOUNGE_HOME/rust"
)
```

A live decision first picks a [model route](python/lounge/model_route.py).
- Everyday changes use the lightweight route.
- A review request, attachment, link or image uses the precise route.
- When the lightweight route cannot decide because information is missing or conflicting, it is promoted once to the precise route of the same provider.

These environment variables set the routes.
- `LOUNGE_MODEL_ROUTES`: `{"light": "...", "precise": "..."}`. Without it, both routes use `LOUNGE_MODEL`.
- `LOUNGE_MODEL_COSTS`: the confirmed price per call for each model. On-device models (apple, ollama) count as 0.
- `LOUNGE_MODEL_BUDGET`: a daily limit in the form `{"calls": n, "input_bytes": n}`.

When the provider cannot be reached, a price is not confirmed or a limit is exceeded, no model is called. The event is held with a manual alternative.

Skipped live model tests are counted separately from passing replays. Scene results are records with a mocked recipient. New features are verified with the table above together with the full test suite below.

## Verification and regenerating material

```sh
cargo fmt --check
cargo test --workspace --locked
LOUNGE_KILLS=100 python -m pytest -qs
LOUNGE_REF=1 python -m pytest -q tests/test_expression.py
(cd quality && shasum -a 256 -c SEALED)
(cd canvas && npx playwright install chromium && bash check.sh)
(cd canvas && node materials.mjs "$work/demo" "$work/eval" "$work/materials" "$(git rev-parse HEAD)")
```

The last command recreates an earlier development demo. The narrated submission was produced separately. This command needs FFmpeg, a Korean font and the Playwright captures from the previous step. In a source ZIP, replace the Git command with the commit ID in the ZIP comment. The output is an editable HTML file, a 10-page PDF and a silent MP4 explained by captions. The registered team name is ComBba. Page 9 of that guide separates synthetic replay from the separate live model baseline. To produce only the PDF, add `--guide-only` after the commit ID. The HTML-based explainer film is separate from recordings of the real apps.

Policy previews and PDF reading run as isolated jobs. macOS uses the built-in `sandbox-exec`. Linux and containers use the kernel's Landlock and seccomp. No extra permission or host configuration is needed. A job reads only system libraries, the interpreter and the shared library folders it links, its packages and their data, and its own input. It cannot read other files inside or outside the home folder or other temporary folders, and it writes only to its own work folder. It cannot start other programs or open sockets. Time is limited to 60 seconds of CPU and 120 seconds of wall clock, and memory to 1.5 GB. On Linux the kernel limits the address space. macOS does not enforce this limit, so the parent reads the job's resident memory every 0.2 seconds and stops it when it is over. On macOS a short excess between checks is therefore not prevented. Where isolation is unavailable, the job is held: no improvement proposal is made and sharing the PDF is refused.

The mail and calendar MCP uses only a loopback server on this computer. Set `LOUNGE_MCP_URL` and allow one account with `lounge mcp grant --account gmail:work`. The server's tool list is fixed at that moment, and afterwards only `read_mail` and `read_calendar` are called. The reader refuses or stops reading in these cases: an event from another account, a changed tool list or address, no response for 15 seconds, a tool error, a non-text result, or after `lounge mcp revoke`. A changed list needs a new grant. An upcoming meeting without an account grant may still use the received reminder alone to prepare a local checklist. Temporary reader failures put the work on hold. Source text is untrusted input.

Mail that only greets, thanks or shares is recorded quietly without calling a model or showing a card. Existing commitments in the same thread stay as they are. If a correction, request or date follows the thanks, it is decided as usual. Even during focus, when the text has a deadline or meeting more than 0 seconds and at most 30 minutes away, the card and the cat's state get the same key and an urgent mark, once. The time is computed from the time received and the source's time zone. An urgency mark added by the sender, a cancellation, negation or quotation, a different date, or content already replaced by a newer version is not treated as urgent. `lounge urgent off` turns this exception off.

The Docker commands are below. See [Evidence](EVIDENCE.md) for image builds and container results. The image pins its base images by digest and installs the Python dependencies from requirements.lock with hash checking.

```sh
docker build -t lounge:issue32 .
mkdir -p "$work/container"
docker run --rm --user "$(id -u):$(id -g)" --network none -v "$work/container:/out" lounge:issue32 lounge run --replay --fixtures demo
python tests/check_export.py "$work/container/runs.jsonl"
```

## Service and control

`lounge run --replay` opens a local socket and port 7788 on 127.0.0.1. In another shell with the same virtual environment and LOUNGE_HOME, run `lounge canvas` or `lounge watch`. `--no-canvas` turns the server off. Input that does not match the recording key cannot be replayed. `--fixtures demo` is a separate one-off run.

| Task | Command |
| --- | --- |
| View and export history | `lounge trace --event EVENT_ID`, `lounge trace --export runs.jsonl` |
| Review a new request after editing | `lounge approve REQUEST_ID --edit args.json` |
| Approve, reject, cancel within 10 seconds | `lounge approve REQUEST_ID`, `lounge approve REQUEST_ID --reject "reason"`, `lounge cancel REQUEST_ID` |
| Check preference candidates | `lounge correct VERDICT_ID silent --note "reason"`, `lounge prefs list`, `lounge prefs confirm PREF_ID` |
| Inspect and change flows | `lounge graph show meeting`, `lounge graph edit meeting --version 1 --file flow.json`, `lounge graph history meeting` |
| Improve and restore | `lounge improve --now`, `lounge proposals list`, `lounge proposals approve PROPOSAL_ID`, `lounge graph rollback meeting --to 1` |
| Delete from the ledger | `lounge forget --event EVENT_ID`, `lounge forget --all` |

Deletion applies to the events and related material in that store. Original input files, separate exports and external backups remain. The default profile and flow versions remain after deleting everything. To connect the Mac app, use the same default path, `~/Library/Application Support/Lounge`. The isolated tests above do not connect the app. Build the Mac app as described in the [main README](../README.md). Accessibility collection needs macOS permission, and sharing with the iPhone is optional.

## Implementation notes

- The existing MacLounge cat, system status, iPhone living room, communication and build are reused. This entry adds the Mac LoungeBridge, accessibility sampling and its queue, cards, WKWebView and iPhone responses.
- [Flows](flows) compile with LangGraph. The [agent](python/lounge/agent.py) uses `create_deep_agent` from the Deep Agents SDK with read tools, a verdict, drafts and `interrupt_on`. Model responses in replay are hand-written synthetic tool calls. An approval requires matching hashes of its content and evidence, and an edit needs a new approval. The executor takes an approved receipt only once.
- The Rust and Python reference implementations use a SQLite WAL ledger. Some logic, including checkpoints, recovery, signals, versions and proposals, lives in a shared Python layer. [Improvement](python/lounge/graph/improve.py) is limited to small internal meetings. In an isolated replay it compares the last 14 days with the flow's development cases. The scheduled run is at 02:00 Korea time and the card arrives at 08:00. An approved version applies to new events only.
- Field verification remains. Synthetic replay has no external model calls and no real mail or calendar access. The service's model route can send material to the configured external provider. After approval it only prepares a local file; it does not send, change a calendar or run Mac commands. Local JSON import and named public feeds are supported. Model calls and mail and calendar reads were checked against local mock servers. These replay commands do not verify live accounts, hosted traces, physical devices, a fresh Mac installation or a four-week evaluation. See [device checks and measured limitations](../README.md#what-we-tested) for separate results.
