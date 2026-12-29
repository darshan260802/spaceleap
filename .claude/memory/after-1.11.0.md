# After 1.11.0 (2026-12-29): update hang, lost words, independent pointer. Released as 1.12.0

## Asked for
1. Updating must work with the bar open, from the bar, the settings and by itself. No task, microphone or dialog may leave it hanging.
2. Pointer setting "own" must never move or borrow the user's pointer, for any action. "mine" stays as it is. Say which cases can't work and why.
3. Find what made it "interpret instead of listen" since 1.11.0. Small, well-founded changes only, no guesses.

## Update hang
- Cause: the new version was in place, then `isQuiet` waited without limit for phase idle, microphone off and an empty draft. An open bar breaks all three.
- Now `UpdateWait` (Core, tested): by hand only a running task delays it, 60 s at most, with Restart Now. By itself it never interrupts, and asks after an hour.
- If quitting gets stuck the app leaves after 8 s. An open sheet does not block `NSApp.terminate` (tested).
- Checked with the real Updater.swift in throwaway apps: bar, task, sheet, stuck quit, automatic. Signature check stubbed there.
- The update is done by the OLD version, so going from 1.11.0 to the next one still needs the bar closed.

## Listening
- 1.11.0 changed nothing in it: speech engine, pauses, turn detection and `Addressed` are identical in 1.9.0 and 1.11.0 (git diff empty).
- 1.10.0 made replies longer and spoken; everything said over a reply was thrown away. Now a clearly recognised voice (`sure`, only with Only listen to me) ends the reply and counts.
- Since 1.5.0: each uncertain part of a request asks the model (up to 6 s). The first answer restarted the run, and the parts still being asked about were dropped,
  because their run id was old. The new run didn't wait for them either. Now `SpokenPieces` (Core, tested) keeps the order and the run holds for them.
- Parts judged as talk ("he", "we", "was") inside the user's own unfinished request were dropped at once. With a recognised voice the model is asked instead.
- The prompt never said what USER SAYS means for steps that were dropped. Now it does.
- NOT proven live: that these are exactly what the user met. The log keeps no words.

## Pointer (built and measured with the real InputDriver in a test app)
- `CGEvent.postToPid` works only if the event carries the window number (field 51) AND the place inside the window (`CGEventSetWindowLocation`, private, found with
  dlsym). Without them apps drop it silently. No SkyLight sending needed. If a later macOS lacks it, the pointer is borrowed as before.
- Works in AppKit, WebKit and Brave without the user's pointer: click, double, right, drag, stroke, scroll, pop-up menus. The menu bar is pressed by name (AXPress).
- Can't work: hovering (apps hear of it from macOS, which only knows the real pointer). After a hover the next click keeps the borrowed pointer, or the menu closes.
- Limits: moves of a stroke say "no button held" (`buttons` = 0), so a web canvas that checks that won't draw. Drag and drop in WebKit failed 3 of 4 times while the
  user's mouse moved, and worked 4 of 4 with it still; Brave 8 of 8. Not tried: dragging between apps, menu bar icons, second screen, Safari itself, Electron.
- `WindowPick` (Core, tested) chooses the window: the app that is there by Accessibility, else the frontmost ordinary window.
- User, 2026-12-29: never remove what worked. So in "own" mode hovering, dragging and drawing borrow the pointer as in 1.11.0 and give it back; clicks and scrolls
  do so only when no window can be reached.
- "mine" goes through the same code as before.
- To measure again: a test app in ~/Applications with a signature that stays the same (throwaway certificate in a keychain of its own). Ad-hoc signing loses the permission
  on every build, and the old entry then blocks the new one.
- On the user's macOS (27.3) the Accessibility switch is under Privacy & Security > System & App Protection Override; Privacy & Security > Accessibility shows 0 apps.

## Trail
- Asked for: black with small white stars, whenever its pointer moves; stars golden while everything is allowed (`AppModel.allowsEverything`), like the moon.
- `Trail` (Core, tested) makes the shape, `TrailSheet` in OwnCursor.swift draws it. Gone half a second after moving. Not shown with Reduce Motion. Not in pictures for the model.
- User's feedback, done: equal width from origin to pointer (no cone), soft edges. The edge is the blurred shadowPath; never draw a hard-edged fill at full width. It leaves by drawing in its old end and fading.
