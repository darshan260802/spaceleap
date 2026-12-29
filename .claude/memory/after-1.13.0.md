# After 1.13.0 (2026-12-29): "Stop" was ignored

The user shouted "stop" again and again; the log of their Mac shows three "Ignored a stop from an unknown voice" in ten seconds, then the stop key.

## Causes, all mine
- With "Only listen to me", a "stop" needed a voice match. One word is under 0.4 s of speech, which `SpeakerCheck` always calls `unclear`, and unclear was refused. Reproduced: a learned voice's plain "Stop." was refused every time.
- Shouting makes it worse: a shout measures as a stranger.
- "Stop, stop, stop!", "Bro, stop it" weren't on the list of stops, so they were treated as ordinary words.
- 1.13.0 dropped the exception that let any "stop" end a spoken reply.
- Repeated shouts ran into each other: each phrase waited for the next one.

## Now
- `Stopping` (Core, tested) decides. `VoiceIntent.isStop` knows how people shout it. The engine passes a stop on at once, by itself, with whose voice it was.
- A clearly different voice: the work waits 5 s, the bar asks, a second "stop" within 12 s or two in one breath count.
- An unsure "stop" over a reply ends the reply but never closes the bar.
- Rule: a missed stop is far worse than one too many. Never put a check in front of it that a short or shouted word can't pass, and test with real audio, not only with verdicts made up in a test.

## Measured
Real engine and voice model, one Apple voice learned, 13 recordings: plain, quick, shouted and "bro" stops obeyed 0.3 to 0.4 s after the word; a fast shouted triple is taken for a stranger, so it needs the second shout.
NOT checked: the user's own voice, a real room, the running app from end to end.
