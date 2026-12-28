# Launch video (2026-12-27)
- Asked for: full launch film with the `brag` skill, 3840x2160 landscape, original electronic and orchestral score. No commercial, library or NCS music; no
  imitation of any composer or piece; check the terms of every tool; never claim generated music is automatically licence-free.
- Lives in `brag-output/`: plan, brief, `audio/` (score.py writes the music, mix.py the voice, effects and mix), `composition/` (Hyperframes), CREDITS.md.
- `brag` runs through the SkillGild CLI (`skillgild session` / `call` / `end`); it isn't connected as an MCP server in Claude Code.
- Second film (2026-12-27, 37 s): scenes about speech at 4-10 s and 10-16 s. The first is kept in `brag-output/v1/`. SkillGild's free monthly allowance ran out, so
  it was made from the project itself. Python packages and the Kokoro files must be fetched again: `uv venv`, numpy scipy soundfile kokoro-onnx, and the
  `model-files-v1.0` release of thewh1teagle/kokoro-onnx.
- User (2026-12-27): describe only capabilities that were checked. Don't imply that any model works, or that hardware other than memory is considered.
- The README shows the film through a GitHub attachment link. Only the user can make one, by dropping `brag-readme.mp4` (under 10 MB) into GitHub's editor.
- Render: `hyperframes render --resolution 4k --fps 60 --quality delivery --crf 14`, then put the poster in frame 0 and lay `mix-voice.wav` or
  `mix-no-voice.wav` under it.
- Don't use MusicGen (non-commercial weights) or the skill's bundled music (no documented licence).
- `composition/face.js` is a port of Face.swift. If the character changes in the app, change it there too.

## Version 2 (2026-12-28), made with the open-motion skill
- Asked for: 95-110 s, 1920x1080, calm, most important features first, voice, effects, a cinematic space world, a bold, heavy score in the spirit of Hans
  Zimmer's space music (made original: instruments of the genre, no borrowed melody). The user reviews it first; then 1.8.0 is committed, pushed and published.
- Lives in `brag-output/launch/`: `voice.json` (script), `audio/score.py`, `films/` (space.js shaders, buddy.js character, whale.js, film.js timeline), `render.sh`, CREDITS.md.
- Order: works in your apps, speak naturally, asks first (black hole), allow everything, draws (whale), only listens to you, shows you how, your own AI, name.
- Chrome isn't installed; render.sh uses Brave. Draft 33 s; look at every cut's middle frames: that found a pointer pressing the wrong button.
- Measure the voice against the ducked music in 300-4000 Hz: aim for 7 dB or more. The name lines were drowned until the score bowed for them.
- Approved 2026-12-28 at full quality ("don't need a smaller copy"): published with 1.8.0. Over GitHub's 100 MB limit, so `landing/assets/film.mp4` is not in git.
  Deploy the site with `vercel deploy --prod --yes --archive=tgz` inside `landing/`; without the archive Vercel refuses files over 100 MB.
- The README shows `docs/images/film.jpg`, which links to the film on the site. The site's character has the app's springs and gestures (js/kit.js).

## Version 3, the trailer (2026-12-28), in `brag-output/trailer/`
- User on version 2: good, but the buttons at the start overlapped, the wavy beam looked poor, the voice wasn't natural enough ("ChatGPT" sounded wrong). Wanted: a
  Marvel-style trailer, 90-100 s, open-motion only (not brag), "dum dum" beats that keep rising, music at the level of Hans Zimmer. Approved ("bro cooked") and put on the website and README the same day.
- Music uses real CC0 recordings in `brag-output/samples` (VSCO 2 CE, VCSL; fetch by git sparse checkout, GitHub's raw server is throttled). File names give the wrong
  octave for most: strings, brass and quiet organ sound 12 higher. 96 BPM in 12/8, bar = 2.5 s; every cut sits on a bar.
- Voice: Qwen3-TTS through mlx-audio (VoiceDesign for a reference, then Base to clone it line by line). Write the name as "Space Leap." Check takes with a transcriber.
- Measure, since nobody can hear it here: drums at least 5 dB above what surrounds them at 45-160 Hz, voice 6 dB clear at 300-4000 Hz, loudness per bar must climb.
- `films/part1.js` + `part2.js` are joined by `join.sh`. `lanes()` in part2 proves no two buttons touch.
- Nimora cut of the same trailer (2026-12-28; its N is one ribbon drawn in a single stroke, up, down the diagonal, up, as the user asked): `films/nimora.html` sets BRAND, `voice-nimora.json`, `FILM=nimora ./render.sh`, `mix.py mix-nimora.wav voice-nimora`. It opens with
  "Nimora Labs presents" and ends with "by Nimora Labs", nimoralabs.com/spaceleap. The own cut must never show Nimora; the Nimora cut never mentions the source or the repository.

## Version 3.1 (2026-12-28): the team's feedback on the own cut. Approved the same day ("looks very good"); published on the website, and Nimora's cut made the same way
- Music, timing and flow stay exactly as they were ("top notch, don't mess up that"). Only content changed: the product is global, so no Gujarati; real problems instead
  of small demos ("not gimmicky, create one note"): booking a flight (15-27 s), hours of research into a ranked sheet (70-75 s, replaces "shows you the way").
- Languages shown must be ones the app can hear: `SpeechTranscriber.supportedLocales` (about 24 languages; NOT Arabic, Russian or Indonesian). Order by total
  speakers: English, Chinese, Hindi, Spanish, French, Bengali, Portuguese, Urdu, German, Japanese, then Korean and Italian.
- The versions before are in `brag-output/trailer/previous/` (both cuts).
- README and website no longer name Gujarati as an example. The app still supports it.
