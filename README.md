# Spaceleap

Say what you need, and Spaceleap does it in your Mac's apps while you watch. Free and open source.

<p align="center">
  <img src="docs/images/pill.png" width="548" alt="Spaceleap hearing a request, carrying it out, asking before it sends something, and finishing">
</p>

It listens as soon as you press Control-Space. Speak while it works to change course, or say "Stop" to end it.
It asks before it sends, buys or deletes, and runs on your ChatGPT plan or any OpenAI-compatible or Anthropic-compatible
model that can read images.

Try "Search YouTube for lofi songs", "Play the third one", "Open Notes" or "Scroll down".

It can also show you instead of doing it. Ask "Where is the export button?" or "Show me how to add a signature", and it
draws on your screen. And it can learn your voice, so it ignores other people, videos and music.

Ask for any drawing, such as "Draw a piano", "Divide the screen into three columns" or "Number these buttons", then "Make it red". Say "Draw a tic tac toe board", then "X in the center", and it plays you. Arrows and circles fade by themselves. Boards, and
anything you ask it to keep, stay until you say "Clear" or "Stop", or the pill closes.

**[Download the latest version](https://github.com/darshan260802/spaceleap/releases/latest)**, then see [Install](#install).
This is an early version, so watch it while it works.

## The character shows what it's doing

<p align="center">
  <img src="docs/images/moods.png" width="812" alt="The golden planet character while idle, listening, thinking, working, asking and done">
</p>

## Setup and settings

<p align="center">
  <img src="docs/images/welcome.png" width="400" alt="The welcome window, which connects a model and asks for two permissions">
  <img src="docs/images/settings.png" width="460" alt="The Voice page in Settings">
</p>

## Install
Needs an Apple silicon Mac with macOS 26 or later.

1. Download the `.dmg` from [Releases](https://github.com/darshan260802/spaceleap/releases) and open it.
2. Drag Spaceleap into Applications, then open it from there. macOS says it can't check the app and doesn't open it.
3. Go to System Settings > Privacy & Security, scroll down to Security and click **Open Anyway**. Confirm with your password.
4. Open Spaceleap again if it doesn't start by itself, and follow its welcome window.

The warning appears because Spaceleap isn't registered with Apple's paid developer programme, so Apple hasn't checked it.
Only continue if you downloaded it from this page. You can compare the download with the checksum in the release notes:

    shasum -a 256 ~/Downloads/Spaceleap-*.dmg

You can also build it yourself.

## Build
Needs Apple's Command Line Tools. Xcode is not required.

    ./scripts/build-app.sh     # creates dist/Spaceleap.app
    ./scripts/test.sh          # runs the core tests
    ./scripts/make-dmg.sh      # creates the download

macOS links permissions to the app's signature. Without a certificate, macOS asks again after each rebuild.
Set `SIGN_ID` to the name of a code signing certificate to avoid that. A free self-signed one works.

## Use
Press Control-Space and say what you need, or click the bar to type. Speak while it works to change course.
Say "Stop" or press Esc twice to stop.
Move the mouse or type in another app to take over; Spaceleap carries on after you pause.

## Good to know
- Spaceleap asks before it sends, buys or deletes. It recognises those buttons by their English names only, so watch closely in other languages.
- It can make mistakes. Better models make fewer.
- Updates are manual for now: download the new version and replace the old one.

## Privacy
Speech is turned into text on your Mac. Pictures of your screen go only to the model you choose and are never saved.
If you let it learn your voice, it keeps numbers that describe the voice, sealed on your Mac, and no recording.
Keys are kept in a private file that only your Mac's security chip can open. Learned tasks stay in a private file on your Mac. No analytics.

## Licences
Spaceleap is MIT licensed. Figtree and Geist Mono are under the SIL Open Font License, included in `Resources/Fonts`.
The voice model is CAM++ from 3D-Speaker, under the Apache License 2.0. Details are in `Resources/Voice`.
Spaceleap is not affiliated with OpenAI or Anthropic.
