# Speech recognition with Cohere Transcribe 2 (started 2026-12-27)

Design: docs/superpowers/specs/2026-12-27-cohere-voice-design.md. Branch: `cohere-voice`.

## User's decisions
- Engine ships in the app, the model is an optional download in Settings, so the app stays small. Apple is the default.
- Pick the model from the Mac's memory by itself: 16 GB or more gets the 2.35 GB file, less gets 1.40 GB. No question to the user, no third party.
- Output must be clean like Handy's: no silence, "mm", "umm" or repeats.

## How Handy 0.10.3 does it (read from the app, its log and its source)
- transcribe.cpp (MIT, ggml, Metal) in a second process. Model: handy-computer/cohere-transcribe-2.0-gguf on Hugging Face (Apache 2.0).
- Silero VAD v6.2 in the main process on the CPU: 450 ms kept before and after speech, 60 ms to open. Then a filler word list and fuzzy matching of custom words.
- Not live with this model: it can't stream. It also takes no list of names. Handy doesn't use the model's own "clean" style.

## State (2026-12-27)
- Built and checked with synthetic voices through the real SpeechEngine: fillers gone, pauses joined, noise ignored, helper killed mid-phrase (Apple
  took over), download paused, resumed, reconnected after a stall, damaged file refused. Text 0.28 s after the speaker stops, Apple 0.33-0.36.
- Q4 (1.4 GB) read 20 clips the same as Q8 or better. If the user's own voice agrees, it could serve every Mac.
- NOT checked: the user's real voice, our microphone's echo cancellation, a Mac with 8 GB, battery use.
- Not built: short names. "Warp" is still heard as "WAP", and SoundAlike's limit of three sounds and 0.79 doesn't catch it.
- To check again without the app: symlink Sources/Assistant/Voice, Secrets.swift and AssistantCore into a scratch package with a main.swift that serves `--transcribe`.

- Second step, same day: shared Hugging Face folder, Nano, "Found on this Mac" (SharedModels.swift). VoiceStudio.app had put Cohere 2 Q8 and Parakeet v3
  there; Handy only found them. Whisper and Qwen3-ASR there are MLX files, which the engine can't read.
- User (2026-12-27): "working very, very good". Commit stable work before trying something new, and never break what works.

## Hindi and Gujarati (2026-12-27, tag speech-2)
- User's targets: English, Hindi and Gujarati at the very least. Example: "play Arz Kiya Hai on YouTube".
- Handy has no trick for this: same model, language "auto" instead of "en". On the test clips that was barely different, and in its log auto once
  resolved the user's speech to Japanese and Arabic. Don't switch to auto.
- What works: Apple's hi_IN SpeechTranscriber (macOS 27) next to Cohere, mixed by MixedSpeech. gu_IN gives the same output.
- Weak spots: "Tumhiho" stays when the Hindi reading also mishears a word beside it; "that me 5 minutes" became "Dath mein". Real Gujarati speech
  was never tested (no Gujarati voice on the Mac). If it isn't enough: Whisper large v3 turbo (886 MB, runs in our engine, knows both).

## Facts about the engine
- Quitting with a Metal model loaded trips a GGML_ASSERT in the exit handlers. Free the model, then leave with `_exit`.
- 14 languages, no Hindi or Gujarati.
- First load 5-10 s, later 0.2-0.5 s.
- The xcframework is a dynamic framework, so it must be in Contents/Frameworks and signed before the app.
