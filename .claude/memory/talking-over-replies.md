# Talking over a reply: pause first, decide afterwards (started 2026-12-31)

## Asked for by the user
- Not about stop words. While a reply is read aloud and the user starts to say anything, in any language, playback goes completely silent as soon as there is credible
  evidence of a real foreground word from the user. It doesn't wait for the whole sentence or for the model.
- If it turns out not to be the user, or not meant for Spaceleap: go on exactly where it paused. If it was meant for it: drop the rest of the reply and do what was asked.
- Never pause for every sound the microphone picks up: stray or nonsense transcriptions, short noise, the reply's own echo, distant voices, a crowded market. Filter those BEFORE
  pausing. Short utterances of the user still have to work.
- Tests first, with noisy places and exact resuming. The running app is left alone; no commit or push unless asked.

## Why it didn't work in 1.14.2
- `Interruption` ended a reply only for a stop word (English), a known command, or a yes from the model. Until then the reply only got quieter. In tests 0 of 18 ordinary sentences
  and 0 of 20 Hindi and Gujarati "stop"s ended it without the model.
- The live words come from Cohere, which writes nonsense for Hindi and Gujarati ("bas karo" -> "Bhaskar"), so words can't be the evidence. The voice and its loudness have to be.
- Playback itself ends 22 to 29 ms after the decision.

## Now (1.15.0)
- `Foreground` (speech that rises 5 dB above the last seconds), `EarlyVoice` (looks at the voice from 0.25 s, every 0.1 s, and once more when a short word is over) and `ReplyHold` (pause,
  resume, drop; never silent for more than 10 s) in `ReplyHold.swift`, all in Core and tested. `SpeechSignal.close` carries it, `AppModel.take` acts on it.
- The model is asked once, about the whole sentence. Asking about half sentences while they were said is gone, and so is playing at a quarter of the volume.
- `ReplyPlayer.pause` stops the whole AVAudioEngine. Stopping only the player node loses what the change of speed still holds. Rendered to memory: 0 samples differ after three pauses.
- Without a learned voice it takes a word that the reply doesn't have (`Echo.addsWords`), and anybody close can pause it.

## Measured (11 real men of OpenSLR 78 on one microphone, real engine, balanced)
- The user: quiet 43 of 43 (median 0.39 s), over the reply's echo 43 of 43 (1.13 s), crowd 10 dB below 37 of 43, crowd 5 dB below 21 of 43, a word of 0.5 s 42 of 43, of 0.35 s 26 of 43.
- Paused wrongly: noise 0 of 11, echo 0 of 44, 15 s of crowd 1 of 11, somebody far 9 of 110, somebody as close and loud as the user 27 of 110. Then it resumes.
- NOT checked: the user's own voice, a real room, the running app from end to end.

## "It answers the same thing again and again" (found in the log of the user's Mac, 2026-12-31)
- Not playback: every repetition was a new request to the model. Task 56 sent 25 in three and a half minutes, 16 of them exactly 5.2 s after the last answer: `expect` waiting its 4 s in vain.
- The runner called a turn progress as soon as a click was carried out, so only the limit of 60 turns ended it. `LoopGuard` (Core) warns the model and then ends the task.
- `say` was never written to the journal, while USER SAYS stayed there, so the model answered the user anew each turn. Now "YOU SAID ALOUD" is listed, and near repetitions aren't spoken.
- What Task 56 was waiting for on the screen isn't known: the log never holds words.
- Rule: whatever the user is told has to be in the journal, and a new way to ask the model again needs a limit.

## 1.15.0 did not work at all in the real app (user, 2026-12-31). Causes, from the log
- macOS's Siri listeners (corespeechd, historicalaudiod) run input while ANYTHING plays and for 1.1 s after. `OtherApps.areRecording` took them for another app and left echo
  cancellation out exactly while a reply was read. Proven with silent playback.
- After the wake phrase the session stayed on the plain microphone, and `settleWoken` closed it just before the reply. Only the wake listener was left, which never reports a voice.
- Without echo cancellation the detector fails once the reply is as loud as the user: 18 of 43, and 6 of 43 when it is 6 dB louder (simulated room). The bench had only tried -15 dB.
- Rule: a test of the parts isn't a test of the feature. Before saying it works, look in the log of the real app for the lines below.

## Now (1.15.1)
- `Ears` (Core, tested) decides who listens before every reply; `Speaker.onBegin` asks it, also for queued replies. `VoiceSession.cancelEcho` changes the microphone under a running session.
  The first sound waits for it, 0.7 s at most. After the wake phrase it is done when the request has been said.
- A microphone that is open only for the reply ignores talk that has nothing to do with it (`listensAlong`).
- Log, category task: "A reply begins. Listening: ...", "Listening to the user during the reply: ..., without its echo: ...", "Paused a reply". Category voice: how close a voice came.
- The user's clicks while the model answers no longer count as being stuck (four of them ended a task).
- Rejected for now: an echo canceller of our own (works in simulation, 0.4% CPU, but fails with 230 ms of delay or clock drift). It would help while another app records.
- NOT checked: a real voice over a real reply. While another app records, talking over a loud reply still often fails.
