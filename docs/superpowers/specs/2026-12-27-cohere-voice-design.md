# Better speech recognition: design

Approved by the user in conversation on 2026-12-27. Items marked (call) are the builder's choices.

## Why
Apple's recogniser mishears the user's Indian English, names above all. Handy, which the user tried, does much better with Cohere
Transcribe 2 on this Mac. Spaceleap should be at least as good, stay live, and stay a small download.

## What was measured (M5, 16 GB, 20 synthetic Indian-English commands)
| | Apple | Cohere 2 (Q8) | Cohere 2 Nano |
|---|---|---|---|
| Fully correct | 13 | 15 | 16 |
| 2 / 5 / 12 s of speech | not measured | 96 / 123 / 234 ms | 35 / 50 / 95 ms |

Nano invented a sentence from silence. No Cohere model takes a list of names, and none can stream.

## Approaches
1. **Cohere 2 for live and final words, Apple as the backup.** Chosen: most accurate, and quick enough to read a phrase again while it is spoken.
2. Nano: lighter, but invents words, which could start an action.
3. Better name matching on top of Apple only: doesn't fix ordinary misheard words.

## What is built
- The engine (transcribe.cpp 0.6.0, MIT) and Silero speech detection (MIT, 1.2 MB) ship in the app. The Cohere model does not.
- Settings > Voice > Recognition: **Apple** (default) or **Cohere Transcribe 2**. Cohere shows its size, Download, progress with pause and
  resume, then Remove. Apple keeps working until the file is complete and its checksum is right.
- The model is chosen from the Mac's memory without asking: 16 GB or more gets Q8_0 (2.35 GB), less gets Q4_K_M (1.40 GB).
- Silero replaces the loudness check for everyone. If it can't load, the loudness check is used.
- Cohere runs in a second copy of the app, so a crash there can't close Spaceleap. While it loads, or if it fails, Apple hears the phrase.
- Live words: the phrase is read again about every 0.3 s. The final read starts 0.1 s into a pause, so it is usually ready when the pause ends.
- After a pause inside one request, the whole request's audio is read again, so words keep their context. "Stop" and approvals are still judged on the new phrase alone.
- Clean output: Silero drops silence, the model's clean style drops fillers and false starts, and SpokenTidy removes what is left. A phrase of
  only "umm" does nothing. Corrections ("no wait") are kept. Requests to type something exactly are read word for word.
- Cohere is used for English only. Other languages keep Apple.
- The model is unloaded after 5 idle minutes (call).

## Models already on the Mac (approved 2026-12-27)
- Apps share the Hugging Face folder (`~/.cache/huggingface/hub`, or `HF_HOME`). An exact copy of Cohere 2 or Nano there is used in place. Finished files are
  named after their checksum, so checking is instant. Any size that fits the Mac's memory is better than a download.
- Other models there that the engine can run and that know English are listed under "Found on this Mac". Each file's description is read in a helper process.
- Files of other apps are never changed or removed. If one disappears, Apple takes over.
- Cohere 2 Nano (528 MB) is the smaller download. Phrases with less than 0.12 s of speech are dropped, because small models make up words for them.
- Models that take a list of names, such as Parakeet, get the names of apps and sites.

## Hindi and Gujarati in English requests (asked for 2026-12-27)
- Cohere 2 doesn't know them. macOS does: its Hindi recogniser hears mixed speech and writes it in English letters. Its Gujarati one gave identical results on 14 clips.
- It hears every phrase alongside the main recogniser. MixedSpeech puts its words in only where the English reading has a word that is neither in the Mac's
  dictionary nor in the name of an app or site, and never with fewer words. If most of its words aren't English, its whole reading is used.
- Settings > Voice > Also understand. On from the start where the region is India or Hindi or Gujarati is one of the Mac's languages (call).
- Costs about 0.05 to 0.09 s after a phrase. "Stop" doesn't wait for it.

## Still to check with the user
Accuracy on the user's real voice through our microphone, whose echo cancellation may cost some accuracy, and Q4 against Q8.
