# Spoken replies in other languages, and being heard in them (2026-12-30, released in 1.14.0, smoothed in 1.14.1, clean endings in 1.14.2)

## Asked for
Natural voices for as many languages as feasible, at least Hindi and Gujarati; the user's language detected, answered in its own script; never flat or robotic; as close to the
English voice (Phonon, unchanged) as possible. The user checks on the released app, not on test copies.

## Voices (each a pinned download, `Resources/Speech/*.json`)
- **Best, for hi gu mr bn ta te kn ml pa or: ZONOS3-Mini** by Zyphra (Apache 2.0, 1.1 GB, Ananya and Arjun). A language model that finds rhythm and feeling from the meaning, so none of our
  melody processing is applied. A whole reply is ONE order (`ReplyPhrases.whole`), warmth 0.55 (its makers: 0.75). Own program: `Engines/zonos/speak.cpp`, built by `scripts/build-voices.sh` from pinned commits. First sound 0.1 to 0.25 s, 3% CPU, 1.3 GB while loaded.
- Small: Indic Tiny TTS (hi gu or) and VITS Rasa 13 (mr bn ta te kn ml pa as), through ONNX Runtime. The user after the vowel fix: "hearable, but still not good as English".
- 29 others: Supertonic 3 (217 MB), voices F2 and M1. Not judged by the user yet.
- Apple for zh, th, he and whatever isn't downloaded. sl and et aren't told from their neighbours.
- ONNX Runtime stays at 1.23.2: later Mac builds send usage data to Microsoft by default.

## Mistakes to avoid
- 1.14.0 crackled between phrases and "a ghost spoke": (1) the last rows belong to moments whose ten codebooks never arrived, and playing them is a crackle: stop at rows - 9; (2) a reply
  cut by mood with steering changed its tone at every cut. Check a change with the makers' whole decode (`zac_decode`), sample by sample, and that sound never arrives late.
- 1.14.1 still made a glitch at the very end of a reply, in 78 of 96 test clips. Three causes, all in speak.cpp: (1) `codes` must begin with `zonos3_prefill_codes`, because `lead` and the
  end count from there; without it 0.2 s after the end was played and 0.2 s of the beginning dropped; (2) the end must be known before the last rows are handed over; (3) the voice sometimes
  adds a word of its own after the text has been read, so four silent moments after that are the end. Look at the level of the last 0.3 s of many clips (silence, then sound again = wrong);
  check words with Apple's hi_IN SpeechTranscriber. Phonon, Supertonic and the small Indian voices were measured too and end cleanly.
- One to three words make ZONOS babble for seconds. Never bypass `with_company` and the reading tracker (LACI) in speak.cpp. Test short replies with several seeds (ZONOS_SEED).
  It needs `backbone-ptq-edit.gguf`: the plain one lacks the pause marker. Digits must be written out first (`IndicText.numbers`).
- All vowel signs were once lost for hi, gu and or, because "c:ા" was cut by `Character`. Take Indic text apart by `unicodeScalars`. Tests use the real alphabets (Fixtures).
- Pitch, pauses and automatic naturalness scores (DistillMOS rated the bad voices above the English one) can't tell good from bad. Compare with the maker's own recordings.
- FluidAudio looks for the folder `supertonic-3` and silently downloads an unchecked copy when it isn't there. Test helpers with the network blocked.

## Requests in Hindi and Gujarati were ignored
- Cohere knows neither language and writes English nonsense. MixedSpeech now takes the Hindi reading whenever most of it isn't English.
- `Addressed.instructions` said nothing about languages: clean Hindi scored 0 to 15 of the 15 needed (Haiku), now 90 and more. Gujarati about 20 with Haiku, 97 with Sonnet.
- "he", "us" and "man" in the list of talk about people are Hindi words too: `isEnglish: false` skips those lists. The log has "Meant for it: 20 of 100, needs 15", never the words.

## Answers and names (1.14.1)
- The user: "why go ahead, why not yes? Any semantic meaning should work." Plain yes and no are settled by `VoiceIntent`, everything else by the model (`Consent`), 32 of 32 right in three
  languages. A short "yes" counts although its voice can't be judged: the user's decision. A clearly different voice still doesn't.
- The wake name counts with the bar open too, and the model is told the name. Settings > Voice > Last heard shows words, score and reason, in memory only.

## Microphone and other apps
- Several apps can use the microphone at once. Our echo cancellation switches the device from 44.1 to 48 kHz and back, and Voice Memos ends its recording at such a change (seen in the log).
- Now: plain capture when another app is recording, and echo cancellation isn't closed until the other app is done. Not tried live yet.
- Not explained: the bar closing when Voice Memos starts. In the log it closed right after a "Stop" had been heard.
