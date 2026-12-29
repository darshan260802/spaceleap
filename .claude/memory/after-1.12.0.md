# After 1.12.0 (2026-12-29): stuck in "Thinking" with Claude Code, replies not spoken

Released as 1.13.0 on 2026-12-29. The user checks it on the released app, not the test app.

## Stuck in "Thinking"
- Cause: `ClaudeWorker` yielded to and finished replies while holding its lock. Swift cancels a task with that task's own lock held and calls `interrupt` from there, and
  resuming needs the same lock. Deadlock; `ClaudeSessions` (an actor) then blocks too, so every later question hangs until the app is quit.
- Rule: never resume a continuation, or yield to or finish a stream, while holding a lock that a cancellation handler takes.
- Reproduced with the unmodified client and a fake `claude`: 10 of 10 runs. The user's own freezes were never caught live.
- `ClaudeWorker` now lives in Core so `ClaudeWorkerTests` can run it against a small Python stand-in. With the old locking the test fails.
- A copy that says nothing at all for 120 s while an answer is due is closed with an error (approved by the user). Measured on real Claude Code: 177 s of thinking, 3371 signs of life,
  never more than 2.0 s apart. This isn't a thinking limit: that stays off by default.
- Log category `claude`: copies started, interrupted, closed and why. Never words.

## Replies not spoken
- They were tied to `isListening`. Push to talk closes the microphone before the reply comes. The wake listener also keeps macOS's microphone sign on while live listening is off.
- `say` updates during a task were only shown. Now spoken, and the prompt asks for a short say when the user speaks up during a task.
- After the wake phrase, `settleWoken` restarted listening, and that stopped the reply being read.
- Rules asked for: "Speak replies" off: never. On: unless the microphone was switched off by hand (or the bar opens for typing). "Speak when the mic is off" (off by default): always.
- `Aloud` and `SpokenQueue` (Core, tested) decide. A reply waits for an update being said; one that comes while the talk key is held is read when it is let go, if still current.
- NOT checked by ear.

## Talking over a reply
- Asked for: the reply ends at once when it is the user AND they talk to Spaceleap. Others, noise and its own voice change nothing. Every word counts, the rest of the reply is dropped.
- Why it didn't: words were only looked at once the phrase had ended, and only a `sure` voice counted. A phrase with an echo or somebody else in it is at most `user` (VoiceGuard.sort).
- Now `SpeechSignal.voice` reports the voice from 0.8 s of speech on, every 0.4 s. `Interruption` (Core, tested) wants one `sure` or two `user`, then judges the words by the usual
  rules. When they could be either, the judge model is asked and the natural voice is softened meanwhile. `Echo` recognises the reply's own words when no voice was learned.
- "Stop" alone can be too short to tell the voice by. Then it goes on and shows "Was that you?".
- Measured with 8 Apple voices and the real voice model, clean sound: user noticed 24 of 24 after 0.8 to 1.2 s (balanced); others taken for the user by voice alone 8 of 168 (strict 3).
- NOT checked: the user's own voice, real echo from the speakers, a noisy room.

## Direct talk that was ignored
- "I will be calling you Friday so update your wake phrase" scored 10 (balanced needs 15) and was dropped without a word. The judge wasn't told that the assistant has a name and settings.
- New wording, 50 sentences, two runs: direct 19 and 21 of 25 (before: 12), side talk accepted 2 of 25 (before: 5). Scores vary between runs, so never judge a wording by one.
- Its wake phrase, and being given a name "from now on", count without asking. The log now says when a request is taken back.
