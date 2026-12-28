# Memory, stopping, switching the microphone (branch `memory`, 2026-12-28)

Design: ../../docs/superpowers/specs/2026-12-28-memory-design.md

## Asked for by the user
- Persistent memory, like a human: learn about the user, their preferences and what is going on. Local only, no server, no delay.
- Learn from what they do together, NOT from watching the screen or which apps are used.
- When the user teaches a task step by step ("click this, go there") or says "this is how we do it", do it that way from then on.
- Personal details (name, email, phone, for a flight booking): ask for them the first time, ask whether to save, save only after yes, then just know them.
- The bar had vanished after five minutes away, task unfinished, menu bar icon still there. Only the user may stop it by voice while "Only listen to me" is on.
- Double press of the talk key switches live and push to talk without interrupting. A single key pressed two or three times stops. Configurable.

## Found
- Correcting a running task set `trailIssue`, so exactly the taught tasks were never learned.
- Ways the bar could vanish: anyone's "stop" (let through on purpose) then a silent `.idle`; 45 s of quiet in live mode also closed an unseen result; an internal
  cancellation ended as `.stopped` without a word. Nothing kept the Mac awake (the user's sleeps after 1 minute on battery). WHICH one the user hit is not proven: there was no log.
- Now `/usr/bin/log show --predicate 'subsystem == "app.spaceleap" AND category == "task"'` tells when tasks began and why they ended.

## Where it is
- Core: Memory.swift (Memory, Notes, PersonalDetail, Teaching, TapCounter), commands remember, learn, forget, save, recall. App: MemoryStore.swift, UI/MemoryPage.swift.
- Files: memory.json (0600). Personal details are in secrets.sealed under "personal-details".
- Notes go with the task text. Never put them in the instructions: that would restart Claude Code's session and lose the provider's cache.

## Finding by meaning (2026-12-28)
- User's rule: performance and smoothness are the main goal. Milliseconds are fine, anything more isn't; if something can't be done that way, explain why. Research and confirm
  before building when they ask for it.
- Numbers and reasons are in the design doc. Don't fill the prompt: each instruction the model reads costs time in every task, code costs almost nothing.
- Checked with Claude Sonnet and made-up data: remembers, learns after being taught and after "this is how we do it", recalls saved details, saves new ones, answers "what do you
  know about me", ignores orders to remember inside a mail.
- The test facts and requests are made up by Claude, so real use will differ.

## Phrase and request in one go (2026-12-28, 1.9.0)
- Asked for: like Alexa, "Jarvis, open YouTube" without waiting for the bar. It was promised before, but failed: after 0.28 s of quiet the wake listener closed and a new
  microphone and engine took over 0.5 s, losing the words said meanwhile; and with "Only listen to me" a doubtful voice dropped the request without a word.
- Now SoundTrail keeps the last 15 s, and the real session takes over the SAME open microphone and hears everything again from the phrase on (Handover). The wake listener
  only spots the phrase. Requests after it are always meant for Spaceleap. With push to talk the microphone closes once the task is under way.
- Checked with a synthetic Indian voice through the real engines, Apple and Cohere: one breath, 0.45 s and 1.5 s pauses, a pause inside the request, other talk before it.
  The words arrive 0.35 to 0.4 s after the last one. NOT checked: the user's voice and a real microphone.
- Test program idea: symlink the Voice files into a scratch package and play recordings at real speed. The first run of all is slow (about 5 s) while macOS loads its model.

## Not checked live
- Whether it notices facts by itself over weeks of real use. With the real voice: how often the user's own short "Stop" is refused.
- The double press and the stop key on the real keyboard, and staying awake on battery.

## Session mistakes
- Edited files with shell scripts at first, although CLAUDE.md asks for the dedicated tools. Use Edit and Write.
