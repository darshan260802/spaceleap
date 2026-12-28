# Landing page notes
Asked for on 2026-12-27. All landing page files, including this memory, stay in `landing/`.

## Requirements
- A product page with everything: what Spaceleap does, how it looks, tips, how to use it, install, models, speech, privacy, safety, FAQ.
- Must cover: another speech model instead of Apple's, the ChatGPT plan, OpenAI- and Anthropic-compatible providers such as Amazon Bedrock, and 9router.
- Must not look like an AI-generated site. Smooth, animated, polished.
- Brand rules carry over: black, white and silver; orange (#F2551F, since 1.7.0) belongs to the character. Claim only what was checked.

## Decisions
- Three designs were shown. "Face to face" was rejected. "Option A" was taken to mean the first option offered: One leap's opening, then Ask this page.
- `designs/` keeps the two prototypes. They aren't part of the site.

## Files
- `index.html` (all words), `css/kit.css` (bar, windows, pointer), `css/page.css`, `js/face.js` (character, a copy of the film's), `js/kit.js` (real-time
  character, bar, windows), `js/opening.js` (the leap and fold), `js/page.js` (requests, tabs, copy buttons). No build step or outside requests.
- To teach the bar a request, add a line to `tasks` in `js/page.js`. The first match wins.

## Hosting
Address: https://spaceleap.darshanpatel.app/ (also spaceleap.vercel.app). Vercel, deployed from this folder with the command line (`vercel deploy --prod` inside `landing/`). `.vercelignore` keeps these notes and `designs/` off the site.

## The film
`assets/film.mp4` is the full 1080p60 launch film (115 MB, asked for at full quality on 2026-12-28). GitHub refuses files over 100 MB, so it isn't in git: it is a copy of
`brag-output/trailer/spaceleap-trailer.mp4` and must be there before deploying. It loads only when someone presses play.

## On each release
Nothing. `js/release.js` links to GitHub's permanent address for the newest `Spaceleap.dmg` and fills in the version, size and checksum. So every release
needs a file with exactly that name (scripts/make-dmg.sh makes it).

## Checked 2026-12-27
- Bedrock's `bedrock-mantle` addresses and `x-api-key` header (AWS docs), 9router's address and combos (its README), OpenRouter's, Gemini's and Ollama's addresses.
- The user has tried 9router and many other providers with the app (told on 2026-12-27).
- Chromium and WebKit, 390 to 1440 wide. Not a real iPhone.
- `assets/preview.png` (1200 by 630) is the picture shown when the link is shared.
