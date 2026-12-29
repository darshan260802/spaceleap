# Spoken replies with a natural voice (2026-12-29, branch `natural-replies`, user on 2026-12-29: "working good", released in 1.10.0)

## Asked for
Replies sounded robotic. Wanted: natural speech on this Mac, male and female voices, age group only if the engine really has it, preview, speed, instant
stop, honest fallback, no paid service or upload without opt-in, no cloned voices. Never claim human-like prosody before the user has listened.

## Cause
`AVSpeechSynthesisVoice(language: "en-IN")` is compact Rishi, and every English Apple voice on the user's Mac is quality 1. Rate and pitch can't fix that.

## Engine: Phonon 31m English (Gradium) through FluidAudio 0.18.8, both Apache 2.0
- Chosen over: Kokoro (no streaming, lower in the maker's own blind votes), Pocket TTS 100M (bigger, some voices non-commercial), OpenAI and ElevenLabs
  (paid, text leaves the Mac). Kokoro and Pocket TTS were compared on paper only. Phonon's Elo numbers come from its maker.
- 27 voices, American and British. Marlowe and Brooklyn (young, American, asked for by the user) are missing from the converted pack. They ship in
  Resources/Speech/voices: rows = speaker_wavs transposed x speaker_proj_weight transposed, exact to the bit for the 12 voices that exist in both forms.
  Young female is 3 American and 3 British on purpose (user: half and half, more American).
- No Indian accent. English only; other languages and scripts use Apple.
- Gender and age are the maker's catalogue words. "Young" and "Young Adult" are one group.
- No mood control. The melody follows words and punctuation: Marlowe 180 Hz on a plain sentence, 232 Hz on a happy one. So with spoken replies on, the prompt
  asks for a little fitting feeling (PromptBuilder.aloud). Chatterbox Nano has [laugh] and [sigh] but is beta, 711 MB and has a single voice: not used.
- User: "pauses don't feel natural". Sent one by one, every gap was 379 ms. ReplyPhrases.flowing sends a paragraph in one go (up to 180 characters) and the
  voice finds its own pauses. Don't go back to one sentence at a time.
- Speed is AVAudioUnitTimePitch, bypassed at 1x.

## How it works
ReplyPhrases (phrases, pauses, markup off) -> Speaker -> SpeechHelper, a second copy of the app with `--speak` -> SpeechLine (order, trimmed ends, pauses)
-> ReplyPlayer (AVAudioEngine). Files: Resources/Speech/phonon.json pins 45 files by revision and SHA-256; VoicePack downloads them (153 MB).
- FluidAudio's WAV writer scales every file to 0 dBFS. We use the raw samples (peaks 0.38-0.76), never that writer.
- FluidAudio logs the text it speaks at info level, so the helper sets AppLogger.minimumLevel to warning.
- A reply is spoken once it is complete: the runner may still refuse an answer while it streams.

## Measured on the M5 (muted, voice loaded)
First sound from the helper 12-17 ms, from the app 270-460 ms (opening the audio device). 8 s of speech made in 0.55 s. Helper about 300 MB, gone after 5 quiet
minutes. Cohere read all 25 voices back word for word. Very first load on a Mac can take up to a minute; until then Apple speaks.

## Not checked
How it sounds to a person, changing headphones while it speaks, echo into the live microphone, a Mac with 8 GB.

## Test app
`VARIANT="Voice Test" sh scripts/build-app.sh` makes "Spaceleap Voice Test" (app.spaceleap.VoiceTest): own settings, no updater, ad-hoc signed, opens Settings > Voice.
