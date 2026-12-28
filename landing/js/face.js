// The app's own character and sky, ported from Sources/Assistant/UI/Face.swift with the same proportions, colours and easing.
// The simulation runs once from a fixed seed, so any moment can be drawn on its own and always looks the same.
(() => {
  const TAU = Math.PI * 2, RING = (-22 * Math.PI) / 180;
  const INK = "23,8,3", BODY = "242,85,31", SHADE = "140,42,12";

  const rest = { eyeOpen: 1, eyeSize: 1, eyeArch: 0, lookX: 0, lookY: 0, tilt: 0, drop: 0, scale: 1, stretch: 1, moonSpeed: 0.08, moonReach: 1, smile: 0, glow: 0.3, curious: 0, blush: 0, moonAngle: 0.6 };
  const moods = {
    idle: { smile: 0.35 },
    listening: { eyeSize: 1.16, glow: 0.5, moonSpeed: 0.14, lookY: -0.1, smile: 0.2 },
    thinking: { moonSpeed: 0.85, eyeOpen: 0.9, tilt: -4, glow: 0.45 },
    working: { moonSpeed: 0.45, eyeOpen: 0.62, eyeSize: 1.05, smile: 0.15, glow: 0.4 },
    asking: { tilt: 11, curious: 0.2, lookX: 0.2, lookY: -0.25, moonSpeed: 0.05, glow: 0.5 },
    happy: { eyeArch: 1, smile: 1, moonSpeed: 0.7, glow: 0.75, scale: 1.05, blush: 0.8 },
  };
  const EASED = ["eyeOpen", "eyeSize", "eyeArch", "lookX", "lookY", "tilt", "drop", "scale", "moonSpeed", "moonReach", "smile", "glow", "curious", "blush"];
  const skySpeed = { idle: 9, listening: 9, thinking: 120, working: 420, asking: 9, happy: 60 };

  const seeded = (seed) => () => { seed = (seed + 0x6d2b79f5) | 0; let t = Math.imul(seed ^ (seed >>> 15), 1 | seed); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; };

  // Crouch, spring up, land softly. `time` runs from 0 to 1.
  function leap(time, pose) {
    if (time < 0.2) { const c = Math.sin(((time / 0.2) * Math.PI) / 2); pose.stretch *= 1 - 0.16 * c; pose.drop += 0.035 * c; }
    else if (time < 0.78) {
      const f = (time - 0.2) / 0.58, up = Math.sin(f * Math.PI);
      pose.drop -= 0.13 * up - 0.035 * (1 - f); pose.stretch *= 1 + 0.13 * Math.cos((f * Math.PI) / 2); pose.glow += 0.35 * up; pose.lookY -= 0.5 * up;
    } else if (time < 1) pose.stretch *= 1 - 0.1 * Math.sin(((time - 0.78) / 0.22) * Math.PI);
  }

  /// Returns a pose and a star distance for every frame.
  function perform({ duration, fps, changes, leaps, blinks, level }) {
    const random = seeded(7), frames = [], pose = { ...rest }, dt = 1 / fps;
    let glance = { x: 0, y: 0, until: 1.2 }, speed = 9, distance = 0;
    for (let i = 0; i <= Math.ceil(duration * fps); i++) {
      const now = i / fps, change = changes.filter((c) => c[0] <= now + 1e-6).at(-1), mood = change[1], age = now - change[0];
      const target = { ...rest, ...moods[mood] }, loud = mood === "listening" ? level(now) : 0;
      if (mood === "idle") {
        if (now > glance.until) { const away = random() < 0.4; glance = { x: away ? random() * 1.2 - 0.6 : 0, y: away ? random() * 0.6 - 0.3 : 0, until: now + 1.2 + random() * 2.3 }; }
        target.lookX += glance.x; target.lookY += glance.y; target.drop += Math.sin(now * 1.5) * 0.012;
      } else if (mood === "listening") { target.scale += loud * 0.09; target.eyeSize += loud * 0.16; target.glow += loud * 0.6; target.moonReach += loud * 0.08; }
      else if (mood === "thinking") { target.lookX = Math.cos(pose.moonAngle) * 0.85; target.lookY = -0.35 + Math.sin(pose.moonAngle) * 0.4; }
      else if (mood === "working") target.lookX = Math.sin(now * 2.1) * 0.55;
      else if (mood === "asking") target.tilt += Math.sin(now * 1.8) * 2.5;
      else if (mood === "happy") target.drop -= Math.abs(Math.sin(age * 7)) * 0.07 * Math.max(0, 1 - age / 1.2);
      const ease = 1 - Math.exp(-dt * 11);
      for (const key of EASED) pose[key] += (target[key] - pose[key]) * ease;
      pose.moonAngle = (pose.moonAngle + dt * pose.moonSpeed * TAU) % TAU;
      speed += (skySpeed[mood] - speed) * (1 - Math.exp(-dt * 3.5)); distance += speed * dt;
      const shown = { ...pose, mood, loud, speed, distance };
      for (const start of leaps) if (now >= start && now < start + 0.62) leap((now - start) / 0.62, shown);
      for (const start of blinks) if (now > start && now < start + 0.16) shown.eyeOpen *= Math.abs(1 - (now - start) / 0.08);
      frames.push(shown);
    }
    return frames;
  }

  const disc = (g, x, y, r) => { g.beginPath(); g.arc(x, y, Math.max(0, r), 0, TAU); };
  function radial(g, x, y, from, to, stops) { const s = g.createRadialGradient(x, y, from, x, y, to); for (const [at, colour] of stops) s.addColorStop(at, colour); return s; }

  function orbit(g, pose, x, y, size, front) {
    const wide = size * 0.435 * pose.moonReach, tall = size * 0.27;
    const point = (a) => { const u = Math.cos(a) * wide, v = Math.sin(a) * tall; return [x + u * Math.cos(RING) - v * Math.sin(RING), y + u * Math.sin(RING) + v * Math.cos(RING)]; };
    // The trail is one stroke with a gradient that turns with the orbit, so it stays smooth at any size.
    const length = Math.min(2.4, 0.5 + pose.moonSpeed * 2.4), head = Math.atan2(Math.sin(pose.moonAngle) * tall, Math.cos(pose.moonAngle) * wide);
    g.save(); g.translate(x, y); g.rotate(RING);
    g.beginPath(); g.rect(-size, front ? 0 : -size, size * 2, size); g.clip();
    const trail = g.createConicGradient(head, 0, 0);
    trail.addColorStop(0, "rgba(235,235,235,0)");
    for (let i = 24; i >= 0; i--) {
      const at = pose.moonAngle - (length * i) / 24, turn = (((head - Math.atan2(Math.sin(at) * tall, Math.cos(at) * wide)) % TAU) + TAU) % TAU;
      trail.addColorStop(i === 0 ? 1 : 1 - turn / TAU, `rgba(235,235,235,${0.7 * (1 - i / 24)})`);
    }
    g.strokeStyle = trail; g.lineWidth = size * 0.032; g.lineCap = "butt"; g.beginPath(); g.ellipse(0, 0, wide, tall, 0, pose.moonAngle - length, pose.moonAngle); g.stroke(); g.restore();
    if (Math.sin(pose.moonAngle) >= 0 !== front) return;
    const near = size * (0.055 + 0.012 * Math.sin(pose.moonAngle)), [mx, my] = point(pose.moonAngle);
    g.fillStyle = radial(g, mx - near * 0.4, my - near * 0.4, 0, near * 2.1, [[0, "#fff"], [0.5, "rgb(235,235,235)"], [1, "rgb(128,128,128)"]]); disc(g, mx, my, near); g.fill();
  }

  function world(g, r) {
    const lx = -r * 0.42, ly = -r * 0.48;
    g.fillStyle = radial(g, lx, ly, 0, r * 1.72, [[0, "rgb(255,205,179)"], [0.42, `rgb(${BODY})`], [0.78, `rgb(${SHADE})`], [1, "rgb(43,13,6)"]]); disc(g, 0, 0, r); g.fill();
    g.save(); disc(g, 0, 0, r); g.clip();
    for (const [height, width, strength] of [[-0.62, 0.16, 0.2], [-0.3, 0.07, 0.14], [0.3, 0.2, 0.2], [0.68, 0.12, 0.24]]) {
      const p = (x, y) => [r * (x * Math.cos(RING) - y * Math.sin(RING)), r * (x * Math.sin(RING) + y * Math.cos(RING))];
      g.strokeStyle = `rgba(${SHADE},${strength})`; g.lineWidth = r * width; g.beginPath(); g.moveTo(...p(-1.1, height - 0.06)); g.quadraticCurveTo(...p(0, height + 0.24), ...p(1.1, height - 0.06)); g.stroke();
    }
    // A soft highlight, drawn as a gradient because it matches the app's blurred ellipse and is quick at 4K.
    g.translate(-r * 0.4, -r * 0.64); g.scale(1, 0.58);
    g.fillStyle = radial(g, 0, 0, 0, r * 0.52, [[0, "rgba(255,255,255,.42)"], [0.45, "rgba(255,255,255,.3)"], [1, "rgba(255,255,255,0)"]]); disc(g, 0, 0, r * 0.52); g.fill(); g.restore();
    const edge = g.createLinearGradient(lx, ly, r * 0.75, r * 0.75); edge.addColorStop(0, "rgba(255,205,179,0)"); edge.addColorStop(1, "rgba(255,205,179,.4)");
    g.strokeStyle = edge; g.lineWidth = r * 0.04; disc(g, 0, 0, r * 0.98); g.stroke();
  }

  function features(g, pose, r) {
    const sx = pose.lookX * r * 0.2, sy = pose.lookY * r * 0.2, arch = Math.min(1, Math.abs(pose.eyeArch));
    g.lineCap = "round";
    for (const side of [-1, 1]) {
      const growth = pose.eyeSize * (1 + side * pose.curious), w = r * 0.27 * growth, x = side * r * 0.37 + sx, y = -r * 0.04 + sy;
      // One shape at a time: the eye closes, then opens again as a smile, so the two are never seen together.
      if (arch < 0.5) {
        const open = pose.eyeOpen * (1 - arch * 2), tall = Math.max(r * 0.07, r * 0.56 * growth * open);
        g.fillStyle = `rgb(${INK})`; g.beginPath(); g.roundRect(x - w / 2, y - tall / 2, w, tall, Math.min(w, tall) / 2); g.fill();
        if (open > 0.5) { g.fillStyle = "rgba(255,255,255,.9)"; disc(g, x - w * 0.14, y - tall * 0.24, w * 0.17); g.fill(); }
      } else {
        const half = r * 0.21, rise = r * 0.26 * (arch - 0.5) * 2;
        g.strokeStyle = `rgb(${INK})`; g.lineWidth = r * 0.15; g.beginPath(); g.moveTo(x - half, y + rise * 0.35); g.quadraticCurveTo(x, y - rise * 1.3, x + half, y + rise * 0.35); g.stroke();
      }
    }
    if (pose.blush > 0.02) for (const side of [-1, 1]) { const bx = side * r * 0.6 + pose.lookX * r * 0.12, by = r * 0.28; g.fillStyle = radial(g, bx, by, 0, r * 0.2, [[0, `rgba(255,205,179,${0.75 * Math.min(1, pose.blush)})`], [1, "rgba(255,205,179,0)"]]); disc(g, bx, by, r * 0.2); g.fill(); }
    const strength = Math.min(1, Math.abs(pose.smile) * 1.6);
    if (strength <= 0.05) return;
    const x = pose.lookX * r * 0.12, y = r * 0.46 + pose.lookY * r * 0.08, half = r * (0.12 + 0.1 * Math.abs(pose.smile));
    g.strokeStyle = `rgba(${INK},${strength})`; g.lineWidth = r * 0.095; g.beginPath(); g.moveTo(x - half, y); g.quadraticCurveTo(x, y + r * 0.26 * pose.smile, x + half, y); g.stroke();
  }

  function draw(g, pose, cx, cy, size) {
    const x = cx, y = cy + size * pose.drop, r = size * 0.325 * pose.scale;
    g.fillStyle = radial(g, x, y, r * 0.8, r * 1.5, [[0, `rgba(${BODY},${0.75 * Math.min(1, pose.glow)})`], [1, `rgba(${BODY},0)`]]); disc(g, x, y, r * 1.5); g.fill();
    orbit(g, pose, x, y, size, false);
    g.save(); g.translate(x, y); g.scale(1 / Math.sqrt(pose.stretch), pose.stretch); world(g, r); g.rotate((pose.tilt * Math.PI) / 180); features(g, pose, r); g.restore();
    orbit(g, pose, x, y, size, true);
  }

  const field = (seed, count) => { const random = seeded(seed); return Array.from({ length: count }, () => ({ x: random(), y: random(), depth: 0.25 + 0.75 * random() * random() })); };

  /// Stars rest as dots and stretch into streaks with speed. `unit` scales the app's points to this canvas; `calm` is a box to keep clear.
  function stars(g, list, width, height, distance, speed, unit, calm = null) {
    g.lineCap = "round";
    const span = width + 60 * unit;
    for (const s of list) {
      const left = ((((s.x * span - distance * s.depth * unit) % span) + span) % span) - 30 * unit, y = s.y * height, size = (0.6 + s.depth * 1.1) * unit;
      const trail = Math.min(46, speed * s.depth * 0.075) * unit, alpha = (0.2 + s.depth * 0.55) * (trail < 1.5 * unit ? 1 : 0.45);
      // Resting stars stay out of the words, where a dot would read as punctuation.
      if (calm && trail < 8 * unit && left > calm[0] && left < calm[2] && y > calm[1] && y < calm[3]) continue;
      if (trail < 1.5 * unit) { g.fillStyle = `rgba(255,255,255,${alpha})`; disc(g, left + size / 2, y, size / 2); g.fill(); }
      else {
        const line = g.createLinearGradient(left, y, left + trail, y); line.addColorStop(0, `rgba(255,255,255,${alpha})`); line.addColorStop(1, "rgba(255,255,255,0)");
        g.strokeStyle = line; g.lineWidth = size; g.beginPath(); g.moveTo(left, y); g.lineTo(left + trail, y); g.stroke();
      }
    }
  }

  window.Face = { perform, draw, field, stars, radial, rest, moods, EASED, skySpeed, leap, features, world };
})();
