# Phase 1: Working Core Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [x]`) syntax for tracking.

**Goal:** A MacBot.app that takes a typed request, sees the screen, works other apps through any of three model connections, and can be stopped instantly.

**Architecture:** `MacBotCore` holds pure, testable logic: commands, risk rules, prompt, provider wire formats and the task loop, behind a `Desktop` protocol. The `MacBot` executable supplies the real desktop (ScreenCaptureKit, Accessibility, Vision, CGEvent), sign-in, Keychain and the interface.

**Tech Stack:** Swift 6 language mode, Swift Package Manager, SwiftUI + AppKit, ScreenCaptureKit, Accessibility, Vision, Network, CryptoKit. No third-party packages.

**Spec:** `docs/superpowers/specs/2026-12-26-macbot-design.md`

## Global Constraints
- macOS 26 or later, Apple silicon only. Bundle id `app.macbot.MacBot`. MIT licence.
- Built with Command Line Tools: use `@LocalState` (alias of `SwiftUI.State`), never `@State`, `#Preview` or `.metal` files.
- Fonts: Figtree (interface), Geist Mono (technical text), bundled with their OFL licences.
- Screenshots stay in memory. Secrets live in Keychain. No analytics.
- Secure fields are never read, typed into or stored.
- All geometry is global screen points with a top-left origin, except model coordinates, which are overview-image pixels.
- User rule: tests run once at the end of the phase. No git repository exists, so there are no commit steps.

## Review Focus
1. The user is typing in MacBot's bar while a task runs: MacBot must not type into its own bar.
2. The reply is cut off mid-line: the partial command must not run.
3. The target moved or changed after the snapshot: never click the old spot.
4. A risky label hides behind a coordinate click, Return key or default button: still ask first.
5. Stop is pressed during a drag or held modifier: everything is released.

## Files
```
Package.swift, LICENSE, README.md, scripts/build-app.sh, scripts/test.sh
Resources/Info.plist, Resources/Fonts/*
Sources/MacBotCore/
  Screen.swift      snapshot, element and image types, coordinate mapping, Desktop protocol
  Commands.swift    Command, CommandParser, CommandStream
  Risk.swift        RiskRules
  Prompt.swift      system instructions, turn text
  Providers.swift   ProviderConfig, RequestBuilder, SSEDecoder, StreamDecoder
  Runner.swift      TaskRunner loop, events, journal, gate
  Metrics.swift     stage timings
Sources/MacBot/
  App/       main, AppModel, HotKey, Permissions
  Desktop/   LiveDesktop, ScreenCapture, AccessibilityReader, TextReader, InputDriver, InputMonitor, KeyMap, AppIndex
  Providers/ HTTPModelClient, ConnectionTester, ChatGPTAuth, Keychain
  UI/        Theme, LauncherPanel, LauncherView, SettingsView, WelcomeView
Tests/MacBotCoreTests/  CommandTests, RiskTests, ProviderTests, RunnerTests, ScreenTests
```

### Task 1: Screen types and commands
**Produces**
- `ScreenElement(id, role, label, value, frame, isEnabled, isFocused, isSecure, source)`, `ScreenImage(jpeg, pixelSize, region)`, `Snapshot`
- `ImageSizer.fit(_ size: CGSize, maxWidth: Int) -> CGSize`: never enlarges; stays within 1,568 px a side and 1,568 28-px tiles
- `Snapshot.screenPoint(fromModel:space:) -> CGPoint?`: nil outside the image; spaces `.pixels` and `.grid1000`
- `CommandParser.parse(_ line: String) throws -> Command`; `CommandStream.feed(_:) -> [ParsedLine]`, `.finish() -> [ParsedLine]`

**Grammar**
```
click|double|right|hover TARGET          TARGET = eN | X,Y "what it is"
drag TARGET to TARGET                    scroll up|down|left|right [N] [TARGET]
type [eN] "text"                         fill eN "text"        (replaces existing text)
key cmd+shift+s                          open "App"            url "https://..."
look X,Y,X2,Y2                           wait MILLISECONDS     (at most 5000)
expect window|text|gone "text"           say|ask|done|fail "text"
```
- [x] Tests: each form parses; escapes `\" \\ \n \t`; a coordinate target without a description is rejected; chunked input yields the same
  commands as whole input; an unterminated final line without a newline runs only if the stream finished normally; code fences and blank lines are skipped.
- [x] Tests: 2560x1664 fits to 1280x832; `.grid1000` 500,500 maps to the centre; out-of-range is nil.
- [x] Implement.

### Task 2: Risk rules
**Produces** `RiskRules(blockedApps: Set<String>).assess(_ command: Command, in: Snapshot) -> Risk` with `.safe`, `.confirm(String)`, `.blocked(String)`
- Confirm: target or description matches send, post, publish, submit, buy, pay, order, delete, erase, trash, install, share and similar;
  Return or Space on a risky focused or default button; Return in a message-like field; Cmd+Return; Delete outside a text field;
  Return or a newline in a terminal; any click in System Settings.
- Blocked: secure fields, blocked apps, URL schemes other than http and https.
- [x] Tests: one per rule, including a coordinate click over a "Send" element described as something harmless.
- [x] Implement.

### Task 3: Providers
**Produces** `ProviderConfig`, `RequestBuilder.build(_:config:secret:) throws -> URLRequest`, `SSEDecoder.feed(_: String) -> [SSEEvent]`,
`StreamDecoder(kind:).decode(_:) throws -> StreamUpdate?` (`.text`, `.completed`)
- Kinds: Responses, Chat Completions, Anthropic Messages, ChatGPT plan (Responses with `store:false`, `stream:true`, restricted fields omitted).
- Custom API key header sends the bare key and replaces the default header.
- A stream that ends without its completion event is an error.
- [x] Tests: body and headers for each kind; thinking mapping; extra fields merge; split SSE chunks; provider error events surface their message.
- [x] Implement, then `HTTPModelClient`, `ConnectionTester`, `Keychain`, `ChatGPTAuth` (PKCE, loopback, rotated refresh, serialised refresh).

### Task 4: Task loop
**Produces** `protocol Desktop { snapshot, look, perform, holds, settle, releaseAll }`, `protocol ModelClient { stream }`,
`actor TaskRunner { run(_ task: String) async -> Outcome; steer(_:); pause(); resume() }`, `RunnerEvent`
- Runs each complete line on arrival. A line needing confirmation waits for the full reply, then the user.
- First failure drops the rest of the batch and replans. Four turns in a row without progress, or 60 turns, ends the task.
- [x] Tests with a fake desktop and model: order kept; action starts before the reply ends; denied confirmation does not act;
  failure skips the rest; steering replans; cancel calls `releaseAll`; truncated stream does not run its partial line.
- [x] Implement.

### Task 5: Live desktop
**Produces** `LiveDesktop: Desktop`
- Warm ScreenCaptureKit stream excluding MacBot; newest frame only; settled after 80 ms without change, 800 ms limit.
- Accessibility read of the focused window and open menus: batched attributes, 400 elements, 250 ms limit. OCR when fewer than 8 useful elements.
- Before input: same frontmost app, live element still matches role and label and is not covered. If it moved, wait for it to stop and use the new position, never the old one.
- [x] Implement capture, reading, OCR warm-up, input, key map, app index and input monitor.

### Task 6: App and interface
- [x] Hotkey, launcher panel, confirmation and question states, Stop, menu bar item, settings (General, Model, Control, Privacy), welcome window with live permission status.
- [x] Bundle script with ad-hoc signing by default and `MACBOT_SIGN_ID` for a stable certificate.

### Task 7: Phase check
- [x] `scripts/test.sh` passes. `scripts/build-app.sh` produces `dist/MacBot.app`, which launches.
- [x] Screenshot the launcher, settings and welcome window; fix visual problems.
- [ ] Live run on a harmless task once permissions and a model are supplied by the user; record timings.
