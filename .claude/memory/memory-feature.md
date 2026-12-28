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

## Not checked live
- With a real model: whether it notes the right things by itself. With the real voice: how often the user's own short "Stop" is refused.
- The double press and the stop key on the real keyboard, and staying awake on battery.

## Session mistakes
- Edited files with shell scripts at first, although CLAUDE.md asks for the dedicated tools. Use Edit and Write.
