<div align="center">
  <img src="docs/images/icon.png" width="128" alt="">
  <h1>Spaceleap</h1>
  <p><strong>Say what you need, and Spaceleap does it in your Mac's apps while you watch.</strong></p>
  <p>Free and open source. Works with your ChatGPT plan, or with the AI model you choose.</p>

  [![Download](https://img.shields.io/github/v/release/darshan260802/spaceleap?label=download&color=ffc747)](https://github.com/darshan260802/spaceleap/releases/latest)
  ![macOS 26 or later](https://img.shields.io/badge/macOS-26%2B-black)
  ![Apple silicon](https://img.shields.io/badge/Apple%20silicon-required-black)
  [![MIT licence](https://img.shields.io/github/license/darshan260802/spaceleap?color=black)](LICENSE)

  [Install](#install) · [What you can say](#what-you-can-say) · [Models](#choose-a-model) · [Privacy](#privacy) · [FAQ](#faq)
</div>

https://github.com/user-attachments/assets/92646c3c-dfd8-474b-a02d-5ab374137863

Press **Control-Space** and talk. Spaceleap reads your screen, moves the pointer, clicks and types. Speak while it works to
change course, or say "Stop". It asks before it sends, buys or deletes anything.

> [!NOTE]
> Spaceleap controls your real apps and can make mistakes. Watch it while it works, and press Esc twice to stop it at once.

## Features

- **Does things for you** in ordinary Mac apps and on websites, one visible step at a time.
- **Shows you instead**, when you'd rather do it yourself. It points at the right button and waits for you to press it.
- **Draws on your screen**: pictures, diagrams, charts, and notes on what is there.
- **Listens as you speak**, with speech turned into text on your Mac. It can learn your voice and ignore everyone else.
- **Answers simple requests at once.** Opening apps and sites, searching, scrolling and finding a button need no AI model.
- **Remembers tasks** that went well, so the next time is quicker.
- **Uses the model you want**, from OpenAI, Anthropic or any compatible service, including one on your own Mac.

## Install

Needs a Mac with Apple silicon and macOS 26 or later.

1. Download the `.dmg` from the [latest release](https://github.com/darshan260802/spaceleap/releases/latest) and open it.
2. Drag Spaceleap into Applications, then open it from there. macOS says it can't check the app and doesn't open it.
3. Go to **System Settings > Privacy & Security**, scroll down to Security and click **Open Anyway**. Confirm with your password.
4. Open Spaceleap again if it doesn't start by itself. The welcome window helps you connect a model and allow two permissions.

[Why does macOS warn me?](#why-does-macos-warn-me-about-the-app)

<p align="center">
  <img src="docs/images/welcome.png" width="400" alt="The welcome window, which connects a model and asks for two permissions">
</p>

## What you can say

| To | Say |
|---|---|
| Open something | "Open Notes" · "Go to GitHub" |
| Search and pick | "Search YouTube for lofi songs", then "Play the third one" |
| Get a task done | "Make a new note called Groceries and add milk and eggs" |
| Find something | "Where is the export button?" · "Where's my battery?" |
| Learn how | "Show me how to add a signature" |
| Draw | "Draw a house with a garden", then "Make the roof blue" |
| Mark up the screen | "Divide the screen into three columns" · "Number these buttons" |
| Play | "Draw a tic tac toe board", then "X in the center" |

You can also click the bar and type.

**While it works:** say "Stop" or press Esc twice to stop. Move the mouse or type in another app to take over; Spaceleap carries
on when you pause. Say "Clear" to remove drawings.

### It draws

The model describes a drawing as a small program, and Spaceleap works out the exact positions on your screen. These were drawn
from one sentence each by Claude Haiku, a small and quick model:

<p align="center">
  <img src="docs/images/drawings.png" width="812" alt="A bicycle, a house with a garden, a weekly calendar, a clock, a cat and a snowflake, all drawn by Spaceleap">
</p>

### Its face tells you what it's doing

<p align="center">
  <img src="docs/images/moods.png" width="812" alt="The golden planet character while idle, listening, thinking, working, asking and done">
</p>

## Choose a model

Spaceleap needs a model that can read images. Open **Settings > Model** and pick a connection:

| Connection | What you need |
|---|---|
| **ChatGPT plan** | Sign in with your Plus or Pro account. It uses your plan's allowance. |
| **OpenAI compatible** | An address, a model name and usually a key. Works with OpenAI, many cloud services and local servers. |
| **Anthropic compatible** | An address, a model name and a key. |

Then press **Test Connection**. It checks that the model reads images and which thinking levels it accepts.

- **For speed**, set Thinking to **Instant**, and use **Compare Speeds** to time your own setup.
- **For accuracy**, choose a stronger model. Small models make more mistakes in long tasks.
- Your provider may charge for what you use.

## Privacy

There is no Spaceleap server, no account and no analytics.

**Stays on your Mac**
- Your speech. Only the text of your request goes further.
- Your voice, if you let it learn it. It keeps numbers that describe the voice, sealed by your Mac's security chip, and no recording.
- Your keys and sign-in, sealed the same way.
- Tasks it has learned.

**Goes to the model you chose, while you use it**
- Your request, and recent ones for context.
- The text and buttons on your screen, the names of open windows and apps, and the date and battery level.
- A picture of your screen, when the task needs one. Spaceleap doesn't save these pictures. Your provider's own rules apply to what it receives.

## Safety

- It asks before steps that look like sending, buying, deleting, installing or sharing, and before clicking in System Settings.
- It doesn't type into password fields, and it doesn't control password managers. You can block more apps in Settings.
- Text on the screen is treated as information, not as instructions. No protection of this kind is perfect, so be careful with pages you don't trust.
- It recognises risky buttons by their **English** names only. In other languages, watch closely.

## FAQ

### Why does macOS warn me about the app?
Apple checks apps only from members of its paid developer programme, and Spaceleap isn't registered there. Only continue if you
downloaded it from this page. You can compare your download with the checksum in the release notes:

```sh
shasum -a 256 ~/Downloads/Spaceleap-*.dmg
```

Or [build it yourself](#build-from-source).

### Why does it need these permissions?
**Accessibility** lets it read buttons, click and type. **Screen Recording** lets it see what is on the screen. macOS asks for the
**Microphone** when you first speak to it.

### I allowed a permission, but Spaceleap says it's missing
Quit and reopen Spaceleap. If that doesn't help, remove it from the list in System Settings > Privacy & Security, then add it again.

### It mishears me
Under **Settings > Voice**, choose your own kind of English or another language. For English you can also switch Recognition to **Cohere
Transcribe 2**, which copes better with names and accents. It is an extra download of 1.4 or 2.35 GB, depending on your Mac's memory, and
runs on your Mac. **Cohere 2 Nano** is a smaller one of 528 MB. Speech models that other apps already downloaded are found and used where
they are. **Also understand** lets you mix another language, such as Hindi or Gujarati, into English. Spaceleap also compares unusual words with the names of your apps and popular sites by their sound.

### It points at the wrong thing
That is usually the model. Press **Test Connection** to see whether yours points accurately, or try a stronger one.

### How do I update?
Download the new version and replace the old one. Your settings and permissions stay.

### How do I uninstall it?
Quit Spaceleap and move it to the Bin. To remove its data too:

```sh
rm -r ~/Library/Application\ Support/app.spaceleap.Spaceleap
defaults delete app.spaceleap.Spaceleap
```

## Build from source

Needs Apple's Command Line Tools (`xcode-select --install`). Xcode is not required. The first build downloads
the speech engine, [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp), and checks it.

```sh
git clone https://github.com/darshan260802/spaceleap.git
cd spaceleap
./scripts/build-app.sh     # creates dist/Spaceleap.app
./scripts/test.sh          # runs the tests
```

macOS ties permissions to an app's signature, so without a certificate it asks again after every build. Set `SIGN_ID` to the name
of a code signing certificate to avoid that. A free self-signed one works.

## Contributing

Bug reports and ideas are welcome in [Issues](https://github.com/darshan260802/spaceleap/issues). To change the code, start with
[CONTRIBUTING.md](CONTRIBUTING.md), which explains how the project is laid out.

## Licence

Spaceleap is available under the [MIT licence](LICENSE).

It includes the fonts Figtree and Geist Mono (SIL Open Font License, in `Resources/Fonts`), the CAM++ voice model from 3D-Speaker
(Apache License 2.0), Silero VAD and transcribe.cpp (MIT, all in `Resources/Voice`). The optional speech model is Cohere Transcribe 2
(Apache License 2.0), downloaded from Hugging Face. Spaceleap is not affiliated with Apple, OpenAI, Anthropic or Cohere.
