# What the agent got right and where it failed

[Watch the example](../README.md#a-deadline-changes) · [Reproduce the correction](../README.md#try-the-agent) · [Trace the implementation](architecture.md#technology-map)

The December 2026 submission used live models on team-written synthetic data. We inspected failures and reran cases during development. **These are regression results.** We did not measure independent accuracy, long-term use or time saved.

## What changed for the person reviewing a reply?

When a deadline changes, someone still has to check the sources and decide what to send. Lounge can block an outdated approval and draft the replacement. In the [recorded example](../lounge/tests/test_deadline_replay.py) the calendar identifies the meeting and the follow-up email supplies December 27. Reintroducing December 22 fails the text check. The reviewer edits the wording and rejects the new version.

| Observation | Sources | Manual steps | Assisted steps | Decision |
| --- | ---: | ---: | ---: | --- |
| R03 | 2 | 5 | 4 | Approve |
| R05 | 2 | 6 | 4 | Open |
| Q14 model run | 1 | 5 | 3 | Open |
| Q14 replay | 2 | 6 | 5 | Reject |
| Median | 2 | **5.5** | **4** | |

Four observations cover two deadline changes. Manual steps count reading each source, comparing dates, stopping a prior action when needed, composing and deciding. Assisted steps count opening the card, checking each source, saving any edits and deciding. We count the decision opportunity even when the request stays open. These are task steps. A person reusing an old reply might need only a one-digit edit.

## Where the agent changed

| Failure | Change | Observations |
| --- | --- | --- |
| Ten reminders could not open mail or calendar. | Prepare a [limited checklist](../lounge/tests/test_notice_only.py) from quoted notification lines and items to confirm. A grant can resume the task. | Original 70/80 → 80/80 on the same labels. Without access the agent still cannot write a full two-source brief. |
| A separate run with access missed two relevant public posts. | Distinguish an omitted field from an unrelated field and isolate public posts from [private retrieval](../lounge/tests/test_retrieval.py). | Build 152 with synthetic access 78/80 → follow-up 80/80. This condition includes additional sources. |
| A post asked someone to check eligibility before applying. The agent could either draft too early or ask an unrelated person. | [Check relevance](../lounge/tests/test_public_eligibility.py) before asking about one unresolved requirement, including instructions phrased as commands. | Without ratings, set A went 31/32 → 30/32 → 32/32. Set B went 28/32 → 32/32. Each set has eight posts × four profiles. |

The [profile example](../README.md#one-paper-four-different-jobs) uses 20 distinct posts across four profiles. We changed the instructions after seeing the first errors. The intermediate setting appears in the evaluation record between the two screenshots.

| Profile instruction | Matching decisions | Unnecessary checklists |
| --- | ---: | ---: |
| Start with broad goals | 76/80 | 4 |
| Require direct relevance | 78/80 | 2 |
| Specify each person’s responsibilities | 80/80 | 0 |
| Keep those limits on eight different posts | 32/32 | 0 |

## How often did the agent interrupt?

In the primary set, the agent stayed silent 440 times, prepared 169 drafts, held 80 tasks and asked 31 questions. A card reached the Mac bridge in 63 of 720 runs. Device arrival and the person’s attention were not measured. No approvals or deliveries occurred in these runs.

| Group | Label errors | Acted or asked when silence was expected | Held or missed an expected action |
| --- | ---: | ---: | ---: |
| Primary after fixes | 0/720 | 0/440 | 0/169 |
| Comparison | 12/512 | 4/296 | 4/136 |
| Earlier | 53/944 | 9/535 | 42/273 |

These groups have different mixes of cases and include repeated inputs. The two error columns cover selected failure modes. They do not sum to every label error.

**What citations prove.** All 169 drafts reference evidence. Of those, 165 had no structured claims. The separate Q14 reply has three, covering the date, owner and task. The [text checks](../lounge/python/lounge/retrieval.py) also inspect draft content. In offline controls we added one unsupported date, amount, time, owner or approval to each draft. The checks detected 845/845 injections across five fixed sentences. That result says little about other wording or general factual accuracy.

## Routing, latency and cost

| Route in the primary set | Decisions |
| --- | ---: |
| Only `gpt-6-luna` | 475 |
| Direct to `gpt-6.2-sol` | 178 |
| Switched from luna to sol | 67 |
| **Total** | **720** |

The [router](../lounge/python/lounge/model_route.py) can promote a lightweight decision once. A decision can require several model requests. All 80 decisions in the profile timing batch started on the precise model.

| Timing batch | Cases | Median | Requests |
| --- | ---: | ---: | ---: |
| No access to ten meetings | 80 | 3.61 s | 179 |
| Synthetic access granted | 80 | 3.82 s | 176 |
| Earlier profile run | 80 | 9.11 s | 104 |
| Follow-up profile run | 80 | 8.84 s | 100 |

The timing batch used 20 inputs with **four recurring texts** and four profiles. It differs from the 20 distinct posts above. Each version ran once. Four follow-up cases exceeded 20 seconds, with a maximum of 118 seconds. Their cause is unknown. The median difference does not establish a speedup.

<details>
<summary>12 batches · 1,099 requests · US$1.24</summary>

The first eleven batches cover the 720 decisions. The last row adds two access recovery cases. Cached tokens are included in input. The figures cover these runs only. No requests were unsettled.

| Batch | Requests | Luna | Sol | Input | Cached | Output | USD |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| sealed-K | 179 | 146 | 33 | 526,043 | 433,117 | 24,016 | 0.1236 |
| granted-K | 176 | 143 | 33 | 519,568 | 426,203 | 25,983 | 0.1257 |
| profiles-K | 100 | 0 | 100 | 318,270 | 256,455 | 9,590 | 0.2697 |
| hist-J | 193 | 134 | 59 | 630,662 | 495,726 | 36,129 | 0.2485 |
| scope-J | 194 | 133 | 61 | 645,659 | 470,552 | 37,076 | 0.3051 |
| base-L | 42 | 33 | 9 | 136,579 | 107,993 | 8,316 | 0.0434 |
| novelbase-L | 42 | 38 | 4 | 135,777 | 108,486 | 9,001 | 0.0297 |
| novelbase-K | 40 | 36 | 4 | 128,718 | 102,378 | 7,972 | 0.0279 |
| novel-J | 41 | 37 | 4 | 131,983 | 105,460 | 8,096 | 0.0277 |
| novelscope-J | 40 | 36 | 4 | 131,120 | 104,828 | 7,925 | 0.0277 |
| contrast-L | 36 | 36 | 0 | 114,850 | 93,114 | 6,399 | 0.0067 |
| t05-live-K | 16 | 16 | 0 | 46,446 | 37,502 | 2,105 | 0.0025 |
| **Total** | **1,099** | **788** | **311** | **3,465,675** | **2,741,814** | **182,608** | **1.2382** |

</details>

## Evidence and reproduction

The follow-up measurements span [J](https://github.com/Two-Weeks-Team/maclounge/commit/459ca5937a971c257c41da1461644633ea92cbf2), [K](https://github.com/Two-Weeks-Team/maclounge/commit/b052f81224e9050cd98420caf25d9af33b8e3a48) and [L](https://github.com/Two-Weeks-Team/maclounge/commit/9b3d802f053e72781513da5983635cc54ad1a11e). Their suffixes identify which version ran each batch. The [submitted source](https://github.com/Two-Weeks-Team/maclounge/tree/834382ba5ac73c5c70d2601c178acdcf0679eb54) predates this public replay guide.

Reviewers with the submission can check file 05 and these line ranges in file 04. The full logs are outside this repository.

| Lines | What to verify |
| --- | --- |
| 409–684 | Profile changes and the eight additional posts |
| 685–686 | Q14 model trace and separate scripted rejection |
| 1019–1738 | Primary batches |
| 1739–2250 | Comparisons and earlier attempts |
| 2251–2253 | Access recovery, separate physical USB rejection and local checks |

The [public Docker replay](../README.md#try-the-agent) checks the Q14 outcome against the recorded draft hash. The [local LangSmith and AgentEvals suite](../lounge/README.md#local-evaluation) scores 33 fixed cases. Neither command repeats provider inference or the device test.
