# Optimizations plan

Written for the session that builds these. It holds decisions, evidence and traps that the code doesn't show.
Local timings and older research: `.claude/memory/speed-research.md`.

**Goal:** lower latency with no new bugs and no noticeable load on the Mac. Waiting for the main model dominates; local capture and
encoding are already a few ms. So an optimization matters only if it removes a model call or makes one shorter.

**Where the time goes** (user's Mac, GPT-6 Luna on the ChatGPT plan, 2026-12-26, typical): first word 1,797 ms, rest of the reply ~250, action 79,
reading the screen 56, settling 0, whole task 3,169.

**Order**, agreed with the user 2026-12-27. The app takes any provider, so what helps everyone comes first.

| # | What | Helps | Status |
|---|---|---|---|
| 1 | Word rules, then `blink-8M` | Every provider | **Word rules built** 2026-12-27 (`WordRules.swift`). `blink-8M` not yet |
| 2 | Skip the picture more often | Every provider that gets pictures | **Built** 2026-12-27 (`Showing.isInstruction`) |
| 3 | Mark where the fixed instructions end | GPT-5.6 and later, on OpenAI and Bedrock | Approved, needs a live test on the user's account |
| 4 | Fast mode | OpenAI only | Built, needs a live test |
| 5 | WebSocket | OpenAI and a few others | **Test first**, don't build into the app yet |

---

## 1. Tiny decision model

**Status:** plan approved by the user 2026-12-27: **word rules, then `blink-8M`**. Research and comparison are done. Step A is built, on branch `voice-control`.

### What it is for
1. **Recognise simple requests worded differently** ("give me a fresh tab" → the existing "new tab" action), so they skip the main model.
2. **Then: decide whether a request needs a picture.** Today's word lists are too broad: "find" and "how" (`Showing.words`) also force
   the wide screen read, and "what", "read" and "this" (`TaskRunner.picture`) force a picture. A wrong "no picture" is
   recoverable, because the model can reply `look`.
3. **Maybe later: match button names by meaning** ("preferences" → "Settings"). Riskier, since a wrong match is a wrong click.

### Build order
**A. Word rules (no model).** The biggest gain: 47% of the reworded simple requests in our test.
1. Port `RULES`, `FILLER` and `guarded` from `scripts/tiny-model-eval/compare.py` into `Instant`, after the exact phrases. Act only when *every*
   word is known, so one unknown word ("sidebar", "comments") goes to the main model.
2. Fix the one known mistake: "move this tab to the right" must not mean "next tab". "move" and "take" are in `FILLER`.
3. Tighten the picture word lists. Not covered by the test set.

**B. `blink-8M` at 98% confidence, in silent mode.** It sees only what A misses, guesses, and never acts.
1. Port `StaticEmbedding` from `scripts/tiny-model-eval/main.swift` and export the trained classifier weights (`trained` in `compare.py`).
2. Compare its guess with what the main model then did. Keep counts only, since `Metrics` promises that no content is recorded.
3. Add a word check: refuse when the request names another thing (image, text, video, file) or action (drag, close, mute). Confidence
   misses exactly these. Untested. With it, 95% may be safe enough, but prove that on new requests.

**C. Let `blink-8M` act** only if the counts are good and it makes zero wrong accepts on at least 300 *new, hard* negatives. The "test" part of
`requests.txt` has been seen, so it can't prove this. Tell the user the counts and let them decide.

**Later idea, not approved:** match reworded requests to *learned* tasks. Possibly a bigger win, since those take several steps, but they can do
risky things. It would need its own test and a "Did you mean…?" confirmation.

### What to expect
| Setup | Caught of 108 | Wrong |
|---|---|---|
| Word rules | 51 (47%) | 1 |
| `blink-8M` alone, 98% | 31 (29%) | 1 |
| **Word rules + `blink-8M`, 98%** | **66 (61%)** | **2** |
| Word rules + `blink-8M`, 95% | 74 (69%) | 4 |
| Word rules + MiniLM, 98% | 64 (59%) | 1 |

- The app already learns each wording the main model handles smoothly, per app. So the gain is mostly the *first* use of a new wording.
- Confidence can't separate right from wrong by itself: `blink-8M`'s mistakes reached 98.1% ("smaller size please" → zoom out), while half
  of its right answers were below about 97%.
- MiniLM is about equally good but needs Core ML and a tokenizer. `blink-8M` was chosen because it already runs in plain Swift.

### Results (2026-12-27, base M5)
108 reworded simple requests, 170 tricky ones that must go to the main model, 5,500 unrelated ones from CLINC150 (at most one wrong for any option).
Here each model's cut-offs were tuned on separate requests, so these rows differ from the fixed 98% above. "Classifier" is logistic regression on the model's sentence vectors.

| Approach | Caught of 108 | Wrong of 170 | With word rules first | p50 |
|---|---|---|---|---|
| Today's phrases | 0 | 0 | | |
| **Word rules, no model** | **51** | **1** | | ~0 |
| **MiniLM-L6 (22.7M) + classifier** | **38** | **0** | **64, 1 wrong (the rules')** | 1.9 ms* |
| `blink-8M` + classifier | 52 | 3 | 76, 4 wrong | 0.004 ms |
| Apple `NLEmbedding` + classifier | 39 | 4, plus 1 wrong action | 67, 5 wrong | 2.0 ms |
| BGE-small (33M) + classifier | 67 | 7 | 79, 7 wrong | 3.7 ms* |
| MPNet-base (109M) + classifier | 70 | 7 | 85, 8 wrong | 11.2 ms* |
| MiniLM fine-tuned, 2 seeds | 65 / 54 | 6 / 1 | 80 / 72 | |
| BGE-small fine-tuned, 2 seeds | 75 / 54 | 4 / 4 | 81 / 68 | |
| MPNet fine-tuned, 2 seeds | 0 / 84 | 0 / 13 | 51 / 89 | |
| GLiClass Edge Apps (33M, Core ML), as published | 12 | 9 | 56, 10 wrong | 1.0 ms |

\* PyTorch on the CPU, not Core ML.

How far to trust this:
- The same author wrote the rules, the examples and the test, so coverage on real speech will differ. Compare rows; don't quote the percentages.
- 0 wrong of 170 still allows a true rate near 2%, and MiniLM was the best of many tries, which flatters it.
- Fine-tuning on about 150 of our own examples swings widely between seeds. It needs far more examples before it is worth repeating.
- Bigger models catch more but also make more mistakes. Size alone doesn't buy safety.

Rerun: `scripts/tiny-model-eval/run.sh <work folder>` (about a minute). `bigger.py` and `gliclass.swift` there cover the larger models and need
the model folders downloaded first, plus torch and transformers 4.57 for `bigger.py`.

### Safety rules
- Exact rules and learned tasks run first. The tiny model sees only what they miss.
- It picks from a fixed allowlist of harmless actions: new tab, next/previous tab, scroll, zoom. Never close, paste, save, send,
  delete, press Return, or free text.
- It needs a minimum score and a clear lead over second place. Otherwise the main model handles it, exactly as now.
- Skip it for negations, questions and multi-step requests.
- If it is missing, still loading or fails, behaviour must be the same as today. Never make a request wait for it to load.

### Traps
- Embeddings place opposites close together: "save" / "don't save", "open tab" / "close tab", "scroll up" / "scroll down".
- **Partial speech:** a non-empty plan that isn't `isOpenEnded` skips the wait for the user to finish. A fuzzy match on "open a new tab…"
  would fire before "…and search for flights". Mark tiny-model plans as open-ended.
- A finished local plan reports success without the main model checking it, so a wrong match looks like a confident wrong answer.
- `Showing.isAsked` also controls when a task ends and what gets drawn, not only the picture. Separate the picture decision
  before changing it.

### Facts about the candidates
- `blink-8M` needs no library: about 50 lines of Swift in `scripts/tiny-model-eval/main.swift`, checked against the official package. 30 MB, MIT, English only.
- MiniLM-L6 has a community Core ML conversion of ~43 MB. Not tried here; check that it gives the same vectors.
- GLiClass was run correctly (its documented example works). It is confident when wrong. Its first load took 1.3 s.

### Rejected, don't research again without new evidence
- **GLiClass, Apple `NLEmbedding`, Apple's `NLContextualEmbedding`:** tested, too many wrong accepts for what they catch.
- **Ready-made intent models** (OpenVoiceOS, Thalovant, Laya CLINC150, Granite 350M voice commands): trained on other tasks, or too big or slow.
- **FunctionGemma 270M:** 288 MB, ~550 MB RAM on a phone, 85% on its mobile task even after tuning.
- **Apple's on-device LLM:** forum report of 3-12 s for short requests on macOS 27 betas.
- **Trimming the element list with a tiny ranker:** Spotlit (6.7 MB) lost the right element from its top 50 on about 1 in 4 steps.
- **Predicting the next click:** best published next-action accuracy found was 55%, and clicks can't be undone.

Sources: [Model2Vec](https://github.com/MinishLab/model2vec) · [Spotlit](https://huggingface.co/Sardori/spotlit-v1) ·
[FunctionGemma](https://gemma.ai/models/functiongemma/model-card/) · [MiniLM Core ML](https://huggingface.co/haihengh/all-MiniLM-L6-v2-coreml) ·
[MiniLM timing](https://awesome.ecosyste.ms/projects/github.com%2Fjerrythomas%2Frust-embedding-bench) ·
[Speculative Actions](https://arxiv.org/abs/2510.04371) · [GLiClass Edge Apps](https://huggingface.co/FluidInference/gliclass-edge-apps-coreml) · [Apple forum report](https://developer.apple.com/forums/thread/843310)

---

## 2. Skip the picture more often

A picture cost about 0.5 s in 3 of 4 pairs of the user's own Compare Speeds runs. This is step A3 of point 1: tighten the word lists that force
one. Pictures must stay for visual requests, after a failed turn and when the model says `look`. Check that fewer pictures doesn't cause more
failed turns, since one extra turn costs far more than 0.5 s.

---

## 3. Mark where the fixed instructions end

**Why:** on GPT-5.6, automatic caching puts its mark at the latest user message. Ours holds the current screen and changes every turn, so the
instructions before it are probably never reused. This is documented by AWS for GPT-5.6; that newer OpenAI models do the same is an assumption.
Anthropic is already marked.

- **First record cache hits** (`cached_tokens` in the reply's usage), which we don't read today. If the instructions already hit, skip this point.
- Put `prompt_cache_breakpoint: {"mode": "explicit"}` on the instructions. It goes on a content block, so they must move from the plain
  `instructions` string into a developer message (Responses) or a content list (Chat Completions).
- Send it only to OpenAI and Bedrock for GPT-5.6 and later. Other compatible servers may refuse the whole request over an unknown field.
- The ChatGPT sign-in docs don't say whether they accept it. Test, and leave it out there if refused.
- The minimum is 1,024 tokens. Ours are roughly 1,600 (estimated from length), so shortening them too far would switch caching off.
- Expect a small speed gain: OpenAI measured about 7% at 1,024 tokens. It also makes those tokens cheaper for API-key users.

---

## 4. Fast mode

The switch exists (`service_tier: "priority"`, off by default) but was never tried live. Our notes say 1.5-2x faster for more plan usage.
OpenAI's sign-in docs don't mention it.

- **Waiting on the user:** run Settings > Model > Compare Speeds, which times with and without Fast, and share the numbers.
- If it helps, suggest it in Settings with its cost. Don't turn it on silently, since it uses up their plan faster.

---

## 5. WebSocket (test first)

**What:** one open session straight from the Mac to `wss://api.openai.com/v1/responses`, with no server of ours. Instructions are sent once, and can be
prepared while the user is still speaking (`generate: false`).

**Step 1, outside the app:** the same request 10 times each over HTTPS and WebSocket with the ChatGPT sign-in, interleaved, comparing time to
first word. It uses the user's plan allowance, so **ask before running it**. Drop the idea if it is refused or the gain is tiny.

**Step 2, only if it wins:** a `WebSocketModelClient` beside `HTTPModelClient`, behind the same `ModelClient` protocol, so the runner doesn't change.
Any failure to connect must fall back to HTTPS without the user noticing.

What to know:
- OpenAI's "up to roughly 40% faster" is for 20+ tool calls. Our tasks are short, so expect less.
- ChatGPT sign-in is unclear: its docs mention WebSocket continuation, but the Codex setup for that route has `supports_websockets=false`.
- Continuing from the last turn keeps every old screen and its dead ids in the session. Try continuing each turn from the prepared instructions
  instead; whether OpenAI allows that is unchecked.
- With `store: false`, earlier turns live only in that connection. If it drops, send everything again.
- **Bedrock: no**, by OpenAI's own Bedrock guide. Its other way to remember turns stores requests, so screens, for 30 days: don't use it.
- Azure, xAI and Vercel AI Gateway document it. Assume no for any other compatible service.

---

## Later, not approved

**`gpt-live-1.2`:** a public OpenAI model that takes live screen video, closest to how Skydive works. $0.07 a minute with video, no ChatGPT sign-in, and
OpenAI warns it may misread small text. Its guide keeps the API key on a server, which a bring-your-own-key Mac app doesn't have.

## Checked and set aside

- **A WebRTC relay on our own server** (`webrtc-computer-use-spec.md`): recommended against. It adds a hop, blurs small text and sends screens and keys
  through us, while the model wait stays the same.
- **`latency-guide.md`:** notes from a chat with another AI, checked 2026-12-27. Don't rely on its numbers. Already done: `store: false`, no old
  screenshots, several commands per reply. Its "700 ms wait" is a maximum, not a fixed wait.
- **Trimming the element list for speed:** low priority. Older OpenAI guidance says halving the prompt saves only 1-5%.
- **Why Skydive is faster:** OpenAI claims 17-26x quicker reactions than *the same model* in its older computer use, so a smaller model isn't the reason.

Sources: [WebSocket mode](https://developers.openai.com/api/docs/guides/websocket-mode) ·
[ChatGPT sign-in limits](https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations.md) ·
[OpenAI on Bedrock](https://developers.openai.com/api/docs/guides/amazon-bedrock) ·
[Bedrock Responses API](https://docs.aws.amazon.com/bedrock/latest/userguide/inference-responses-api.html) ·
[Caching on GPT-5.6](https://aws.amazon.com/blogs/machine-learning/introducing-cross-region-inference-for-openai-gpt-5-6-models-on-amazon-bedrock/) ·
[OpenAI caching](https://developers.openai.com/api/docs/guides/prompt-caching) · [Fast mode](https://developers.openai.com/api/docs/guides/fast-mode) ·
[GPT-Live-1.2](https://developers.openai.com/api/docs/models/gpt-live-1.2) · [Meet Skydive](https://openai.com/index/meet-skydive/)
