# MacLounge 153 · Candidate review, 18 December 2026

[Prior measurements](hackathon-152.md) · [Acceptance plan](hackathon-award-goal.md) · [Technology criteria](superpowers/plans/2026-12-16-lounge-langchain.md)

## PR #35 and submission scope

The public reading workflow now loads the allowed history, source and reading skill through guarded tools before the first OpenAI call. The model decides whether the post fits the active profile. A local checklist finishes the public workflow. Private correspondence keeps its approval steps. Missing meeting details use “Needs confirmation”.

Compare all 20 posts across four profiles. Record the decision, draft, latency and provider calls for every case. Keep the original and authorized 80-case experiments separate. The package guide and PR checks identify the measured revision. The following measurements describe earlier snapshots.

Two human ratings and a 28-day trial are outside the submission scope. Continue normal use after submission with the existing account permissions. Review missed commitments, unnecessary alerts and delays as they occur. No longitudinal outcome is claimed.

**Local candidate only.** The five review files belong together. No upload, public release, merge, new personal account connection or real delivery was made. Product acceptance remains open. The deadline is 21 December at 20:00 KST.

## Decision target follow-up · 18 December, 22:29 KST

The goal increased from 72 to 80 correct decisions. The standard configuration reached 80/80 in one full live run **with synthetic source access**. The original inputs still scored 70/80. The 80 expected decisions were identical. No meeting title was used as a substitute for a calendar entry or email.

| Build 153 run | Matches | Median | Longest | Explanation |
|---|---:|---:|---:|---|
| Original fixed inputs, line 72 | 70/80 | 9.18 s | 93.02 s | Ten holds each had a matching access notice. They remain misses. |
| Synthetic access, lightweight only, line 82 | 75/80 | 7.784 s | 20.029 s | Five repeated research review requests were classified as unrelated. |
| Synthetic access, standard routing, line 83 | 80/80 | 8.239 s | 19.326 s | 37 actions with saved drafts, 23 silent decisions, 10 questions and 10 holds. |

The two new runs used the same authorized plan as build 152, SHA-256 `61f0d32b6cbbeb0f36584065e944e970abfbad014583880ea185e1a3df5a561d`. A team-written meeting template supplied ten examples with different topics. A local MCP test grant for calendar and email was revoked after each meeting. The normal routing policy used the precise model on review requests. No labels were sent to a model. The independent review confirmed the counts, input separation and draft hashes. Both runs used the frozen source, with no product change or device reinstall.

The standard run used 267 lightweight calls and 81 precise calls. The 57 public posts had zero private searches. The run produced zero approval requests and zero receipts. All ten meeting runs read the skill and cited both sources. Nine drafts contained the literal topic. The tenth translated it as “presentation-screen” and keeps a false literal check. All ten retained a Korean placeholder for unknown details from the meeting skill. Six quote validation flags affected five holds and one silent decision. The score measures decision agreement on repeated synthetic examples. Draft quality and performance on new tasks remain separate.

The earlier five-file candidate is `../perfect80/MacLounge-ComBba-153-evaluation.zip` relative to the private root below. SHA-256 is `9ff52ff34c4f3b60b34b2e579b5916e2b2a8ab7a74e09b18b3a4865dcf19bb7e`. Page 8, the English guide and the run log changed. Original lines 1–81, the film and the source ZIP are intact. Lines 84–163 contain the complete standard run. All ten checks of the auditor and budget guard passed. To verify offline from `../perfect80/`, run `python3 check80.py englishSealed granted153L granted153` and `shasum -a 256 -c before.sha256 audit80.sha256 release.sha256 submission153.sha256`. The audit manifest covers 1,080 files. Both new model runs exited with code 0.

## Candidate identity

- Source tree `d645ca79ffbeb0d0825c11448361ea95f2cbe9c1`. The 603 source ZIP entries match the corresponding Git blobs. This is a local tree ID. No branch update is required to review it.
- Build 153 and live model runs used `6362829876e59446d7d8341590b8fa5ac304f1d3`. Two translated test expectations changed in `8294ea3`. The evaluator form and its checks changed in `ba3ee3a`. The final Python group chat formatter displays English dates and ISO currency codes. Four added examples initially failed. All 102 room and feed checks passed after the fix. This did not change model decisions, native binaries or the interactive canvas. The two installed apps are both 153. Field order with an older peer has not been checked. Administrative notes are kept outside this frozen archive.
- The Mac and iPhone 13 received in-place updates from 152. One Mac process ran, the existing registration resumed over USB and 60 complete samples arrived in 63.308541 s. Longest sampling gap was 1.099058 s. Native copy, accessibility labels, workflow controls, approval messages and the separate evaluation form use English. Source quotations, original correspondence, stored keys, development fixtures and the host OS retain their own language. The visible control audit does not cover every screen or third-party message.
- Earlier Wi-Fi, manual lock recovery, VoiceOver and QA approval tests remain dated evidence from earlier builds. The new iPhone check covers installation, launch and USB telemetry. No new simulator run or cable manipulation was needed.

## Evidence by judging criterion

| Weight | Stage | Evidence | Limitation |
|---|---|---|---|
| Utility 30 | H1–H2 · T02–T06 | The obsolete action was blocked and the draft moved from Dec 22 to Dec 27. A minimal scripted reference had two additional manual operations. PDF pp. 1–3, run log 19, 22, 25, 66–68, 73. | The four vs two count describes work units. No measured human time savings. |
| Decision quality 25 | H2–H3 · T04–T07 | Line 83 matched 80/80 with granted test sources. The original English run on line 72 matched 70/80. Median 9.18 s, max 93.02 s. Exact silence 23/23. No private search on 57 public posts. Runs 69–72 separate revisions. | Original inputs below both targets. All ten misses were holds when sources could not be read. No titles were passed off as evidence. |
| Completion 20 | H2–H3 · T04–T07 | All three English synthetic cases produced drafts and approval requests with no receipts. The corrected deadline, attachment and latest email were checked against quotes. Ten earlier authorized briefs cited both sources and verified saved files. PDF pp. 2, 4, 6 and 8. | A pending request is not delivery. The earlier real phone QA result was a mock file. |
| Personalization 15 | H4 · T08–T09 | The 954b899 matrix was 80/80. First four posts × four profiles on the English version were 16/16, with four drafts and 12 silent decisions. Each ledger proposed four appropriate changes in 12 scripted test histories, preserved all five negative controls and restored three changes. PDF pp. 5, 7. | The subsets overlap. Median times of 21.83 and 20.95 s exceed 20 s. The same examples appear across profiles. This is a synthetic comparison. |
| Control and traceability 10 | H1–H5 · T02–T10 | Earlier AgentEvals 33/33, A–I and S checks, R05-E and LangSmith comparison remain in the 152 record. This pass covered R01–09 and 51 unique socket acknowledgments on each ledger. PDF pp. 6, 9–10. | No remote evaluation was attributed to the English revision. |

### Why the scores differ

The original 66e6999 sealed result was 70/80. With added access the separate 152 run reached 78/80, missing two public posts. On 1dc2a8c one relevant post was missed and the agent attempted two public-to-private searches with no returned references. A same-key synthetic regression demonstrated possible cross-source interference. Removing private search from the public tool set, narrowing history and candidate lookup, and separating later evidence checks closed those paths. The guidance distinguishes a request with an unspecified field from one in a different field. The 954b899 challenge matched 22/22, including six repeats and sixteen new examples. Results are separate from the original benchmark.

**H0 · T01.** ComBba confirmed individual entry, eligibility and rights to prior code and 97 assets. The authenticated [competition submission form](https://aifactory.space/ko/competitions/9326/submission) showed a file control with no format restriction displayed and a private 500-character memo. The server size limit and acceptance receipt are unknown. The [competition page](https://aifactory.space/ko/competitions/9326) remains authoritative.

**H5 · T10.** The deck is ten pages. The 150 s silent H.264 film includes an illustrated opening (0–15 s), an earlier real iPhone clip (15–23 s) and 127 s of new continuous Playwright interaction with the local English web UI (23–150 s). Raw footage at 16–143 s contains 27 actions and 11 successful requests. Synthetic input, replay, live model calls and physical device observations have separate records. The expanded run log contains 163 lines including summaries. The English guide describes how to reproduce 27 offline records and explains the role of Deep Agents and all supporting technologies.

## Reproduction and private evidence

The private root is `~/orca/worktree-transfer/ml32-supervise-20261216/roadmap-152/award/`. Paths below are relative to it. Do not add device identifiers, provider credentials, raw personal data or private logs to the entry.

| Check | Records |
|---|---|
| App installation, signing and USB | `build-en.sh`, `en-build.exit`, `mac-install153.log`, `phone-install153.log`, `device153.log`, `usb153-verified.log` |
| English and browser | `review-red.log`, `review-green.log`, `en-forms.log`, `en-browser.log`, `film153/events.json`, `layout-en.json`, `probe-en` |
| Live models | `../runs/englishCore15/`, `../runs/englishOpt-1/` through `englishOpt-12`, `englishSealed-verified.json`, `../runs/englishSubset16/`, `mixed153.json` |
| Regression | `en-swift-all.log`, `ship-0/` through `ship-6/` with commands, exit codes and JUnit XML, `en-live.log`, `en-linux.log`, `en-repro.log` |
| Reproduction and handoff | `../ship.sh`, `ship-airgap.log`, `ship-airgap/runs.jsonl`, `assemble-ship.py`, `release/`, `release.sha256` |

The evaluation uses one private cost ledger with an enforced cumulative limit. No personal credentials or billing records are distributed.

The earlier draft `ba3ee3a` received a read-only independent GO with three minor notes. The later candidate fixes the group chat labels, labels the opening reconstruction explicitly and discloses mixed-version UI uncertainty. The physical clip is an earlier QA recording. The film was decoded in full. OCR over one frame per second flagged only a repeated shape in the phone menu at seconds 19–22. Manual inspection showed the English menu and dashboard.

The Mac test invocation used `swift test -j 3` with isolated sample folders and all ten conditional tests enabled. The result was 568 passes. The canvas ran 15 shared and three isolated browser cases. The two English reviewer pages each preserved the 200 original unrated records and rejected files intended for a different reviewer. Logs retain the earlier failures. In particular, the previous-language export differed at record 26 because its proposal rationale changed language. The shipped image replayed with networking disabled and matched both English ledgers without changing the comparator.

## Remaining conditions

1. Preserve the fixed 70/80 as measured. Use separately authorized, sufficiently sourced inputs to measure recovery. A replay or revised label set cannot establish the missing original decisions.
2. Leave historical reviewer forms unrated. They are optional tools.
3. Keep existing permissions and continue normal use after submission. No study is scheduled.
4. Recheck the competition notice and form before a separately authorized upload. Only a server receipt establishes submission. Keep GitHub CI billing blockage separate from local results.

## Previous package verification · 18 December 2026 KST

The prior review candidate was `MacLounge-ComBba-153.zip` in the private root, 19,652,433 bytes. Its SHA-256 is `26bad1b1f85c1815ad6813c15770ad2daeefbbd5ce28ca5380980da991b3b90b`. The source ZIP inside it has SHA-256 `b082a82c516f4ad0b983244ffbcbb90c70e2f93267ee3c6b7c54f0f6bd27ff9c`. The final English form, guide and source were verified on tree `d645ca7`. The existing Claude reviewer returned GO for the final delta, including the source ZIP and the version disclosure, with no new issues. The packaging check independently verified the final run log and hashes after that review.

- All 60 Python test files ran once across seven groups. All exits were zero. There were 1,714 passes and 16 conditional skips. The separate model run covered 15 live cases. Ten Linux sandbox tests covered the remaining Linux-only condition. The live run preceded the final group chat formatting change. The local run included that change. The LangSmith test dependency emitted deprecation and beta warnings.
- The private evidence manifest covers 57 files. From the private root run `shasum -a 256 -c audit153.sha256` and `shasum -a 256 -c release.sha256 submission153.sha256`. The top-level archive was reopened and all five files matched the originals. The separate local guide is `release/05-MacLounge.md`.
- The local submission package is ready for review. No server submission or general product acceptance is claimed.
