(() => {
  const S = window.SITE;
  const $ = (id) => document.getElementById(id);
  const params = new URLSearchParams(location.search);

  // `?now=` lets you preview any moment; otherwise the real clock.
  const fake = params.get("now") ? new Date(params.get("now")).getTime() : null;
  const offset = fake ? fake - Date.now() : 0;
  const now = () => Date.now() + offset;

  // midnight, local time, at the start of the birthday
  const [y, m, d] = S.birthday.split("-").map(Number);
  const target = new Date(y, m - 1, d).getTime();
  const isBirthday = () => now() >= target;

  document.title = isBirthday() ? `Happy birthday, ${S.name}!` : `Not yet, ${S.name}…`;

  // ── too early ─────────────────────────────────────────────
  const quips = [
    [60, ["Oh, you're early. Like, really early.", "Nothing to see yet. Go do something fun instead.", "Checking already? Bold."]],
    [30, ["Still more than a month. I admire the enthusiasm.", "The page is still wrapped. No shaking it.", "You can't rush a birthday. I tried."]],
    [7,  ["Getting closer. Don't get excited yet.", "Weeks, not months. Progress!", "The surprise is being baked. Do not open the oven."]],
    [1,  ["Days now. Plural, still.", "Almost. And yes, I can tell you're peeking.", "Any day now. Not today, though."]],
    [0,  ["Tomorrow-ish. Hold on.", "So close. Put the phone down. Pick it up again at midnight.", "Hours. You can do hours."]],
  ];
  const rebuffs = [
    "Nope. Not yet.", "I said not yet.", "Nice try.", "The button does nothing. Nothing!",
    "Persistent, aren't you?", "Fine. Here's a secret: it's worth the wait.",
    "Okay now you're just clicking for fun.",
  ];
  let quipIdx = 0, lastBucket = null;

  function pickQuip(days) {
    const bucket = quips.find(([min]) => days >= min) || quips[quips.length - 1];
    if (bucket !== lastBucket) { lastBucket = bucket; quipIdx = 0; }
    return bucket[1][quipIdx++ % bucket[1].length];
  }

  // base 67: the base64 alphabet, plus three more digits for values 64..66
  const B67 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/-_~";
  const toB67 = (n) => { let r = ""; do { r = B67[n % 67] + r; n = Math.floor(n / 67); } while (n > 0); return r; };

  const pad = (n) => String(n).padStart(2, "0");

  let lastShown = null, leaving = false;
  function tick() {
    const left = target - now();
    if (left <= 0) {
      if (leaving) return; // tick runs many times a second; navigate only once
      leaving = true;
      // A reload re-reads ?now= and would restart the fake clock, looping
      // forever. Pin the preview clock to the target before reloading.
      if (fake) {
        const p = new URLSearchParams(location.search);
        p.set("now", `${y}-${pad(m)}-${pad(d)}T00:00:00`);
        location.search = p.toString();
      } else location.reload();
      return;
    }
    const s = Math.floor(left / 1000);
    if (s === lastShown) return; // only touch the DOM when the second changes
    lastShown = s;
    $("b67v").textContent = toB67(s);
    $("dd").textContent = Math.floor(s / 86400);
    $("hh").textContent = pad(Math.floor(s / 3600) % 24);
    $("mm").textContent = pad(Math.floor(s / 60) % 60);
    $("ss").textContent = pad(s % 60);
    const ss = $("ss"); ss.classList.remove("pop"); void ss.offsetWidth; ss.classList.add("pop");
  }

  function showEarly() {
    document.body.classList.add("early");
    $("early").hidden = false;
    $("title").textContent = `${S.name}, du bisch no es bizli z früh...`;
    $("barnote").textContent = new Date(y, m - 1, d).toLocaleDateString(undefined, { day: "numeric", month: "long" });
    // A 1000ms interval drifts against the real second boundary, so some
    // seconds get skipped. Poll often and redraw only when the second changes.
    // rAF runs every frame while visible; the interval keeps it going in the
    // background, where rAF is paused.
    tick(); setInterval(tick, 50);
    const frame = () => { tick(); requestAnimationFrame(frame); };
    requestAnimationFrame(frame);
    const q = $("quip");
    const refresh = () => (q.textContent = pickQuip(Math.floor((target - now()) / 86400000)));
    refresh(); setInterval(refresh, 15000);
    let i = 0;
    document.querySelectorAll(".seg button").forEach((b) => b.addEventListener("click", () => {
      const b67 = b.dataset.mode === "b67";
      $("b67").hidden = !b67; document.querySelector(".tiles:not(.b67)").hidden = b67;
      document.querySelectorAll(".seg button").forEach((x) => x.setAttribute("aria-selected", String(x === b)));
    }));
    const gift = $("gift");
    $("peek").addEventListener("click", () => {
      q.textContent = rebuffs[i++ % rebuffs.length];
      gift.classList.remove("shake"); void gift.getBoundingClientRect(); gift.classList.add("shake");
    });
  }

  // ── birthday ──────────────────────────────────────────────
  function showBirthday() {
    $("birthday").hidden = false;
    $("btitle").textContent = `Happy birthday, ${S.name}!`;
    const box = $("message");
    const add = (cls, tag, text) => { const e = document.createElement(tag); if (cls) e.className = cls; if (text) e.textContent = text; box.appendChild(e); };
    S.message.forEach((t) => add("", "p", t));
    add("sig", "p", "— " + S.signature);
    confetti();
  }

  function confetti() {
    if (matchMedia("(prefers-reduced-motion: reduce)").matches) return;
    const c = $("confetti"), g = c.getContext("2d");
    const fit = () => { c.width = innerWidth; c.height = innerHeight; };
    fit(); addEventListener("resize", fit);
    const colors = ["#f8c8d4", "#ffd8b8", "#fff1b0", "#c8ebd2", "#c6e2f7", "#dcd0f2"];
    const bits = Array.from({ length: 140 }, () => ({
      x: Math.random() * c.width, y: -Math.random() * c.height * .6,
      w: 6 + Math.random() * 8, h: 4 + Math.random() * 6,
      vx: -1 + Math.random() * 2, vy: 2 + Math.random() * 3.5,
      a: Math.random() * 6.28, va: -.15 + Math.random() * .3,
      col: colors[(Math.random() * colors.length) | 0],
    }));
    const t0 = performance.now();
    (function frame(t) {
      g.clearRect(0, 0, c.width, c.height);
      let alive = false;
      for (const b of bits) {
        b.x += b.vx; b.y += b.vy; b.a += b.va;
        if (b.y < c.height + 20) alive = true; else continue;
        g.save(); g.translate(b.x, b.y); g.rotate(b.a);
        g.fillStyle = b.col; g.fillRect(-b.w / 2, -b.h / 2, b.w, b.h); g.restore();
      }
      if (alive && t - t0 < 9000) requestAnimationFrame(frame); else g.clearRect(0, 0, c.width, c.height);
    })(t0);
  }

  // ── wiring ────────────────────────────────────────────────
  // links keep ?now= so previews stay consistent
  const keep = params.get("now") ? "?now=" + encodeURIComponent(params.get("now")) : "";
  document.querySelectorAll("[data-href]").forEach((a) => (a.href = a.dataset.href + keep));
  document.querySelectorAll("[data-live]").forEach((a) => (a.href = S.liveUrl));

  const page = document.body.dataset.page;
  if (page === "home") {
    isBirthday() ? showBirthday() : showEarly();
  } else if (page === "install") {
    // the install page stays locked until the day, too
    if (!isBirthday()) location.replace("index.html" + keep);
    else initInstall();
  }

  // ── install page ──────────────────────────────────────────
  function initInstall() {
    const ua = navigator.userAgent;
    const ios = /iPad|iPhone|iPod/.test(ua) || (/Mac/.test(ua) && navigator.maxTouchPoints > 1);
    const android = /Android/.test(ua);
    const guess = ios ? "ios" : android ? "android" : /Win/.test(ua) ? "windows" : /Mac/.test(ua) ? "mac" : /Linux/.test(ua) ? "linux" : "ios";
    const tabs = [...document.querySelectorAll(".chip[data-tab]")];
    const select = (id) => {
      tabs.forEach((t) => t.setAttribute("aria-selected", String(t.dataset.tab === id)));
      document.querySelectorAll(".panel").forEach((p) => (p.hidden = p.id !== "p-" + id));
    };
    tabs.forEach((t) => t.addEventListener("click", () => select(t.dataset.tab)));
    select(guess);
    const rel = `https://github.com/${S.repo}/releases/latest/download/`;
    document.querySelectorAll("[data-asset]").forEach((a) => (a.href = rel + a.dataset.asset));
  }
})();
