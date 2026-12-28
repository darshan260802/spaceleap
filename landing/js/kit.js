// Runs the character in real time. face.js holds the drawing; this holds the moment-to-moment behaviour.
(() => {
  const TAU = Math.PI * 2, { rest, moods, EASED, skySpeed, leap } = Face;
  const still = matchMedia("(prefers-reduced-motion: reduce)").matches;

  /// How quickly each part answers, in seconds, and how firmly it settles. The same springs as in the app's FaceAnimator.swift.
  const springs = { eyeOpen: [0.16, 0.9], eyeSize: [0.24, 0.6], eyeArch: [0.22, 0.8], lookX: [0.2, 0.78], lookY: [0.2, 0.78], tilt: [0.42, 0.52], drop: [0.36, 0.6], scale: [0.34, 0.5], moonSpeed: [0.7, 1], moonReach: [0.5, 0.6], smile: [0.28, 0.7], glow: [0.4, 1], curious: [0.3, 0.6], blush: [0.5, 1] };
  const lengths = { nod: 0.5, giggle: 0.9, startle: 0.45, dizzy: 2.4 };
  /// Small movements laid over whatever it is doing. `p` runs from 0 to 1.
  function gesture(kind, p, pose) {
    const fade = 1 - p, arc = Math.sin(p * Math.PI);
    if (kind === "nod") { pose.lookY += 0.7 * Math.sin(p * TAU) * fade + 0.3 * arc; pose.drop += 0.03 * Math.sin(p * TAU); }
    if (kind === "giggle") { pose.tilt += 9 * Math.sin(p * TAU * 3) * fade; pose.stretch *= 1 + 0.05 * Math.sin(p * TAU * 4) * fade; pose.eyeArch = Math.max(pose.eyeArch, Math.min(1, arc * 3)); pose.smile = Math.max(pose.smile, Math.min(1, arc * 2)); pose.blush = Math.max(pose.blush, arc); }
    if (kind === "startle") { pose.stretch *= 1 + 0.13 * Math.exp(-p * 5) * Math.cos(p * 9); pose.eyeSize *= 1 + 0.16 * arc; pose.drop -= 0.05 * arc; }
    if (kind === "dizzy") { pose.lookX = Math.cos(p * TAU * 3) * 0.9 * arc; pose.lookY = Math.sin(p * TAU * 3) * 0.7 * arc; pose.tilt += 14 * Math.sin(p * TAU * 2) * fade; }
  }
  const pointer = { x: 0, y: 0, at: -9 };
  addEventListener("pointermove", (e) => { pointer.x = e.clientX; pointer.y = e.clientY; pointer.at = performance.now() / 1000; }, { passive: true });

  class Live {
    constructor() { Object.assign(this, { pose: { ...rest }, mood: "idle", level: 0, look: null, closed: 0, since: 0, last: 0, leapAt: -9, blinkAt: 2, speed: 9, distance: 0, glance: { x: 0, y: 0, until: 1.2 }, speeds: {}, acts: [], pokes: [] }); }
    set(mood) { if (mood === this.mood) return; if (mood === "asking") this.act("startle"); if (this.mood === "listening") this.act("nod"); this.mood = mood; this.since = this.last; }
    act(kind) { this.acts.push([kind, this.last]); }
    /// Once is a tickle. Four times in a row makes it dizzy.
    poke() { this.pokes = [...this.pokes.filter((at) => at > this.last - 3), this.last]; if (this.pokes.length > 3) { this.pokes = []; this.act("dizzy"); } else this.act("giggle"); }
    /// Follows the visitor's pointer for a while after it moved. `box` is where the character is on the page.
    watch(box) { const dx = pointer.x - box.x, dy = pointer.y - box.y, far = Math.hypot(dx, dy) || 1, pull = Math.min(1, far / 160); this.drawn = this.last - pointer.at < 2.2 ? { x: (dx / far) * pull, y: (dy / far) * pull } : null; }
    leap() { this.leapAt = this.last; }
    /// `now` is in seconds. `look` pins the gaze to {x, y} from -1 to 1.
    step(now) {
      const dt = Math.min(0.05, Math.max(0, now - this.last)); this.last = now;
      const { pose, mood } = this, target = { ...rest, ...moods[mood] }, age = now - this.since, loud = mood === "listening" ? this.level : 0;
      if (!still) {
        const breath = Math.sin(now * 1.9); target.scale += breath * 0.012; target.drop += breath * 0.008;
        if (this.drawn && !this.look && mood !== "working" && mood !== "thinking") { target.lookX += this.drawn.x * 0.9; target.lookY += this.drawn.y * 0.9; target.tilt += this.drawn.x * 4; }
        else if (mood === "idle" && !this.look) {
          if (now > this.glance.until) { const away = Math.random() < 0.4; this.glance = { x: away ? Math.random() * 1.2 - 0.6 : 0, y: away ? Math.random() * 0.6 - 0.3 : 0, until: now + 1.2 + Math.random() * 2.3 }; }
          target.lookX += this.glance.x; target.lookY += this.glance.y;
        }
        if (mood === "listening") { target.scale += loud * 0.09; target.eyeSize += loud * 0.16; target.glow += loud * 0.6; }
        if (mood === "thinking") { target.lookX = Math.cos(pose.moonAngle) * 0.85; target.lookY = -0.35 + Math.sin(pose.moonAngle) * 0.4; }
        if (mood === "working") target.lookX = Math.sin(now * 2.1) * 0.55;
        if (mood === "asking") target.tilt += Math.sin(now * 1.8) * 2.5;
        if (mood === "happy") target.drop -= Math.abs(Math.sin(age * 7)) * 0.07 * Math.max(0, 1 - age / 1.2);
      }
      if (this.look) { target.lookX = this.look.x; target.lookY = this.look.y; }
      // Small steps keep the springs steady when a frame comes late.
      for (let left = dt; left > 0; left -= 1 / 120) { const slice = Math.min(left, 1 / 120); for (const key of EASED) { const [answer, firm] = springs[key], w = TAU / answer, v = (this.speeds[key] ?? 0) + (w * w * (target[key] - pose[key]) - 2 * w * firm * (this.speeds[key] ?? 0)) * slice; this.speeds[key] = v; pose[key] += v * slice; } }
      if (!still) pose.moonAngle = (pose.moonAngle + dt * pose.moonSpeed * TAU) % TAU;
      this.speed += ((still ? 0 : skySpeed[mood]) - this.speed) * (1 - Math.exp(-dt * 3.5)); this.distance += this.speed * dt;
      const shown = { ...pose };
      if (!still && now - this.leapAt < 0.62) leap((now - this.leapAt) / 0.62, shown);
      this.acts = this.acts.filter(([kind, at]) => now - at < lengths[kind]);
      if (!still) for (const [kind, at] of this.acts) gesture(kind, (now - at) / lengths[kind], shown);
      if (now > this.blinkAt + 0.16) this.blinkAt = now + 1.8 + Math.random() * 3.4;
      if (!still && now > this.blinkAt) shown.eyeOpen *= Math.abs(1 - (now - this.blinkAt) / 0.08);
      shown.eyeOpen *= 1 - this.closed;
      return shown;
    }
  }

  /// Sizes a canvas to its box and returns its context in CSS pixels.
  function fit(canvas, limit = 2) {
    const box = canvas.getBoundingClientRect(), ratio = Math.min(limit, devicePixelRatio || 1), w = Math.round(canvas.offsetWidth * ratio), h = Math.round(canvas.offsetHeight * ratio);
    if (canvas.width !== w || canvas.height !== h) { canvas.width = w; canvas.height = h; }
    const g = canvas.getContext("2d"); g.setTransform(ratio, 0, 0, ratio, 0, 0); g.clearRect(0, 0, canvas.offsetWidth, canvas.offsetHeight);
    return { g, width: canvas.offsetWidth, height: canvas.offsetHeight, box };
  }

  const icons = {
    keys: '<svg viewBox="0 0 24 24"><rect x="2.5" y="6" width="19" height="12" rx="2.5"/><path d="M6 9.700h.01M9 9.700h.01M12 9.700h.01M15 9.700h.01M18 9.700h.01M6 12.200h.01M9 12.200h.01M12 12.200h.01M15 12.200h.01M18 12.200h.01M8.500 14.900h7"/></svg>',
    close: '<svg viewBox="0 0 24 24"><path d="M7 7l10 10M17 7L7 17"/></svg>',
  };

  /// The app's launcher: one line with a face, a message and round buttons.
  class Pill {
    constructor(root, { face = true, typed = null, stopped = null } = {}) {
      this.live = new Live(); this.showFace = face; this.stars = Face.field(11, 60); this.root = root; root.classList.add("pill");
      root.innerHTML = `<canvas></canvas><div class="says" aria-live="polite"><b></b><small></small></div><form hidden><input aria-label="Type a request" autocomplete="off" placeholder="Where to?"></form>
        <div class="choice" hidden><button type="button" data-no>Don’t Allow</button><button type="button" class="main" data-yes>Allow</button></div>
        ${typed ? `<button type="button" class="round" data-keys aria-label="Type a request">${icons.keys}</button>` : ""}<span class="round mic" aria-hidden="true"><i></i><i></i><i></i><i></i><i></i></span>${stopped ? `<button type="button" class="round" data-stop aria-label="Stop" hidden><u></u></button>` : ""}`;
      const $ = (s) => root.querySelector(s);
      this.canvas = $("canvas"); this.line = $("b"); this.sub = $("small"); this.form = $("form"); this.input = $("input"); this.choice = $(".choice"); this.bars = [...root.querySelectorAll(".mic i")]; this.stop = $("[data-stop]");
      this.stop?.addEventListener("click", stopped);
      if (face) this.canvas.addEventListener("click", (e) => { if (e.offsetX < this.canvas.offsetHeight) this.live.poke(); });
      $("[data-yes]").addEventListener("click", () => this.answer?.(true)); $("[data-no]").addEventListener("click", () => this.answer?.(false));
      if (typed) {
        $("[data-keys]").addEventListener("click", () => this.typing(this.form.hidden));
        this.form.addEventListener("submit", (e) => { e.preventDefault(); const text = this.input.value.trim(); if (text) { this.input.value = ""; this.typing(false); typed(text); } });
        this.input.addEventListener("keydown", (e) => { if (e.key === "Escape") this.typing(false); });
      }
    }
    typing(on) { this.form.hidden = !on; root(this, "is-typing", on); if (on) this.input.focus(); }
    say(text, sub = "", mood = "idle") { if (this.line.textContent !== text) this.line.textContent = text; if (this.sub.textContent !== sub) this.sub.textContent = sub; this.live.set(mood); if (this.stop) this.stop.hidden = mood !== "working" && mood !== "listening"; }
    /// Resolves to true or false when the visitor answers.
    ask(text) { this.say(text, "", "asking"); this.choice.hidden = false; root(this, "is-asking", true); return new Promise((done) => { this.answer = (yes) => { this.settle(); done(yes); }; }); }
    settle() { this.choice.hidden = true; root(this, "is-asking", false); this.answer = null; }
    frame(now) {
      this.live.level = 0.35 + 0.35 * Math.sin(now * 9) * Math.sin(now * 5.3);
      const { g, width, height, box } = fit(this.canvas); this.live.watch({ x: box.left + height / 2, y: box.top + height / 2 }); const pose = this.live.step(now);
      const night = g.createLinearGradient(0, 0, width, height); night.addColorStop(0, "#1d1d1d"); night.addColorStop(0.5, "#0d0d0d"); night.addColorStop(1, "#050505"); g.fillStyle = night; g.fillRect(0, 0, width, height);
      g.fillStyle = Face.radial(g, height * 0.5, height / 2, 0, height * 2, [[0, `rgba(242,85,31,${0.2 * pose.glow + 0.08})`], [1, "rgba(242,85,31,0)"]]); g.fillRect(0, 0, width, height);
      Face.stars(g, this.stars, width, height, this.live.distance, this.live.speed, 1);
      if (this.showFace) Face.draw(g, pose, height * 0.51, height / 2, height * 0.76);
      this.bars.forEach((bar, i) => { const on = this.live.mood === "listening"; bar.style.height = `${on ? 6 + 12 * Math.abs(Math.sin(now * 7 + i * 1.3)) : [8, 13, 18, 13, 8][i]}px`; });
      return pose;
    }
  }
  const root = (pill, name, on) => pill.root.classList.toggle(name, on);

  const notes = `<header><b></b><b></b><b></b><span>Notes</span><button type="button" class="compose"><svg viewBox="0 0 24 24"><path d="M12 5H6a2 2 0 0 0-2 2v11a2 2 0 0 0 2 2h11a2 2 0 0 0 2-2v-6"/><path d="M10 14l.6-2.8L18.400 3.400a1.500 1.500 0 0 1 2.200 2.200L12.800 13.400z"/></svg>New Note</button></header>
    <div class="split"><aside><div class="row fresh"><strong>New Note</strong><em>No additional text</em></div><div class="others"><div class="row"><strong>Reading list</strong><em>Four books for January</em></div><div class="row"><strong>Garden</strong><em>Move the lemon tree</em></div><div class="row"><strong>Trip ideas</strong><em>Somewhere with stars</em></div></div></aside>
    <article><div class="old"><h4>Reading list</h4><p>Four books for January</p></div><div class="new"><h4></h4><p></p><p></p></div></article></div>`;
  const mail = `<header><b></b><b></b><b></b><span>New Message</span><button type="button" class="send">Send</button></header><div class="field"><em>To</em>Maya</div><div class="field"><em>Subject</em>Dinner on Friday</div><div class="letter"><p>Hi Maya,</p><p>I’ll be there at seven. I’m bringing dessert.</p></div>`;
  /// Fills the note with the first `count` characters of the task.
  function write(win, count) {
    const lines = ["Groceries", "Milk", "Eggs"], slots = [win.querySelector(".new h4"), ...win.querySelectorAll(".new p")]; let left = count;
    lines.forEach((line, i) => { const text = line.slice(0, Math.max(0, left)); if (slots[i].textContent !== text) slots[i].textContent = text; slots[i].classList.toggle("caret", left >= 0 && left <= line.length && count > 0 && left > (i ? 0 : -1)); left -= line.length; });
    const title = lines[0].slice(0, Math.max(0, count)) || "New Note", name = win.querySelector(".fresh strong"); if (name.textContent !== title) name.textContent = title;
  }

  const flowers = [[23, 288], [58, 312], [93, 288], [128, 312], [163, 288], [198, 312], [232, 288], [371, 288], [406, 312], [441, 288], [476, 312], [511, 288], [546, 312]].map(([x, y]) => `<g fill="none"><path d="M${x} ${y + 5}v8" stroke="#166534" stroke-width="2.500"/><circle cx="${x}" cy="${y}" r="5" stroke="#eab308" stroke-width="2.500"/></g>`).join("");
  const house = `<svg class="house" viewBox="0 0 580 348" role="img" aria-label="A house with a garden"><defs><clipPath id="frame"><rect width="580" height="348" rx="10"/></clipPath></defs><g clip-path="url(#frame)">
    <rect class="p" width="580" height="348" fill="#bfe6ff"/><g class="p"><rect y="243" width="580" height="105" fill="#4ade80"/><path d="M273 243h35l23 105h-81z" fill="#e8d2ae"/></g><circle class="p" cx="87" cy="63" r="29" fill="#fde047"/>
    <g class="p" fill="#fff"><ellipse cx="185" cy="49" rx="35" ry="15"/><ellipse cx="371" cy="34" rx="26" ry="11.500"/></g><rect class="p" x="325" y="69" width="21" height="50" fill="#9a3412"/>
    <rect class="p" x="197" y="141" width="186" height="102" fill="#fef3c7" stroke="#92400e" stroke-width="2.500"/><path class="p roof" d="M182 141L290 63l108 78z" stroke-width="2.500" stroke-linejoin="round"/>
    <g class="p" stroke="#92400e" stroke-width="2.500" fill="#7dd3fc"><path d="M220 167h41v35h-41zM240.500 167v35M220 184.500h41"/><path d="M319 167h41v35h-41zM339.500 167v35M319 184.500h41"/></g>
    <g class="p"><rect x="276" y="181" width="28" height="61" fill="#7c2d12" stroke="#431407" stroke-width="2"/><circle cx="298" cy="213" r="2.500" fill="#fbbf24"/></g><g class="p"><rect x="476" y="190" width="15" height="53" fill="#8b5a2b"/><circle cx="484" cy="156" r="40.500" fill="#16a34a"/></g>
    <g class="p" fill="#15803d"><circle cx="151" cy="240" r="15"/><circle cx="180" cy="237" r="19"/><circle cx="401" cy="237" r="19"/><circle cx="433" cy="240" r="15"/></g><g class="p">${flowers}</g></g></svg>`;
  const arrow = '<svg class="pointer" viewBox="0 0 28 40" aria-hidden="true"><path d="M3 2v29l7-6.500 4.800 11.200 5-2.200-4.700-10.800H25z" fill="#0b0b0b" stroke="#fff" stroke-width="2.200" stroke-linejoin="round"/></svg>';

  window.Kit = { Live, Pill, fit, still, notes, mail, write, house, pointer: arrow, loop: (fn) => { const tick = (ms) => { fn(ms / 1000); requestAnimationFrame(tick); }; requestAnimationFrame(tick); }, release: "https://github.com/darshan260802/spaceleap/releases/latest" };
})();
