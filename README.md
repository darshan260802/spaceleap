# Spaceleap

A free, open-source Mac app that sees your screen and works in your apps when you ask.
It runs on your ChatGPT plan, or any OpenAI-compatible or Anthropic-compatible model that can read images.

Early version. Watch it while it works.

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
Keys are kept in a private file that only your Mac's security chip can open. Learned tasks stay in a private file on your Mac. No analytics.

## Licences
Spaceleap is MIT licensed. Figtree and Geist Mono are under the SIL Open Font License, included in `Resources/Fonts`.
Spaceleap is not affiliated with OpenAI or Anthropic.
