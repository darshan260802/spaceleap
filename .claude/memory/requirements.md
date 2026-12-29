# Requirements

## From the user
- Free, standalone Mac app with Skydive's features and responsiveness: double-click to start, optional launch at login.
- Any OpenAI- or Anthropic-compatible API: base URL, model, API key, optional API key header name.
- Login with ChatGPT to use the ChatGPT plan. Thinking level configurable, and off where the model allows it.
- Own branding. The user first wanted no mascot, then asked (2026-12-26) for a character with a face only, matching the name. Native-looking, minimal, production-quality UI.
- MacBooks with M-series chips first. Speed and accuracy are the top priority, down to small operations.
- Universal engine (screenshots, not a live video service) chosen on 2026-12-26.

## Skydive behaviour to match
- Launcher on Control+Space; type or talk; steer while it works; double-Esc stops; moving the mouse or typing takes over, then it can resume.
- On-screen drawing and labels, task queue with pause/resume, memory with reset, custom instructions, mouse speed, model speed, keep-focus setting.
- Permissions: Screen Recording, Accessibility, Microphone (voice only).

- Free and open source, with the four-layer engine (Instant, Reflex, Model, Check). Confirmed 2026-12-26.

## Design doc
docs/superpowers/specs/2026-12-26-macbot-design.md, approved 2026-12-26, including the items marked (call).

## Name and look (2026-12-26)
- The app is Spaceleap (final, user's decision). Earlier names: MacBot, Gravity. The name lives in `Brand.swift` and `Resources/Info.plist`.
  Bundle id `app.spaceleap.Spaceleap`. Only the project folder is still called MacBot.
- Colour (user's choice): black, white and silver everywhere. Since 1.7.0 the character is Nimora's orange (#F2551F) instead of gold; gold is only for warnings.
- Spaceleap and Nimora Labs are still two separate things (user, 2026-12-28: "we are not at the merger yet"). Never mention Nimora in the app, the README or on
  spaceleap.darshanpatel.app. Only the colour is shared, so that ONE release serves both websites. Nimora's page lives on the local branch `nimora`.
- Both sites link to releases/latest/download/Spaceleap.dmg, so every release needs a file with exactly that name, and only that one, for one count per version.
  The films on both sites stay as they are until the user's new motion skill is ready.
- Persona: a small world with a moon that leaps through space. The pill is a dark window into space in light and dark mode: stars drift when
  idle and streak when working. It leaps on every step. It speaks in the first person, briefly ("Where to?", "Your turn. I'll wait.").
- Small models invent addresses ("go to models" became models.com). The page in front is searched first, and a guessed home page is refused once.
- Launcher is ONE line in every state: face, message, round buttons. The keyboard button opens a field in the same line. No second input row.
- The face (Face.swift) also draws the app icon through scripts/make-icon.sh. It must stop animating when hidden (checked: 0% hidden, 6-9% visible).
- `main` / `baseline-2` = last version the user confirmed.

## User preferences
- Fonts: smooth, easy to read, not basic or default. Choice is ours; do not ask for font approval.
- Keep building through a phase without stopping for extra approvals.

- Voice is the main way MacBot is used (user: 95%). It is the default everywhere; typing is secondary.
- Every step from the base commit on must be revertable: small commits, a tag per milestone, `main` stays at the last version the user confirmed.
- User prefers Brave over Safari (set in their custom instructions).

## Status (2026-12-26)
- `base` tag: user confirmed typed control works with a real model ("Open Youtube" opened it in Brave).
- `voice-1` tag: live voice. Checked with synthetic Indian-English audio only, not a real microphone.
- `speed-1` tag: instant commands, learned tasks, Reflex picker, faster settling, local proof of completion, quick thinking.
  Logic is tested; real timings not yet known. User's timings before this: read screen 843 ms, first text 1,322, full reply 1,819, action 320.
- Not done from the speed list: automatic close-ups of changed areas, skipping the image, trained Reflex model.

## Model behaviour findings
- User tested GPT-6 Luna: it asked "do you want me to search?", then said done without acting. The runner now accepts such offers itself,
  rejects a first "done" with no action taken, and has an `answer` command for real questions. Risky steps still ask the user.

## Real timings from the user (GPT-6 Luna, ChatGPT plan, 2026-12-26)
Speech to request 340 ms, settle 0, read screen 56, first text 1,797 (p95 2,933), full reply 2,046, action 79, whole task 3,169.
The model is now nearly all of the wait. Settings > Model > Compare Speeds measures thinking level and picture/no picture; decide from its numbers.

User's Compare Speeds, GPT-6 Luna, median of 3, two runs (first words): Off+picture 1,589/1,795, Off 1,077/910, Low+picture 1,535/1,061, Low 989/1,150.
Without a picture is about 0.5 s quicker in 3 of 4 pairs. Off vs Low: no clear difference. So a picture is sent only when the elements don't
describe the window, after a failure, for visual requests, or when the model says `look`.

## Browser behaviour
- Site searches, opening known sites (Web.swift) and "play the third one" (Ordinal) are built in, so they don't depend on learning.
- Chromium reports off-screen items as slivers on the window edge. They are filtered out (about 320 items became 135 on YouTube).
- Moving the pointer only pauses MacBot; clicking or typing makes it re-plan. Settings shows why a task wasn't learned.
- `url` stays in the current tab when it shows the same site (user disliked a new tab per search). It uses the address bar, so no extra permission.
- The model is told about other open windows, because the user gives follow-ups ("play the first one") from a different app.
- "search for X" may be learned per site (startSite), never globally.

- Chromium browsers show only their toolbar (65 items in Brave) until AXEnhancedUserInterface is set on the app; about 2 s later the whole page
  appears (351 items, ~100 ms). The setter returns error -25208 but works. PageAccess switches it on when MacBot opens, off after 10 idle minutes or on quit.
  Quit MacBot normally when possible: a killed copy can't switch it off.
- The address bar is readable at once and gives the site before the page is ready.
- Never read MacBot's own windows through Accessibility: it runs SwiftUI off the main thread and crashes. AXNode refuses, FrontApp.current() skips to the app behind.
- For checks against real apps, build a separate read-only checker with MacBot's bundle id and certificate, print structure only, and never act in the user's apps.

## Providers
- User also uses Amazon Bedrock's `bedrock-mantle` (ap-south-1) with `google.gemma-3-27b-it`: Chat Completions only, reads images, marked Legacy, ends 2027-03-30.
  OpenAI and Gemma 4 models there use the `/openai/v1` path, others `/v1`. Test Connection tries both APIs and both paths, then switches.

- Compatible servers end replies differently (no [DONE], last word and end together, no final line break, not streamed). ReplyReader handles these.
  URLSession reports no error when a chunked reply is cut off, so without an announced end an unfinished last command must never run.

## Voice findings
- Apple's recogniser alone settles about 1.5 s after speech. Detecting the pause locally (0.28 s) and ending the recogniser there gives about 0.35 s.
- NEVER call `finalize(through:)` and keep using the same recogniser: every later phrase comes back as "..." or "-.". Use a new
  recogniser per phrase, with a spare prepared in advance (tested against four alternatives, 2026-12-26).
- Voice checks must include several pauses in one request. A single-pause check hid the bug above and the user hit it.
- A pause is not the end of a request. Words join the same request until MacBot has acted; thinking starts at the first pause, acting 0.55 s later.
- Learn a request only if it names its app or site. "search for X" had been learned as always meaning YouTube.
- Never feed the recogniser silence: it invents words such as "Yeah."
- Approval by voice is off by default because any nearby voice could give it. This keeps the design rule that approval needs a click.

## Releases and stored keys
- User will share a .dmg/.app through GitHub, signed with something free. No paid Apple Developer membership (decided 2026-12-26).
- So: users must click Open Anyway once per download. A constant self-signed certificate keeps macOS permissions across updates; ad-hoc signing would not.
  scripts/make-dmg.sh refuses ad-hoc builds. Losing the certificate means every user has to allow permissions again.
- Keys are NOT in the Keychain: without a Team ID it approves each build by cdhash, so users would get a password prompt after every update.
  Secrets.swift seals them with the Secure Enclave in secrets.sealed (0600). Checked from two different builds: no prompt. Weaker than the Keychain
  only against other software running as the same user.
- Release certificate: "Spaceleap" (login keychain, SHA-1 BF8951E4..., valid to 2046). Backup in ~/Spaceleap-signing-backup, never in the repository.
  Always sign releases with it. Migration code was removed before 0.1.0.

## Phase 2 (2026-12-27)
- Drawing: point, circle, box, arrow, draw, clear, watch. "Where is X" draws without the model. Drawings hold on to the real control, follow it, and go
  once it is clicked. Drawings are cleared before every real click. For teaching, `watch` waits for the user's step, then the model sees the new screen.
- Voice check: CAM++ (Apache 2.0, 14 MB) with the average voice removed, which halved the mistakes. Measured on 26 LibriSpeech speakers, separate
  recordings: equal error 1.6% at 2 s, 4.0% at 1 s, 7.6% at 0.6 s; 4.5% at 2 s with others talking behind. Not yet tested on the user's voice.
  The downloaded model takes exactly 500 frames (its page says any length). CPU only: the Neural Engine took 39 s to prepare.
- **"Stop" must always work for the user** (2026-12-29). It is obeyed unless the voice is clearly somebody else's; then the work waits 5 s and a second "stop" counts
  whoever says it (`Stopping`, after-1.13.0.md). This replaces the stricter rule in the next line.
- "Stop" worked for anyone until 2026-12-28. The user reversed that: with "Only listen to me" on, only their voice stops it (see memory-feature.md). Voice approval needs a sure match, so a short "Allow" isn't enough.
- Do NOT sign test tools with Spaceleap's id and certificate to borrow its permissions (blocked 2026-12-27). Use the preview id and tests without access.

## Accurate pointing and lasting drawings (2026-12-27, night)
- User's three screenshots: circles were drawn exactly on the element the model named, but it named the WRONG id. The real target (a system
  message, a widget, a desktop icon) was not on the list and no picture had been sent. Mapping of coordinates was never the problem.
- Fix: for "show me" requests (Showing.isAsked) read all visible windows front to back (Scene, Layers), desktop icons, on-screen text and what Vision
  recognises (faces, people, cats and dogs, codes), and always send a picture. A label sharing no word with its element is refused once
  (Showing.contradicts). Places given by position are checked in a close-up first. Text reading takes about 0.5 s, so only for these requests.
- Drawings fade after 25 s, on a click or on the next request. Boards and kept drawings stay through new requests and app switches; they go
  with "Clear", "Stop", double-Esc, the pill closing (also by itself after 3 quiet minutes), the Clear Drawings menu item or quitting. User disliked them outliving the pill. Commands: grid, write, erase, keep.
- Tic tac toe is played in Noughts.swift, not by the model. The user is X. It never loses (every game checked).
- Checked on the user's screenshots and with a preview copy only. Not checked live with the real model, microphone or Accessibility.

## Drawing (2026-12-27)
- User: "word by word fixes wont help". Never add word lists, hardcoded shapes or per-subject rules for drawing. Solve the general case.
- The model writes a short JavaScript program (Sketch.swift has the instructions, Program.swift the tools); the app works out positions from the real
  screen and real elements. DrawingProcess runs it in a second, locked copy of the app (no files or network, 3 s). Sketch.issues measures cut-off,
  tiny, overlapping or invisible parts and sends them back once.
- The model decides whether to draw: it can reply `other` or `look` in the drawing tool, or `draw` in the ordinary loop. Sketch.isLikely only saves a step.
- How a model names places (pixels, 0-1000 grid, fractions) is measured on four spots and saved PER MODEL (settings.pointing). It used to be saved per
  connection, so switching models mixed them up.
- Compared on 20 requests with Claude Haiku through the command line: new way better on most, about even or weaker on the solar system and a flowchart,
  and roughly 1.5 to 2 times slower on pictures. NOT yet tried with the user's Kimi. Settings > Model > Compare Drawings does that; if the new way isn't
  clearly better there, the user was promised it goes. Remove EarlierDrawing and the window once decided.
- SVG replies are still accepted. The reader had a stale-index bug that crashed on some replies (fixed, tested).
- 2026-12-27 "where's my battery icon" right after a drawing: a shortcut sent it to the drawing tool, and menu bar status icons were never listed, only
  misread as text ("e•"). Now MenuBar.swift lists them for every app, and the date and battery come from macOS ("This Mac:" in the prompt). Don't route
  by what the last task was. 
  macOS 27: MenuBarAgent draws ALL icons, in slots inside its windows (one window per display); AXExtrasMenuBar of the apps is empty. Checked live through
  the app's own log line (`log show --predicate 'subsystem == "app.spaceleap"'`), since the terminal has no Accessibility access.
- Skydive's model writes picture pixels itself (same units as clicks) and watches live video; its accuracy is the model's. Weak models can't do that, so
  here a guess is never drawn directly: Marker/Spots number everything in a close-up and the model picks an id.
- "Let the model choose positions" (Settings > Model, PixelInk.swift) is Skydive's way. The user decided to KEEP it for better models. Off by default.
- After a drawing the turn ends by itself. Models can't see drawings and used to draw again in a loop.
- Lessons ("show me how") wait 15 minutes for the user's step.

## Indian English speech (2026-12-27, approach only, nothing built yet)
- The Mac is set to en_IN and macOS 27 has en-IN models for both Apple recognisers, so the locale is already right.
- User wants to approve the approach before any work.
- Small test with macOS's synthetic Indian voice (6 phrases): SpeechTranscriber gave identical text with and without contextualStrings, so the app-name
  list we pass seems to do nothing. DictationTranscriber did use it. Errors: "Warp" -> "WAP", "board" -> "bond" (en-IN only; en-US got it right).
- 2026-12-27 "github" always became "get up". Built: SoundAlike.swift compares by sound with app and site names, only where a request must name one
  ("open X", "search X for", "on X"). Literal things on screen win. Typed text is never changed. Apple's dictation recogniser with a name list was no better.
- Proposed: measure on the user's own recorded phrases, then fix names by sound and use alternatives, then a second recogniser only if needed.

## ChatGPT's Instant (2026-12-27, read from ChatGPT.app 26.1218, Contents/Resources/webview.asar)
- Instant = no thinking: the app maps the lane "instant" to reasoning effort "none". Its other names: min -> low, standard -> medium, extended -> high, zero -> none.
- We send the same: reasoning.effort "none" (shown as Instant). Accepted in the user's own tests by gpt-6-luna, gpt-6.1-terra and gpt-5.6-luna, though the
  model list only names low and up.
- Separate from that is Fast: service tier id "priority", about 1.5-2x speed for more usage. Built as the Fast switch (`service_tier: "priority"`), off by default,
  only for ChatGPT plans and api.openai.com. Not yet tried live.

## Working notes
- Command Line Tools lack the SwiftUI macro plugin: use `@LocalState`, not `@State`. Tests need the plugin path in scripts/test.sh.
- Launcher buttons use LauncherButton/SendStyle, not system glass styles, which turn grey while another app is active.
- Known limits: risk words are English only; no app icon yet; look-only close-ups (automatic crops are phase 2).
- Workspace rule: do not read other projects. ~/Work/Projects/MacDive has Skydive findings; user has not said to open it.
- Dev Mac: base M5, 16 GB, macOS 27.3. Command Line Tools only: no Xcode, no `metal` compiler.
  Builds are signed with a local, untrusted "MacBot Development" certificate in the login keychain (user approved 2026-12-26).
- Preview and test copies must use their own Keychain service name, or macOS prompts the user for MacBot's saved sign-in.
- Test once per finished phase, not per edit.

## "Draw" has two meanings (2026-12-28, 1.7.2)
- The user asked for a giraffe in a new Photopea project and it was drawn over the screen. Every request with "draw" went to the drawing tool first, which knew only the app's
  name (Brave). It now gets the page and window too and answers `app` (belongs in a document), `other` (no drawing) or draws.
- In an app the picture is made on ITS canvas with ITS tools, whatever the model. The user rejected making a picture and pasting it in (1.7.2, never published): "we are not
  using it as a chatbot". Never use a model's image creation. `stroke` moves the selected tool along a smooth line, `shade` fills an area with it (Strokes.swift); the model
  sets brush, colour and size through the app. Each line is drawn as soon as it is written. After `app`, covering the screen or finishing with nothing drawn is questioned once.
- "Kept on thinking for five minutes" was 50 s in the log (GPT 6.3 Astra, thinking High), ended by Stop: the whole picture had to be written before anything showed.
- **Time limit (user's decision): off by default, let the model think.** Optional in Settings > Model (1, 2, 5, 10 minutes, counted to the first word). The hidden limits of 120 s (HTTP)
  and 90 s (Claude Code) are gone; only 30 minutes without a single byte ends a request. The bar counts the seconds while it thinks.
- Pretend editor, "make a realistic giraffe", thinking Low: Sonnet first line after 5 s, 97 lines, done in 45 s, good. Haiku 7 s and 33 s, rough. Real Photopea and GPT 6.3 NOT tested.
- `log` is a zsh builtin: use /usr/bin/log. CFNetwork's "summary for task" lines show how long each model request took.
- Earlier requests stay OUT of the drawing tool (a test guards that: a piano once became an old YouTube search).
- Deciding where to draw, live with a pretend Photopea: 51 of 51 finished cases right (Sonnet 7, Haiku the rest).

## Allow everything, and the livelier character (2026-12-28, 1.8.0)
- Asked for: a setting, and a hold on the bar (like the move handle) that allows sending, deleting and so on for as long as the bar is open.
- Shield button on the bar, shown under the pointer, while a step waits for approval, and while it is on. Hold 1.2 s = on, click = off. Ends when the bar closes and on Esc Esc.
  The setting is in Settings > Control, off by default. Never reachable by a request (not in OwnControl), since text on a page could ask for it. Blocked apps, passwords and
  loosening Spaceleap's own protections (`confirmOwn`) still ask or refuse.
- Character: FaceAnimator.swift. Mood sets a pose, springs carry it there, gestures play on top. It looks at the pointer, or at its own while it works; nods when the user pauses;
  looks away while somebody else speaks; changes sides during long thoughts; tongue out while drawing on a canvas; mouth moves with spoken replies; dozes after 40 s; giggles when
  clicked, dizzy after four clicks in 3 s; gold moon while everything is allowed. Reduce Motion: moods only.
- The websites and film still have the earlier character (js/face.js).
