// Spaceleap runs this page. A request is matched here, in the browser, and nothing typed is sent anywhere.
const $ = (s, r = document) => r.querySelector(s), $$ = (s, r = document) => [...r.querySelectorAll(s)], ink = $("#ink"), offers = $("#offers");
$("#notes").innerHTML = Kit.notes; $("#mail").innerHTML = Kit.mail; document.body.insertAdjacentHTML("beforeend", Kit.pointer);

// MARK: The launcher bar and pointer

const arrow = $(".pointer"), at = { x: innerWidth * 0.62, y: innerHeight * 0.8 }, limit = (v) => Math.max(-1, Math.min(1, v));
let run = 0, heard = "", isFirst = false, inkY = 0;
class Stopped extends Error {}
const pill = new Kit.Pill($("#pill"), { typed: (text) => hear(text), stopped: () => stop() }), faces = $$("#moods canvas").map((canvas) => { const live = new Kit.Live(); live.mood = canvas.dataset.mood; live.level = 0.4; return { canvas, live }; }), dusk = { canvas: $("#dusk"), live: new Kit.Live(), stars: Face.field(9, 90) };
const seen = new Set(), watcher = new IntersectionObserver((list) => list.forEach((e) => (e.isIntersecting ? seen.add(e.target) : seen.delete(e.target)))); [$("#moods"), dusk.canvas].forEach((el) => watcher.observe(el));

Kit.loop((now) => {
  const box = pill.root.getBoundingClientRect(); Opening.frame(now, box); if (!Opening.done && scrollY < 40) return;
  pill.live.look = arrow.style.opacity === "1" ? { x: limit((at.x - box.left) / 420), y: limit((at.y - box.top) / 420) } : null; pill.frame(now); arrow.style.transform = `translate(${at.x}px, ${at.y}px)`;
  if (seen.has($("#moods"))) for (const { canvas, live } of faces) { const { g, width, box } = Kit.fit(canvas); live.watch({ x: box.left + box.width / 2, y: box.top + box.height / 2 }); Face.draw(g, live.step(now), width / 2, width / 2, width * 0.92); }
  if (seen.has(dusk.canvas)) { const { g, width: w, height: h } = Kit.fit(dusk.canvas); Face.stars(g, dusk.stars, w, h, now * 9, 9, 1.2); Face.draw(g, dusk.live.step(now), w / 2, h / 2, h * 0.96); }
});

const idle = () => { pill.say("Where to?"); offers.classList.remove("busy"); };
function stop(text = "Stopped.") { run++; pill.answer?.(false); pill.settle(); arrow.style.opacity = 0; pill.say(text); offers.classList.remove("busy"); }
const wait = (ms, id) => new Promise((ok, no) => setTimeout(() => (id === run ? ok() : no(new Stopped())), ms));

/// Moves the pointer along a slight arc, easing in and out like a hand.
function move(target, id, spot = [0.5, 0.55]) {
  const from = { ...at }, box = target.getBoundingClientRect(), to = { x: box.left + box.width * spot[0], y: box.top + box.height * spot[1] }, far = Math.hypot(to.x - from.x, to.y - from.y), time = Kit.still ? 1 : 380 + Math.min(620, far * 0.7), start = performance.now(); arrow.style.opacity = 1;
  return new Promise((ok, no) => { const step = (ms) => { if (id !== run) return no(new Stopped()); const t = Math.min(1, Math.max(0, (ms - start) / time)), e = t < 0.5 ? 4 * t ** 3 : 1 - (-2 * t + 2) ** 3 / 2, bow = Math.sin(e * Math.PI) * far * 0.07; at.x = from.x + (to.x - from.x) * e; at.y = from.y + (to.y - from.y) * e - bow; t < 1 ? requestAnimationFrame(step) : ok(); }; requestAnimationFrame(step); });
}
async function click(el, id) { await move(el, id); await wait(130, id); el.classList.add("press"); pill.live.leap(); setTimeout(() => el.classList.remove("press"), 160); await wait(190, id); }

/// Scrolls until the page has come to rest. The first demo never scrolls, so the headline stays in view.
async function travel(top, id) { scrollTo({ top, behavior: Kit.still ? "auto" : "smooth" }); let last = -1, calm = 0; while (calm < 3) { await wait(60, id); calm = scrollY === last ? calm + 1 : 0; last = scrollY; } }
async function bring(el, id) { if (isFirst) return; const box = el.getBoundingClientRect(); if (box.top < 60 || box.bottom > innerHeight - 150) await travel(scrollY + box.top - Math.max(70, (innerHeight - 110 - box.height) / 2), id); }

// MARK: Drawing

const clear = () => { ink.innerHTML = ""; };
const grow = (path, delay = 0) => path.animate([{ strokeDasharray: "1 1", strokeDashoffset: 1 }, { strokeDasharray: "1 1", strokeDashoffset: 0 }], { duration: Kit.still ? 1 : 620, delay, fill: "backwards", easing: "cubic-bezier(.5,0,.2,1)" });
function ring(el, label) {
  const b = el.getBoundingClientRect(), x = b.left + b.width / 2, y = b.top + b.height / 2, w = b.width / 2 + 20, h = b.height / 2 + 15;
  ink.insertAdjacentHTML("beforeend", `<svg class="marks"><path class="stroke" pathLength="1" d="M${x - w * 0.5} ${y - h * 0.98} C${x + w * 0.7} ${y - h * 1.3} ${x + w * 1.25} ${y - h * 0.2} ${x + w * 0.8} ${y + h * 0.65} C${x + w * 0.2} ${y + h * 1.35} ${x - w * 1.1} ${y + h * 1.1} ${x - w * 1.02} ${y - h * 0.05} C${x - w} ${y - h * 0.8} ${x - w * 0.4} ${y - h * 1.15} ${x + w * 0.15} ${y - h * 1.08}"/></svg><div class="tag"></div>`);
  grow($("path", ink)); const tag = $(".tag", ink); tag.textContent = label; tag.style.left = `${Math.max(12, Math.min(innerWidth - tag.offsetWidth - 12, x - tag.offsetWidth / 2))}px`; tag.style.top = `${y + h + 18}px`;
}
const number = (x, y, n) => ink.insertAdjacentHTML("beforeend", `<span class="num" style="left:${x}px;top:${y}px">${n}</span>`);
// Ink belongs to what was on the screen, so it leaves when the page moves.
addEventListener("scroll", () => { if (ink.firstChild && Math.abs(scrollY - inkY) > 60) clear(); offers.hidden = scrollY > $("#what").offsetTop - innerHeight * 0.6 && !$(".drawing"); }, { passive: true });

// MARK: Requests

/// Goes to a section and reads out what it is about.
const visit = (selector, reply) => async (id) => { pill.say("On my way", heard, "working"); const el = $(selector), box = el.getBoundingClientRect(); await travel(scrollY + box.top + parseFloat(getComputedStyle(el).paddingTop) - 48, id); return reply; };
const provider = (name, reply) => async (id) => { pill.say("Opening the steps", heard, "working"); choose(name); const el = $(`#t-${name}`); await travel(scrollY + $(".tabs").getBoundingClientRect().top - 40, id); el.scrollIntoView({ block: "nearest", inline: "center" }); await click(el, id); return reply; };

const tasks = [
  [/^(clear|remove|erase)/, async () => { clear(); return "Cleared."; }],
  [/note|grocer|milk|eggs/, async (id) => { const win = $("#notes"); win.classList.remove("has-note"); Kit.write(win, 0); await bring(win, id); pill.say("Clicking New Note", heard, "working"); await click($(".compose", win), id); win.classList.add("has-note"); pill.say("Typing Groceries", heard, "working"); await move($(".new h4", win), id, [0.9, 1.2]); for (let i = 1; i <= 17; i++) { Kit.write(win, i); await wait(i === 9 || i === 13 ? 260 : 62, id); } return "Groceries is ready."; }],
  [/roof/, async () => { const art = $(".drawing"); if (!art) return "Ask me to draw a house first."; art.classList.add("blue"); return "The roof is blue."; }],
  [/draw|house|picture/, async (id) => { pill.say("Drawing", heard, "working"); ink.innerHTML = `<div class="drawing">${Kit.house}</div>`; $$(".p", ink).forEach((p, i) => p.animate([{ opacity: 0, transform: "translateY(16px)" }, { opacity: 1, transform: "none" }], { duration: 380, delay: i * 120, fill: "backwards", easing: "cubic-bezier(.2,.8,.2,1)" })); await wait(1900, id); offer(["Make the roof blue", "Clear"]); offers.hidden = false; return "There’s your house."; }],
  [/number|label/, async (id) => { pill.say("Numbering the buttons", heard, "working"); let n = 0; for (const el of $$("main button, main .get, nav a, #offers button")) { const b = el.getBoundingClientRect(); if (!b.width || b.top < 4 || b.left < 0 || b.right > innerWidth || b.bottom > innerHeight - 90) continue; number(Math.max(16, b.left), b.top + 3, ++n); await wait(60, id); } return `${n} buttons.`; }],
  [/column|divide/, async (id) => { pill.say("Dividing the screen", heard, "working"); const w = innerWidth / 3; ink.insertAdjacentHTML("beforeend", `<svg class="marks">${[1, 2].map((i) => `<path class="stroke" pathLength="1" d="M${w * i} 0V${innerHeight}"/>`).join("")}</svg>`); $$("path", ink).forEach((p, i) => grow(p, i * 140)); [1, 2, 3].forEach((i) => number(w * (i - 0.5), 110, i)); await wait(700, id); return "Three equal columns."; }],
  [/chat ?gpt|\bplus\b|\bpro plan/, provider("chatgpt", "Your plan works. No key needed.")], [/9 ?router|nine ?router|merge|combo|several/, provider("router", "Many providers, one address.")], [/bedrock|aws|amazon/, provider("bedrock", "Here are both Bedrock addresses.")], [/gemini|google/, provider("gemini", "Here’s Gemini.")], [/open ?router/, provider("openrouter", "One key, many models.")], [/ollama|lm studio|offline|local/, provider("local", "Nothing leaves your Mac this way.")], [/claude code|claude (pro|max|plan)/, provider("claude", "Your own Claude Code works too.")], [/anthropic|claude/, provider("anthropic", "Here’s how to use Claude.")], [/open ?ai/, provider("openai", "Here’s how to use an OpenAI key.")],
  [/transcri|recogni|speech|hear|cohere|parakeet|whisper|nano/, visit("#hear", "Here’s how I hear you.")], [/hindi|gujarati|language|voice|noise|noisy/, visit("#hear .cols", "Here’s how to set up your voice.")],
  [/where.*download|find.*download|download button/, async (id) => { pill.say("Looking for Download", heard, "thinking"); const el = scrollY < $("#what").offsetTop / 2 ? $("#download") : $("#real"); await bring(el, id); await wait(300, id); await move(el, id, [0.5, 1]); ring(el, "Here it is"); return "It’s right here."; }],
  [/uninstall|update|warn|cost|free|build/, visit("#faq", "The answer’s in here.")],
  [/install|download|get it/, async (id) => { pill.say("Showing you", heard, "working"); const el = $("#real"); await bring(el, id); await move(el, id, [0.5, 1]); ring(el, "Press this first"); inkY = scrollY; pill.say("Your turn. I’ll wait.", "", "asking"); offers.classList.remove("busy"); await new Promise((ok) => el.addEventListener("click", ok, { once: true })); if (id !== run) throw new Stopped(); clear(); return "Now open the download."; }],
  [/send|mail|message/, async (id) => { const win = $("#mail"), el = $(".send", win); win.classList.remove("sent"); await bring(win, id); await move(el, id); const yes = await pill.ask("Press “Send”?"); if (id !== run) throw new Stopped(); if (!yes) return "I didn’t send it."; win.classList.add("sent"); return "Sent. (Only on this page.)"; }],
  [/privacy|private|data/, visit("#privacy", "Here’s what stays and what goes.")], [/safe|risk/, visit("#safety", "I ask first.")], [/faster|quick|speed|slow|tip|accura|better|optimi/, visit("#tips", "Try these.")], [/model|provider|key/, visit("#think", "Pick one that reads images.")],
  [/film|video|watch/, visit("#film", "Press play when you’re ready.")], [/say|do\b|command/, visit("#say", "Here’s what you can say.")], [/faq|question|help/, visit("#faq", "Ask away.")], [/top|back/, async (id) => { await travel($(".runway").offsetHeight, id); return "Back at the top."; }],
];

/// Hears a request a word at a time, does it, then says how it went.
async function hear(text, first = false) {
  stop(""); isFirst = first; const id = run, plain = text.toLowerCase(), words = text.split(" "); heard = text; offers.classList.add("busy");
  try {
    for (let i = 1; i <= words.length; i++) { pill.say(words.slice(0, i).join(" "), "", "listening"); await wait(Kit.still ? 0 : 70, id); }
    if (/^(stop|cancel)\b/.test(plain)) return stop();
    await wait(260, id); const task = tasks.find(([match]) => match.test(plain)); offer(); if (!/roof/.test(plain)) clear(); inkY = scrollY;
    const result = task ? await task[1](id) : "That one needs the real app."; inkY = scrollY;
    pill.say(result, "", task ? "happy" : "asking"); arrow.style.opacity = 0; offers.classList.remove("busy"); await wait(4200, id); idle();
  } catch (e) { if (!(e instanceof Stopped)) throw e; }
}
function offer(list = ["Where’s the download button?", "Draw a house with a garden", "Set up my ChatGPT plan"]) { offers.replaceChildren(...list.map((text) => { const b = document.createElement("button"); b.type = "button"; b.textContent = text; b.onclick = () => hear(text); return b; })); }
offer(); idle();
$$(".asks button").forEach((b) => { b.onclick = () => hear($("b", b).textContent.replace(/[“”]/g, "")); });
const groceries = "Make a new note called Groceries and add milk and eggs"; $(".compose").onclick = () => hear(groceries); $(".send").onclick = () => hear("Send this message");
let esc = 0; addEventListener("keydown", (e) => { if (e.key !== "Escape") return; if (e.timeStamp - esc < 500) stop(); esc = e.timeStamp; });
Opening.after(() => setTimeout(() => { if (run === 0 && scrollY < $(".runway").offsetHeight + 200) hear(groceries, true); }, 500));

// MARK: Reference sections

// The bar steps aside while the film plays.
const film = $("#film video"); film.onplay = () => document.body.classList.add("film-on"); film.onpause = film.onended = () => document.body.classList.remove("film-on");

const tabs = $$("[role=tab]");
function choose(name) { for (const tab of tabs) { const on = tab.id === `t-${name}`; tab.setAttribute("aria-selected", on); tab.tabIndex = on ? 0 : -1; $(`#${tab.getAttribute("aria-controls")}`).hidden = !on; } }
tabs.forEach((tab, i) => { tab.onclick = () => choose(tab.id.slice(2)); tab.onkeydown = (e) => { const next = { ArrowRight: i + 1, ArrowLeft: i - 1, Home: 0, End: tabs.length - 1 }[e.key]; if (next === undefined) return; e.preventDefault(); const to = tabs.at(next % tabs.length); choose(to.id.slice(2)); to.focus(); }; });
choose("chatgpt");
$$(".fields code, code.line").forEach((code) => { const text = code.textContent; if (text.startsWith("{")) return; const b = document.createElement("button"); b.type = "button"; b.className = "copy"; b.textContent = "Copy"; b.setAttribute("aria-label", `Copy ${text}`); b.onclick = async () => { try { await navigator.clipboard.writeText(text); b.textContent = "Copied"; } catch { b.textContent = "Select it"; getSelection().selectAllChildren(code); } setTimeout(() => { b.textContent = "Copy"; }, 1600); }; code.matches(".line") ? code.append(b) : code.after(b); });
new IntersectionObserver(([e]) => { if (e.isIntersecting) setTimeout(() => $("#umm").classList.add("clean"), 1200); }, { threshold: 1 }).observe($("#umm"));
// "Top" and "Skip" lead past the opening, which has no content of its own.
$$('a[href="#top"]').forEach((a) => { a.onclick = (e) => { e.preventDefault(); scrollTo({ top: $(".runway").offsetHeight }); }; });
