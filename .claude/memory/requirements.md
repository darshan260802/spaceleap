# Requirements

## From the user
- Free, standalone Mac app with Skydive's features and responsiveness: double-click to start, optional launch at login.
- Any OpenAI- or Anthropic-compatible API: base URL, model, API key, optional API key header name.
- Login with ChatGPT to use the ChatGPT plan. Thinking level configurable, and off where the model allows it.
- Own branding, no mascot. Native-looking, minimal, production-quality UI.
- MacBooks with M-series chips first. Speed and accuracy are the top priority, down to small operations.
- Universal engine (screenshots, not a live video service) chosen on 2026-12-26.

## Skydive behaviour to match
- Launcher on Control+Space; type or talk; steer while it works; double-Esc stops; moving the mouse or typing takes over, then it can resume.
- On-screen drawing and labels, task queue with pause/resume, memory with reset, custom instructions, mouse speed, model speed, keep-focus setting.
- Permissions: Screen Recording, Accessibility, Microphone (voice only).

- Free and open source, with the four-layer engine (Instant, Reflex, Model, Check). Confirmed 2026-12-26.

## Design doc
docs/superpowers/specs/2026-12-26-macbot-design.md, approved 2026-12-26, including the items marked (call).

## User preferences
- Fonts: smooth, easy to read, not basic or default. Choice is ours; do not ask for font approval.
- Keep building through a phase without stopping for extra approvals.

## Status (2026-12-26)
Phase 1 code is written, builds, and passes 33 core tests. The live desktop layer, ChatGPT sign-in and every provider are UNTESTED
against real apps and services: they need the user's permissions and a model. Next: live check, then phase 2 (speed).

## Working notes
- Command Line Tools lack the SwiftUI macro plugin: use `@LocalState`, not `@State`. Tests need the plugin path in scripts/test.sh.
- Launcher buttons use LauncherButton/SendStyle, not system glass styles, which turn grey while another app is active.
- Known limits: risk words are English only; no app icon yet; look-only close-ups (automatic crops are phase 2).
- Workspace rule: do not read other projects. ~/Work/Projects/MacDive has Skydive findings; user has not said to open it.
- Dev Mac: base M5, 16 GB, macOS 27.3. Command Line Tools only: no Xcode, no `metal` compiler.
  Builds are signed with a local, untrusted "MacBot Development" certificate in the login keychain (user approved 2026-12-26).
- Test once per finished phase, not per edit.
