// The opening. Space fills the window with the planet rising in it. Scrolling makes the planet leap into the launcher bar while
// space folds up behind it, because the bar is a small window into the same space. Only the scroll position decides what is shown.
window.Opening = (() => {
  const $ = (s) => document.querySelector(s), space = $("#space"), words = $(".space-words"), root = document.documentElement;
  const clamp = (v) => Math.min(1, Math.max(0, v)), span = (p, a, b) => clamp((p - a) / (b - a)), soft = (t) => t * t * (3 - 2 * t), mix = (a, b, t) => a + (b - a) * t, glide = (t) => 1 - (1 - t) ** 3;
  const live = new Kit.Live(), stars = Face.field(3, 230), gaze = { x: 0 }, runway = $(".runway"); let shown = null, before = 0, rush = 0, done = false; const waiting = [];
  addEventListener("pointermove", (e) => { gaze.x = (e.clientX / innerWidth) * 2 - 1; }, { passive: true });

  function finish(now) { if (now === done) return; done = now; root.classList.toggle("done", now); space.inert = now; if (now) waiting.splice(0).forEach((f) => f()); }

  /// `pill` is where the launcher bar sits.
  function frame(now, pill) {
    const length = runway.offsetHeight; if (!length) return finish(true);
    const goal = clamp(scrollY / (length * 0.94)); shown = shown === null ? goal : shown + (goal - shown) * 0.16; if (Math.abs(goal - shown) < 0.0006) shown = goal;
    const p = shown; if (p === 1) return finish(true); finish(false);
    rush += (Math.min(1, Math.abs(p - before) * 34) - rush) * 0.14; before = p;
    const { g, width: W, height: H } = Kit.fit($("#planet")), small = W <= 820, away = soft(span(p, 0.02, 0.3));
    words.style.opacity = 1 - away; words.style.transform = `translateY(${-away * 12}vh)`;

    const size = small ? H * 0.92 : Math.min(W * 0.95, H * 1.5), from = [W / 2, H * 0.89, size], to = [pill.left + pill.height * 0.51, pill.top + pill.height / 2, pill.height * 0.76], t = soft(span(p, 0.06, 0.97));
    const x = mix(from[0], to[0], t), y = mix(from[1], to[1], t) - Math.sin(t * Math.PI) * H * 0.5, s = from[2] * (to[2] / from[2]) ** soft(span(p, 0.04, 0.9));
    live.look = p < 0.06 ? { x: gaze.x, y: -0.2 } : null; live.set(p < 0.06 ? "idle" : p > 0.9 ? "happy" : "working"); const pose = live.step(now); if (t > 0 && t < 1) pose.stretch *= 1 + 0.1 * Math.sin(t * Math.PI); Face.draw(g, pose, x, y, s);

    // Space folds from the whole window down to the bar's exact shape.
    const fold = soft(span(p, 0.34, 0.98)), full = space.getBoundingClientRect(), inset = [pill.top * fold, (full.width - pill.right) * glide(fold), (full.height - pill.bottom) * fold, pill.left * glide(fold)];
    space.style.clipPath = `inset(${inset.map((v) => `${Math.max(0, v)}px`).join(" ")} round ${mix(0, pill.height / 2, Math.min(1, fold * 4))}px)`;
    const { g: sky } = Kit.fit($("#sky"), 1.5); sky.fillStyle = Face.radial(sky, x, y, 0, Math.max(W, H) * 0.95, [[0, "rgba(237,171,51,.13)"], [1, "rgba(237,171,51,0)"]]); sky.fillRect(0, 0, W, H); Face.stars(sky, stars, W, H, p * 2600 + now * 6, 9 + rush * 520, 1.3);
  }
  return { frame, get done() { return done; }, after: (f) => (done ? f() : waiting.push(f)) };
})();
