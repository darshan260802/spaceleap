# Launch video (2026-12-27)
- Asked for: full launch film with the `brag` skill, 3840x2160 landscape, original electronic and orchestral score. No commercial, library or NCS music; no
  imitation of any composer or piece; check the terms of every tool; never claim generated music is automatically licence-free.
- Lives in `brag-output/`: plan, brief, `audio/` (score.py writes the music, mix.py the voice, effects and mix), `composition/` (Hyperframes), CREDITS.md.
- `brag` runs through the SkillGild CLI (`skillgild session` / `call` / `end`); it isn't connected as an MCP server in Claude Code.
- Render: `hyperframes render --resolution 4k --fps 60 --quality delivery --crf 14`, then put the poster in frame 0 and lay `mix-voice.wav` or
  `mix-no-voice.wav` under it.
- Don't use MusicGen (non-commercial weights) or the skill's bundled music (no documented licence).
- `composition/face.js` is a port of Face.swift. If the character changes in the app, change it there too.
