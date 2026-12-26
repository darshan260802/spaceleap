# Speed and accuracy research (2026-12-26)

## Main conclusion
Local image work costs a few milliseconds. Waiting for the model dominates. Biggest wins, in order:
fewer model calls, starting actions before the reply ends, then less input per call.

## Measured on the dev Mac (base M5; synthetic 2560x1664 image, medians)
| Step | Time |
|---|---|
| Compare every 32px tile, nothing changed | 0.46 ms |
| Downscale to 1280x832 | 0.29 ms |
| JPEG q0.6 at 1280x832 / full size | 2.99 ms, 287 KB / 8.73 ms, 770 KB |
| PNG at 1280x832 | 10.03 ms, 513 KB |
| Vision OCR fast / accurate, full image | 67 ms / 181 ms |
| Vision OCR accurate, 640x400 crop | 43 ms |
| First accurate OCR call (one observation) | 24.1 s |
Not measured: real capture, Accessibility reads (terminal lacks permission), network, any model.

## Image size arithmetic
- 1280x832 = 1,040 OpenAI patches (32px) vs 4,160 at 2560x1664: 4x fewer.
- 1280x832 = 1,380 Claude visual tokens (28px), inside the standard 1,568 limit, so no server resize.
- Risk: one vendor reports plain 1280px downscaling cost its click model 53.8 points. Never rely on the small image alone.

## External evidence
- Skydive: persistent WebRTC, live screen video, small text commands in batches, key/mouse pacing (static strings; not observed running).
- OpenAI WebSocket mode: "up to roughly 40% faster" with 20+ tool calls (vendor). The documented ChatGPT-plan route sets supports_websockets=false.
- ChatGPT plan login: Plus and Pro; open-source projects and personal projects that run locally. Images, SSE and function tools supported; native computer tool, `previous_response_id` over HTTP, `temperature` and `max_output_tokens` are not. Requires `store:false`, `stream:true`. Reasoning effort, caching, WebSocket and fast tier: not stated.
- Anthropic: its computer toolset adds about 4,500 input tokens; its docs suggest 1024x768 to 1280x800 screenshots. Our own command format avoids the overhead but also skips the injection scanning tied to that tool, so local safety rules matter.
- Because full history must be resent on the plan route, each turn is a fresh request with a text journal and only current images (replaces item 16's append-only history).
- Gemini Live: max 1 video frame/s, audio output, absent from the computer-use model list. Google AI Pro page lists no Live API quota. Free API tier data is used to improve Google products.
- Laya: 421M, Apache 2.0, 200 ms on M4 CPU; 63.1% on one 2,100-case suite vs Jev 76.7%; option order flips 30.3% of answers. Jev is hosted only. No GUI tests of either found.
- Local click models: offstage macos-ground-v2 4.4B, 4.8 GB, 690-880 ms on an M5 Max 36 GB (vendor numbers). Nothing measured on 16 GB.
- EchoPath replay (Linux): abstract claims about 60% lower median time. Eidolon speculation needs a forkable Linux desktop: not portable.
- Apple speech: one developer saw 1.45-2.2 s to final text, with provisional text matching about 95% of the time on short utterances (anecdotal).

## Optimisation list
### Fewer model calls
1. Learned replay: store verified steps by app, window and target identity; re-find the target, act, verify, else call the model.
2. Local fast path for exact intents: open app, switch window, menu item, shortcut, scroll, media, URL.
3. Command batches with an expected result per step; continue while expectations hold, stop at the first mismatch.
4. Reflex ranker (own algorithm, below).
5. Prefer app-native routes: menu press, Accessibility action, URL scheme, Apple Events, then keyboard, then mouse.
### Start earlier
6. Stream replies; parse and run each complete command line immediately.
7. Short line-based command format instead of JSON where the API allows; fall back to tool calls.
8. Pre-read screen on hotkey press or first speech; discard if stale.
9. Open and warm the connection on launcher focus; keep HTTP/2 or WebSocket alive.
10. Warm the prompt cache where the provider supports it.
11. Act on stable provisional speech for read-only preparation; commit input only on a stable clause.
12. Speculate only on reversible reads, never clicks.
### Less input
13. Overview at the model's exact native size plus full-resolution crops of the focus area and changed tiles.
14. Compact element list: id, role, label, state; visible and actionable only; send changes after the first turn.
15. Skip the image when the element list is complete enough; always include it for canvas, games, remote desktops.
16. Append-only history, stable prefix first, for cache hits; compact old turns at task boundaries.
17. JPEG for overviews; higher quality or PNG for small-text crops. Choose by measurement.
18. Provider profiles: size limits, coordinate format, thinking-off setting, fast tier, caching, streaming.
### Faster local work
19. ScreenCaptureKit stream with dirty rectangles; newest frame only; exclude MacBot's own windows.
20. GPU buffers end to end; reuse buffers; no disk writes; hardware JPEG where faster.
21. Accessibility: batched attribute reads, per-app timeouts, parallel subtrees, change notifications, cached tree.
22. OCR only changed regions without usable labels; load the OCR model at first launch, in the background.
23. Wait on events (window, focus, value, pixels settled) with a deadline; no fixed sleeps.
24. Input: paste long text and restore the clipboard, direct value setting where safe, instant pointer option.
25. Capture, reading, network and input on separate actors; UI thread never waits. Efficiency cores for background work.
26. Back off on battery, heat and memory pressure.
### Accuracy
27. Model picks an element id; MacBot computes the click point. Raw coordinates only for unlabelled areas.
28. Re-check the target's identity and position just before input; refuse if it moved or changed.
29. Two-step zoom for small targets; snap to the nearest matching element.
30. Verify each step's effect; retry by a different route once, then ask the model.
31. Escalate from fast model or no thinking to a stronger setting on repeated failure or ambiguity.
32. Record per-stage timings from day one (p50/p95) and a fixed task set for comparisons.

## Reflex ranker (proposed own algorithm)
Input: instruction plus visible candidates from Accessibility and OCR. Score each candidate INDEPENDENTLY from label match,
role, window, position, recency and a small text model, so list order cannot change the answer. Act only when the best score
clears a calibrated threshold AND the gap to second place is large AND the action is reversible; otherwise ask the main model.
Start with hand-written scoring. Later fine-tune a small encoder on synthetic plus opt-in local data, convert to Core ML,
and ship it only if it beats the hand-written version on the task set.

## Rejected for now
Gemini Live as the control loop; Jev as a required service; stock Laya; a bundled multi-GB click model (optional download later);
speculative clicks; training a model before having data.
