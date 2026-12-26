# Spaceleap design (written under the working name MacBot)

Status: approved 2026-12-26. Items marked **(call)** are design choices made for the user, open to correction.
Evidence and the numbered optimisation list: `.claude/memory/speed-research.md`.

## 1. Intent
A free, open-source Mac app that sees the screen and works the user's apps from typed or spoken requests, with the features
and feel of OpenAI's Skydive, on any capable model the user chooses or on their ChatGPT plan.

**Goals**
- Fast enough to steer live, and accurate enough to trust with real apps.
- Works with OpenAI-compatible and Anthropic-compatible APIs, and Login with ChatGPT.
- Standalone: double-click to open, optional launch at login, native Mac look, own brand.
- Tuned first for M-series MacBooks, including 16 GB models.

**Non-goals for version 1**
Live video to a model, Gemini Live, Windows or Intel, controlling other computers, bundled multi-GB models, cloud accounts.

**This fails if** it clicks the wrong thing confidently, cannot be stopped instantly, sends or buys without asking,
or gains speed by losing accuracy.

## 2. Approaches considered
| Approach | Trade-off |
|---|---|
| Plain screenshot loop | Simple; one model wait per action, weak on small targets |
| **Layered engine (chosen)** | Far fewer model waits and exact targets; more local code |
| Local click model first | Private; large download and memory use, unproven speed on 16 GB |

The user chose the layered engine and open source on 2026-12-26.

## 3. How a request flows
```
hotkey / voice / text
        |
   Screen state  <- ScreenCaptureKit + Accessibility + OCR where needed
        |
 1 Instant --hit--> act
        | miss
 2 Reflex  --confident and reversible--> act
        | otherwise
 3 Model   --streams command lines--> act on each complete line
        |
 4 Check: target before input, effect after -> continue, retry once, or replan
```

### Screen state
- One in-memory snapshot of the active display: frame, changed regions, windows, focus, and an element table.
- An element has a short id, role, label, value (never for secure fields), state, frame and source (Accessibility or OCR).
- Accessibility notifications and changed regions update it. Each snapshot has a version, so stale targets are detectable.
- OCR runs only on regions with no usable labels. Its model loads in the background at first launch.

### Layer 1: Instant
- Exact local intents: open or switch app, menu item, shortcut, scroll, media, URL.
- Learned steps: after a verified task, MacBot stores the steps by app, window and target identity. On a matching request it
  finds each target again, acts and checks. Any mismatch drops to layer 3 from the current state.
- Typed content becomes a placeholder in stored steps; it is not saved.

### Layer 2: Reflex
Scores each candidate independently on label, role, window, position and recency. It acts only if the score passes a
calibrated threshold, leads second place clearly, and the action is reversible. Version 1 uses hand-written scoring.
A fine-tuned Core ML model replaces it only if it wins on the task set.

### Layer 3: Model
**Fresh request each turn.** A request contains, in this order: fixed instructions, custom instructions and relevant memory,
the task, a compact journal of what happened, then the current element list and images. Old screenshots and model thinking are
not resent. This keeps the start cacheable, keeps uploads small, and behaves the same on every provider.

**Commands.** The model replies in MacBot's own line format. A line runs only once complete and valid. Example:
```
click e12
type e14 "Quarterly report"
expect window "Save"
key cmd+s
done "Saved to Documents"
```
Command groups: pointer (click, double, right, drag, scroll, hover), text and keys, app and window, look (zoom into a region),
expect, wait for a condition, draw and clear, say, ask, remember, done. Raw coordinates are allowed only for unlabelled areas.
If a model cannot hold the format, its profile uses one standard function tool carrying the same commands.

**Images.** An overview sized to fit the model without server resizing (about 1280 wide by default), plus full-resolution crops
of the focus area and changes. The image is skipped when the element list describes the window well enough.

### Layer 4: Check
Before input: same element, same place, not covered, same frontmost app. After input: the expected change, or a settled screen,
within a deadline. On failure, try one other route (for example Accessibility press instead of a mouse click), then replan.

## 4. Providers
| Provider | Connection |
|---|---|
| OpenAI-compatible | Responses or Chat Completions, streaming; WebSocket where supported |
| Anthropic-compatible | Messages, streaming, prompt caching where supported |
| ChatGPT plan | OpenAI's documented open-source sign-in, then `POST https://api.openai.com/v1/responses` |

- Settings per provider: base URL, model, API key, optional API key header name, optional extra request fields **(call)**.
- Thinking: Automatic, Off, Low, Medium, High. "Test connection" checks streaming, images and thinking, then hides unsupported options.
- ChatGPT plan: browser sign-in with PKCE and a loopback redirect; model list from the account; "Using ChatGPT plan" and
  "Manage usage" shown near the composer. Plus and Pro are the documented plans. Images and streaming are supported.
  OpenAI's native computer tool is not, which the command format avoids. Thinking control, caching and faster tiers on this route
  are undocumented, so they are tested before being offered.
- Keys and tokens live in Keychain. MacBot never reads other apps' saved logins.

## 5. Control and safety
- **Stop:** double-Esc or the Stop button cancels the request, drops queued commands and releases every key and mouse button.
- **Take over:** real mouse or keyboard input outside MacBot pauses it. It resumes after a pause in input, from a fresh snapshot.
- **Always ask first (call):** sending or posting, buying, deleting, installing, changing security settings, sharing files.
  These wait for the full reply and a click on Allow. Detection is local, by action, label and app, and does not rely on the model.
- **Passwords:** secure fields are never read, typed into or stored. The user fills them in.
- **Screen text is data.** Instructions found on screen cannot approve an action or change settings.
- **Blocked apps:** user-editable list; password managers and MacBot's own settings by default **(call)**.
- **Privacy:** screenshots stay in memory and go only to the chosen provider. No analytics. Settings states what is sent.

## 6. Experience
- **Launcher:** Control+Space opens a compact glass bar with text field, microphone and Stop. If another app owns the shortcut,
  setup asks for a different one.
- **While working:** the bar shrinks to one line showing the current step. New text or speech steers the running task.
- **Voice:** Apple's on-device speech recognition. Provisional words only trigger screen reading; actions wait for a stable phrase.
  Replies are text, with optional spoken replies, off by default **(call)**.
- **On-screen guidance:** highlights, arrows, shapes and labels in a click-through overlay, so MacBot can teach instead of act.
- **Tasks:** queue, pause, resume, history. Unfinished tasks return paused after a quit or crash.
- **Memory:** short facts the user can view, edit and reset. Custom instructions are separate.
- **Settings:** General, Model, Voice, Control, Memory, Privacy. Includes pointer speed, keep focus in MacBot, shortcut, launch at login.
- **First run:** choose a model source, grant Screen Recording and Accessibility with live status, try one safe task.
  Microphone access is requested on first voice use.
- **Brand:** bundled open-licence fonts that are smooth and easy to read, not the system defaults; system materials, one accent colour, a simple abstract mark, light and dark, reduced motion. No mascot.

## 7. Structure
Swift 6, SwiftUI with AppKit where needed, Swift Package Manager, macOS 26 or later, Apple silicon only **(call)**.

| Module | Responsibility |
|---|---|
| App | Lifecycle, launcher, overlay, settings, onboarding |
| Engine | Task loop, layers, journal, checks |
| Screen | Capture, Accessibility, OCR, snapshot |
| Input | Pointer, keyboard, Accessibility actions, takeover, release-all |
| Commands | Streaming parser, validation, risk rules |
| Providers | Three connections, sign-in, profiles |
| Voice | Speech in, optional speech out |
| Store | SQLite for tasks, memory and learned steps; Keychain for secrets |
| Metrics | Local stage timings, task-set runner |

Capture, input and network run on separate actors; the interface never waits on them. Engine depends on protocols, so each layer
can be replaced or switched off for comparison.

**Errors:** dropped connection retries once with backoff if no command ran, otherwise replans from a fresh snapshot. Usage limits pause the
task with the provider's message. Lost permission pauses the task and opens the right settings page.

## 8. Speed and accuracy targets
Targets, not results. Model time is always reported separately.

| Stage | p95 target on base M5 |
|---|---|
| Shortcut to visible launcher | 100 ms |
| Instant command to first input | 150 ms |
| Warm snapshot to request ready | 50 ms |
| Complete command line to input | 10 ms, excluding chosen pointer animation |
| Stop to all input released | 100 ms |

A fixed set of 30 everyday tasks compares each layer on and off. A speed feature ships only if task success does not drop.
Wrong actions are counted separately from unfinished tasks.

## 9. Build order
1. **Working core:** app shell, permissions, launcher, Stop, all three providers, screen state, commands, checks, safety rules, timings.
2. **Speed:** instant commands, learned steps, Reflex scoring, changed-region crops, connection and cache warming, task set.
3. **Voice and steering:** speech, live corrections, takeover polish.
4. **Full experience:** drawing, task queue, memory, onboarding, complete settings.
5. **Release:** icon, packaging, launch at login, documentation, licence.
6. **Later, if data supports it:** trained Reflex model, optional local click model.

Each phase ends usable and is tested once as a whole.

## 10. Known constraints
- This Mac has Command Line Tools but no Xcode, Metal compiler or signing identity. The build uses Swift packages and a bundle script;
  visual effects use system APIs. A stable local signing certificate is needed so permissions survive rebuilds.
- Smooth installation for other people needs an Apple Developer ID and notarisation, which is a paid Apple membership.
  Without it, users build from source or approve the app manually.
- ChatGPT sign-in is a preview and its rules may change. API keys remain fully supported.
- MacBot uses no OpenAI code, prompts, sounds or artwork.

## 11. Left to the builder
Exact command grammar, scoring weights, thresholds, database schema, animation details and prompt wording, within the rules above.
Licence default: MIT **(call)**.
