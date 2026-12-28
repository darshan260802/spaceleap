# Café listening, "meant for me", Claude Code (branch `claude-code-and-cafe`, started 2026-12-28)

## Asked for by the user
1. **Never lose the user's words.** With "Only listen to me" on, words it didn't recognise as the user's cleared the whole input. In a café it must hear
   everything, keep only the user's words and ignore the rest. Never clear the input.
2. **"Is this meant for me?"** Tell requests from talk with a friend, a group or a call, with a setting like Voice match (relaxed, balanced, strict).
3. **Claude Code as a fourth provider**, next to the ChatGPT plan. It must REMEMBER: one ongoing session, not a new process for every call. The user
   wants "go back to the third last step" to work without explaining again. Cached history is cheap, so don't drop it to save tokens.
4. Work on a separate branch, install and open the build when done. Not a release.

## Decided
- Claude Code stays out of public releases until Anthropic says in writing that it is allowed. `OffersClaudeCode` in the built Info.plist switches it on,
  `CLAUDE_CODE=1 scripts/build-app.sh` sets it, and make-dmg.sh refuses such a build.
- The same memory for the ChatGPT plan and API keys comes later, after measuring its cost there. For now they get the steps of recent requests as text.

## Measured (2026-12-28, Claude Code 2.1.358, the user's Pro login, made-up screens)
- First words, thinking off, process waiting: Haiku 0.65 s, Sonnet 0.96 s. Started on demand: about 0.5 s more. One process: 235 MB.
- 16 steps in one session: steady 0.7 s, and it found "three before the last one". Against fresh calls, by API prices: +2% Sonnet, +24% Haiku.
- `--bare` doesn't use the plan login. `--safe-mode` keeps the user's hooks, plugins and CLAUDE.md out and does.
- Stop: a `control_request` with `interrupt` ends the reply and keeps the session.
- Side talk, 32 sentences written by us, cut-offs chosen afterwards: word rules alone let in 6 of 16. Haiku scoring 0-100: from 30 up 10 of 16 requests and no
  side talk, from 15 up 15 of 16 and 3 of 16.
- blink-8M was never put in the app, and the models that are (Silero, CAM++, Smart Turn) don't understand meaning. The main model decides.

## Why words were lost
A phrase ends at 0.28 s of quiet. A friend's voice fills the user's pauses, so both became one phrase, judged as one voice and removed as a whole.
Two people at exactly the same moment still can't be separated.

## Built (2026-12-28), confirmed by the user the same day released in 1.5.0 without Claude Code
- `VoicePieces` (Core) judges 1.5 s windows and cuts at the longest pause nearby; `VoiceGuard.sort`, `SpeechEngine.followSpeaker` (every 0.7 s of speech) and
  `passOn` use it, so a friend who goes on talking doesn't hold up the user's request. A phrase with parts removed is read again without them.
- Checked with two synthetic voices through the real engine (Apple's recogniser): user then friend, friend then user, each alone. All gave exactly the user's
  sentence. NOT checked: real voices, a real cafe, the Cohere path, two people at once.
- `Addressed.Care` (Settings > Voice > Talking to others). In balanced and strict the model scores anything that isn't a known command or named; the runner
  thinks meanwhile and a hold called "meant" keeps it from acting. No answer in 6 s: goes ahead when idle, ignored while working.
- `ClaudeCodeClient`: `ModelRequest.update` marks a turn of the ongoing conversation and holds only what is new. Requests without it get a copy of their own.
  A new conversation starts at 90k (Haiku) or 150k tokens, after 30 quiet minutes, or with other settings; then the last 10 requests with their steps go as text.
- Live check: remembered clicks before a stopped reply, Haiku and Sonnet. Not checked: reaching the plan's limit, signing in from the app.
- Fixed on the way: a hold also kept the MODEL waiting, though the notes said it starts at the first pause. Now only acting waits.
- After every public release, also install a local build with the same version for the user (`CLAUDE_CODE=1 scripts/build-app.sh`, copy to /Applications).
  Otherwise the in-app update replaces their copy and Claude Code is gone.
- Charging money, the licence and an Apple Developer account are for later (user, 2026-12-28). Don't bring them up again unasked.
