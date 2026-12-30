# Contributing to Spaceleap

Thank you for helping. Small, focused changes are the easiest to review.

## Reporting a problem

Open an [issue](https://github.com/darshan260802/spaceleap/issues) and include:

- what you said or typed, what happened, and what you expected
- your macOS version, the Spaceleap version and the model you use
- a screenshot if it helps. Check it for private information first, and never post keys.

If you found a security problem, open an issue that only says so, without the details, and we'll arrange a private way to share them.

## Getting started

You need a Mac with Apple silicon, macOS 26 or later, and Apple's Command Line Tools.

```sh
./scripts/build-app.sh     # creates dist/Spaceleap.app
./scripts/test.sh          # runs the tests, in a few seconds once built
```

Xcode is not required. Its macros aren't available without it, so views use `@LocalState` where you would expect `@State`.

## How it is laid out

| Folder | What is in it |
|---|---|
| `Sources/AssistantCore` | Decisions without any interface: the commands, what the model is told, the task loop, risk checks, drawing and speech logic. All of it can be tested. |
| `Sources/Assistant/Desktop` | Reading the screen, and moving the pointer and keyboard |
| `Sources/Assistant/Providers` | Talking to models, signing in, keeping keys |
| `Sources/Assistant/Voice` | The microphone, speech recognition, telling voices apart and speaking replies |
| `Engines/zonos` | The separate program that speaks Indian languages, built by `scripts/build-voices.sh` |
| `Sources/Assistant/UI` | The pill, drawings and Settings |
| `Tests/AssistantCoreTests` | Tests for the core |

A request goes like this: simple ones are answered by a `LocalPlan`. Otherwise `TaskRunner` reads the screen, asks the model, and
carries out its commands one by one as they arrive. `RiskRules` checks every step first.

Speech goes through `SpeechEngine`. Silero (`SpeechDetector`) finds the phrases, and a `PhraseReader` turns each one into words: Apple's
recogniser, or the optional Cohere model, which runs in a second copy of the app (`Transcriber`) so that a fault there can't close it.

## Before you open a pull request

- Run `./scripts/test.sh`, and add a test for what you changed in the core.
- Solve the general case. Avoid lists of phrases or rules for one app or one subject.
- Anything that sends, buys or deletes must ask first. Never weaken those checks to make a task quicker.
- Don't send anything new to the model without mentioning it in the pull request and in the README's Privacy section.
- Keep the interface text short and plain.
