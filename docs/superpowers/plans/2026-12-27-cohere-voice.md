# Better speech recognition: plan

**Spec:** ../specs/2026-12-27-cohere-voice-design.md. Built in one session on the branch `cohere-voice`; `main` stays untouched.

**Constraints:** macOS 26, Command Line Tools only, no Xcode. AssistantCore stays free of the engine. Tests once per phase.

## Phase 1: logic (AssistantCore, tested)
- [x] `SpeechGate(pause: 0.28)`, `hear(probability:seconds:) -> VoiceGate.Event?`, `quietFor`. Opens after 0.06 s at 0.5 or more, stays open above 0.35, closes by force after 30 s.
- [x] `SpokenTidy.tidy(_:)`: leftover sounds, comma-separated repeats (never numbers), stray commas, capital letter. `SpokenTidy.wantsExactWords(_:)`.
- [x] `SpokenRequest.add(_:whole:isRunning:)`: uses `whole` when the words join the request.
- [x] `SpeechModel.recommended(memory:)`, with address, size and checksum of both files.

## Phase 2: engine (Sources/Assistant/Voice)
- [x] Package.swift: `CTranscribe` binary target by address and checksum. build-app.sh: arm64 framework in Contents/Frameworks, signed first.
- [x] `SpeechDetector`: Silero on the CPU in the app. nil when it can't load.
- [x] `TranscriberProcess` (helper side) and `Transcriber` (app side): load, read, time-out, idle unload, restart after a failure.
- [x] `CoherePhrase` next to Apple's `PhraseRecogniser`; `SpeechEngine` picks one per phrase and falls back to Apple with the same audio.

## Phase 3: download and settings
- [x] `ModelStore`: ranged download into a `.partial` file, pause, resume after a restart, free space check, SHA-256, remove.
- [x] `VoiceSettings.recogniser`, the Recognition section, notes for other languages.
- [x] Licences, README, CONTRIBUTING, memory.

## Review focus
1. The helper dies or hangs mid-phrase: the phrase still arrives, from Apple.
2. A download is cut off, or the file is wrong: it resumes, and a damaged file is never used.
3. "Stop" said right after a request: stops, and isn't swallowed by reading the whole request again.
4. "twenty, twenty" or "one, one": repeated numbers stay.
5. Quitting while the model is loaded: no crash report from the engine's exit check.
