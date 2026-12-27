# Agentic SwiftPM token efficiency audit

[Build instructions](../Agentic%20SwiftPM/Core/Workspace/Conversation.swift#L67) now ask the model to group independent reads in one reply, wait for results, then group independent edits to different files. The existing queue still checks and applies each call in order. A provider can return one call at a time.

## Build This Plan

[The button](../Agentic%20SwiftPM/Features/Chat/ChatPane.swift#L318) stores the selected message ID. [The queue](../Agentic%20SwiftPM/Core/Workspace/TaskQueue.swift#L364) resolves it when work begins. If the only finished plan in the last nine messages is the last message and matches the selection, remote models get “Yes, build it.” Otherwise the request includes the selected plan once and omits its matching history entry. Apple always uses this second path because its session can trim earlier turns. The original chat stays intact.

The short Plan case compares [the rerun before this change](after-batching.csv) with [the new trace](after-plan.csv). Both include batching. LongPlanLegacy and LongPlan in the new trace compare the old button's prompt with the current button using the same synthetic plan of about 1,000 estimated tokens. The longer fixture adds 40 layout checks to stress the context size. Each case uses two planning requests and three Build requests and verifies the same final files.

| Provider | Short plan before → after | Long plan before → after | Long plan savings |
|---|---:|---:|---:|
| Apple On-Device (proxy) | 4,204 → 4,117 | 10,907 → 7,947 | 27.1% |
| Apple Cloud (proxy) | 3,931 → 3,844 | 10,637 → 7,676 | 27.8% |
| ChatGPT | 3,909 → 3,841 | 10,613 → 7,673 | 27.7% |
| OpenCode Go | 3,989 → 3,922 | 10,694 → 7,754 | 27.5% |
| Advanced | 3,956 → 3,888 | 10,660 → 7,719 | 27.6% |

These totals include planning and building. Planning costs stayed constant. The Build stage alone saved 34.8–36.0% for the long fixture. Each Build request still needs one copy of the plan. Savings depend on plan length and how often the model receives that context. The short example saved 67–87 estimated tokens. All non-plan traces matched the prior run.

## Before and after batching

The [original trace](baseline.csv) and [updated trace](after-batching.csv) each reproduced twice. The two-file Build produced identical files with six serial requests or four grouped requests. Both use five tool calls. Only the number of model round trips changes. The estimates include the revised instructions.

| Provider | Before, serial | After, serial | After, grouped | Saved vs. before, serial |
|---|---:|---:|---:|---:|
| Apple On-Device (proxy) | 5,822 | 5,810 | 3,813 | 34.5% |
| Apple Cloud (proxy) | 5,278 | 5,266 | 3,451 | 34.6% |
| ChatGPT | 5,093 | 5,081 | 3,382 | 33.6% |
| OpenCode Go | 5,346 | 5,334 | 3,497 | 34.6% |
| Advanced | 5,308 | 5,296 | 3,471 | 34.6% |

**Interpretation.** The replay scripts both behaviors. It cannot measure how often a live model follows the instruction. With the same serial calls the shorter prompt alone saves 12 estimated tokens per two-file Build. The original remote Batched comparison already supported grouped calls. Replaying those same groups saves 8 estimated tokens per provider. The larger savings above depend on switching from serial to grouped calls. Apple rows simulate the same grouping without running Apple's models.

Counting each of the 35 provider and workflow pairs once, replacing only Multi with Batched in the updated run and excluding Retry, the estimate falls from 134,157 to 124,834 (6.95%). This synthetic mix gives each workflow equal weight. Small, Plan and Fix each save six tokens per provider. Ask, Check and Long are unchanged.

## Reproduce the measurements

From the repository root on macOS with Xcode and Python 3, run the following command.

```sh
bash Benchmarks/run.sh > /tmp/agentic-replay.csv
```

The runner compiles the app core with a benchmark-only provider replacement, runs the full matrix twice, checks for identical CSV output and prints a summary to stderr. It uses temporary projects and scripted responses without model connections or credentials. Compare with the [latest trace](after-plan.csv) using `diff -u Benchmarks/after-plan.csv /tmp/agentic-replay.csv`. To summarize a saved run, use `python3 Benchmarks/summary.py < Benchmarks/after-plan.csv`.

## Baseline before batching

All 35 cases and six extra remote comparisons passed. Values are cumulative **estimated input plus output tokens**. Compare workflows within each column. These numbers cannot rank models by cost or quality.

| Workflow | Device | Cloud | ChatGPT | Go | Advanced |
|---|---:|---:|---:|---:|---:|
| Ask | 1572 | 1572 | 1559 | 1605 | 1587 |
| Small | 2568 | 2297 | 2263 | 2330 | 2312 |
| Multi | 5822 | 5278 | 5093 | 5346 | 5308 |
| Plan | 4210 | 3937 | 3915 | 3995 | 3962 |
| Fix | 4734 | 4463 | 4418 | 4533 | 4493 |
| Check | 1764 | 1764 | 1741 | 1797 | 1778 |
| Long | 7161 | 7161 | 7325 | 7283 | 7211 |
| Batched | — | — | 3390 | 3505 | 3479 |
| Retry | — | — | 2363 | 2444 | 2419 |

Device and Cloud represent Apple On-Device and Apple Cloud. Go represents OpenCode Go. Advanced uses a fixture model ID. Batched and Retry are extra comparisons for Multi and Check respectively.

| Case | Script and success check |
|---|---|
| Ask | Read the view and greeting, explain their relationship and leave all files unchanged. |
| Small | Read Greeting.swift and change hello to welcome. |
| Multi | List files, read both sources, change the greeting and change the view font to headline. |
| Plan | Read the greeting, parse a finished plan and submit Build This Plan. Expect the same edit as Small. |
| Fix | Diagnose a misspelled variable, verify Apply Fix is available, reread the view and correct only the name. |
| Check | Search for greeting and read the view. Return a review without edits. |
| Long | Ask eight styling questions, then repeat Ask. Verify all nine replies and unchanged files. |

## Original audit findings

1. **Group independent operations in Build.** [A session accepts several calls per answer](../Agentic%20SwiftPM/Core/Providers/RemoteModel.swift#L47). Each new request carries earlier calls and their results. In Go, the serial request grew from 2,709 to 4,103 bytes. Batched saved 1,841 estimated tokens on Go, 1,703 on ChatGPT and 1,829 on Advanced. The updated run above includes the new Build instruction. The loopback test checks paired results, both edits and a single undo group.

2. **Limit irrelevant chat history.** [The queue takes the last nine entries](../Agentic%20SwiftPM/Core/Workspace/TaskQueue.swift#L364) regardless of their size. Long carried 7,990 bytes of earlier chat across 11 requests per provider, about 2,000 estimated tokens. The final Go question cost 2,343 versus 1,605 in a fresh chat, a 46% increase for the same scripted answer. A policy that retained half the history bytes would save roughly 1,000 tokens over this fixture. Test a size budget that keeps relevant decisions and recent references. Removing everything would risk losing intent. The Apple estimate assumes untrimmed history.

3. **Avoid unnecessary retries on large requests.** [Each request](../Agentic%20SwiftPM/Core/Workspace/TaskQueue.swift#L492) allows two retries for a reply failure. One simulated busy response before Check's final answer repeated 622–647 estimated input tokens, raising attempted volume by about 36%. A rejected request may never reach inference. Preserve recovery for transient failures and separate attempted bytes from any future provider usage data. Avoid treating every retry as billable waste.

4. **Remove duplicated handoff text where safe.** [Build This Plan](../Agentic%20SwiftPM/Features/Chat/ChatPane.swift#L318) originally copied the plan into the new prompt. [Apply Fix](../Agentic%20SwiftPM/Core/Workspace/TaskQueue.swift#L135) copies both the error and explanation. The same entries also appear in recent history. Dropping those two history entries on Apply when the prompt contains both would save 588 bytes across three requests, about 147 tokens in Fix. The current Plan path removes the duplicate while preserving the original student request when it is in recent history. Preserve the diagnosis hashes and required reread. The extra planning or diagnosis stage itself serves a purpose.

These estimates overlap. For example, batching can also reduce repeated chat history. Do not add the savings together.

## Measurement boundaries

- [TokenReplay.swift](TokenReplay.swift) uses the actual queue, Foundation Models session, prompts, tool definitions, project reads, edits and plan and fix transitions. It calls the same plan selection method as the UI and verifies that the selected text occurs once in each new Build request. Each fresh fixture has two small Swift sources and a placeholder manifest. The runner compares the file set and full contents, checks scripted replies, and fails on tool errors. It does not compile the fixture or assess model reasoning.
- Go and Advanced use the [Chat Completions body](../Agentic%20SwiftPM/Core/Providers/Provider.swift#L84). ChatGPT uses the [Responses converter](../Agentic%20SwiftPM/Core/Providers/Responses.swift#L6) and a scripted completion event. No server framing, real IDs, hidden reasoning, images, caches or provider-side instructions are measured.
- Apple rows go through the web service adapter as a **simulated transcript** with the shared tool definitions and the additional [local Build instructions](../Agentic%20SwiftPM/Core/Workspace/AppleSession.swift#L19). Each generation counts the visible transcript again as a context estimate. This does not imply a network resend. [Session trimming](../Agentic%20SwiftPM/Core/Providers/AppleAgent.swift#L72), native tool encoding, capacity limits, permission follow-ups and cloud reasoning are outside the simulation. Equal Apple results reflect shared inputs.
- Each CSV row represents one attempted generation. Input bytes count compact JSON. Output bytes count the scripted assistant message or Responses items. A busy response contributes zero output. Each estimate rounds bytes divided by four up separately for input and output. This consistent proxy includes JSON overhead and can misestimate code, punctuation and non-English text. It cannot establish actual provider tokens, latency, success rates or charges.
- `prior_chat_bytes` measures the size difference after removing prior chat entries from that request. It excludes tool exchanges within the current task. `cumulative_est` resets per provider and workflow, including both stages of linked tasks in one total. The last row gives the workflow total. Expected and observed outcomes refer to the entire case. A failed assertion stops the run.
