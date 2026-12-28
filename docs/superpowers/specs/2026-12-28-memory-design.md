# Memory, stopping and switching the microphone

Asked for by the user on 2026-12-28. Decisions marked (call) are the builder's.

## Why
Spaceleap should get to know its user like a person would, and never need the same thing explained twice. Stored on this Mac only.

## Goals
1. **Facts:** names, preferences, projects, the apps the user likes. Learned from requests, corrections, answers and tasks. Nothing is watched in between.
2. **Taught ways:** when a task goes wrong and the user guides it step by step, or says "this is how we do it", the next similar request is done that way.
3. **Personal details** (added by the user while this was being built): when a task such as booking a flight needs a name, email or phone number, it asks once, then asks
   whether to save them. They are saved only after a yes, and used without asking the next time.
4. **Stop:** with "Only listen to me" on, only the user's voice can stop it.
5. **Bar:** it never disappears with a task's result unseen, and it says why a task stopped.
6. **Keys:** pressing the talk key twice switches between live and push to talk without disturbing the work. The stop key and its two or three presses can be chosen.

Not wanted: a server, extra waiting, background reading of the screen.

## Approaches to memory
| Way | Trade-off |
| --- | --- |
| **The working model notes things in its own reply (chosen)** | No extra request and no wait. Depends on the model noticing, so taught steps also have a local fallback |
| A second request after each task | More thorough, but costs allowance every time |
| Apple's on-device model | Private and free, but weaker and not on every Mac |

## Design
- `Memory` (core, pure, tested): facts, taught ways, and a short diary of requests. Limits, duplicates, secrets and choosing what is relevant are settled there.
- Commands: `remember "fact"`, `learn "kind of task" "step; step"`, `forget "fact"`. They never count as doing the task.
- Personal details: `save "email" "a@b.c" "phone" "..."` always asks the user first. Sealed with the Mac's security chip, like API keys. Tasks only say which details exist;
  the values are sent when the model asks with `recall` (call). A fact holding an email address or phone number is refused, so nothing gets around the question.
- Memory goes with the task text, not the instructions, so the provider's cache and Claude Code's open session stay valid (call).
- What is sent has a size limit. Entries that share words with the task or were used lately go first (call).
- Fallback (call): a task that succeeded after at least two spoken instructions, or one that says to do it this way in future, is saved from the user's own words.
- An exact match with a taught way goes to the model, not to a local shortcut, and removes the shortcut (call).
- The diary keeps the request and whether it worked, never the result, which may hold something private from the screen (call).
- Anything that looks like a password, code, key or card number is refused (call).
- `memory.json`, readable by this user only, written in one step. A damaged file is set aside, not overwritten.
- Settings > Memory: on or off, see, edit and forget. Learned tasks move there.

## Finding by meaning (approved 2026-12-28)
The user: save everything, send only what is relevant, ship it inside the app, and nothing may cost more than milliseconds.
- Everything is kept (limits of 10,000 facts, 2,000 ways and 20,000 requests only guard against a runaway). At most 1,600 characters of facts go with a task, and past 500 only
  those that have something to do with it. The model is told how many are left out and can look through all of them with `recall "topic"`.
- "What do you know about me?" gets an overview of up to 12,000 characters instead of a search, newest first, and says when that isn't all.
- `Meaning`: potion-base-8M (MIT) with one byte per number, 7.7 MB, in Resources/Memory, made by scripts/meaning/make.sh. Plain Swift, no neural network to run.
- The working model writes topic words next to each fact, also in Hindi. That is what makes mixed-language requests work, since the small model knows English only.
- `MemoryKeeper` is an actor: nothing of this runs on the main thread. It is asked only once a task needs the model, saving goes on beside it, and the result is shown before
  anything is noted.

| 200 made-up facts | Right fact sent, of 63 | Hindi mixed in, of 8 |
| --- | --- | --- |
| Shared words, then recent (first version) | 19 | 3 |
| Meaning only | 53 | 6 |
| Meaning, topic words and shared words (built) | 62 | 8 |

Apple's own models were far weaker (top ten: 9 and 11, against 42). MiniLM found 57 without topics, but is three times as large and needs Core ML.

| Time, optimised build, M5 | 200 facts | 1,000 | 10,000 |
| --- | --- | --- | --- |
| Find for a task | 0.1 ms | 0.2 ms | 2.3 ms |
| Remember one more | 0.7 ms | 0.7 ms | 1.8 ms |
| Read at start, in the background | 14 ms | 26 ms | 267 ms |

First word from Claude Sonnet, 16 pairs side by side: 1,057 ms with the memory, 1,087 ms without, so no difference that can be measured. The first, longer wording of the
instructions seemed to add about 0.1 s and was cut by a third.

## Stopping
- "Stop" is checked like any other words. One too short to recognise (under 0.4 s of speech) is not acted on, and the bar names the stop key.
- A task that ends while the user is away stays on the bar. The microphone still closes after 45 seconds.
- The Mac and its display stay awake while a task works, not while it waits for an answer.
- Each start and end is written to the system log with its cause, without the request.
