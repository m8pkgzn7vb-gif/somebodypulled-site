/* Somebody Pulled — background embers + crest tilt.
   Everything here is decoration: it stops when the tab is hidden and never runs
   for visitors who have "reduce motion" turned on. */
(function () {
  "use strict";
  const reduce = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  if (reduce) return;

  /* ---------- crest tilt (follows the mouse a little) ---------- */
  const wrap = document.getElementById("crestWrap");
  const svg = document.getElementById("crestMove");
  if (svg && window.matchMedia("(hover: hover)").matches) {
    let raf = 0, tx = 0, ty = 0;
    window.addEventListener("mousemove", e => {
      const r = wrap.getBoundingClientRect();
      if (r.bottom < 0 || r.top > innerHeight) return;
      const cx = r.left + r.width / 2, cy = r.top + r.height / 2;
      tx = Math.max(-1, Math.min(1, (e.clientX - cx) / (innerWidth / 2)));
      ty = Math.max(-1, Math.min(1, (e.clientY - cy) / (innerHeight / 2)));
      if (!raf) raf = requestAnimationFrame(() => {
        raf = 0;
        svg.style.setProperty("--ry", (tx * 9).toFixed(2) + "deg");
        svg.style.setProperty("--rx", (-ty * 7).toFixed(2) + "deg");
      });
    }, { passive: true });
    document.addEventListener("mouseleave", () => { svg.style.setProperty("--rx", "0deg"); svg.style.setProperty("--ry", "0deg"); });
  }

  /* ---------- pause the hero animations while the hero is off-screen or another tab is open ---------- */
  const hero = document.querySelector(".hero");
  if (hero && "IntersectionObserver" in window) {
    new IntersectionObserver(([e]) => document.body.classList.toggle("fx-paused", !e.isIntersecting || hero.offsetParent === null))
      .observe(hero);
  }

  /* ---------- rising embers ---------- */
  const cv = document.getElementById("embers");
  if (!cv || !cv.getContext) return;
  const ctx = cv.getContext("2d");
  const DPR = Math.min(window.devicePixelRatio || 1, 2);
  let W = 0, H = 0, parts = [], running = true, last = 0;

  /* one pre-drawn glow per colour, re-used for every ember (much cheaper than gradients per frame) */
  const sprites = {};
  function sprite(hue) {
    const key = Math.round(hue / 6) * 6;
    if (sprites[key]) return sprites[key];
    const c = document.createElement("canvas"); c.width = c.height = 64;
    const x = c.getContext("2d"), g = x.createRadialGradient(32, 32, 0, 32, 32, 32);
    g.addColorStop(0, `hsla(${key + 20},100%,78%,1)`);
    g.addColorStop(0.3, `hsla(${key},100%,56%,.5)`);
    g.addColorStop(1, `hsla(${key},100%,40%,0)`);
    x.fillStyle = g; x.fillRect(0, 0, 64, 64);
    return (sprites[key] = c);
  }
  function size() {
    W = innerWidth; H = innerHeight;
    cv.width = Math.round(W * DPR); cv.height = Math.round(H * DPR);
    ctx.setTransform(DPR, 0, 0, DPR, 0, 0);
    const few = (navigator.hardwareConcurrency || 4) <= 2;
    const want = Math.round(Math.min(few ? 35 : 80, Math.max(25, (W * H) / 24000)));
    while (parts.length < want) parts.push(spawn(true));
    parts.length = want;
  }
  function spawn(anywhere) {
    // most embers start along the bottom; some near the crest so it looks lit
    const nearCrest = Math.random() < 0.25;
    return {
      x: nearCrest ? W / 2 + (Math.random() - 0.5) * Math.min(520, W * 0.7) : Math.random() * W,
      y: anywhere ? Math.random() * H : (nearCrest ? H * (0.35 + Math.random() * 0.25) : H + 10),
      r: 0.6 + Math.random() * 1.9,
      vy: 14 + Math.random() * 38,          // px per second, upward
      vx: (Math.random() - 0.5) * 10,
      sway: 0.6 + Math.random() * 1.6, phase: Math.random() * 6.28,
      life: 0, max: 5 + Math.random() * 9,  // seconds
      hue: 12 + Math.random() * 30,         // red → orange → gold
    };
  }
  function frame(t) {
    if (!running) return;
    const dt = Math.min(0.05, (t - (last || t)) / 1000); last = t;
    ctx.clearRect(0, 0, W, H);
    ctx.globalCompositeOperation = "lighter";
    for (let i = 0; i < parts.length; i++) {
      const p = parts[i];
      p.life += dt;
      p.y -= p.vy * dt;
      p.x += (p.vx + Math.sin(p.phase + p.life * p.sway) * 12) * dt;
      if (p.life > p.max || p.y < -20) { parts[i] = spawn(false); continue; }
      const k = p.life / p.max;
      const a = (k < 0.15 ? k / 0.15 : 1 - (k - 0.15) / 0.85) * (0.55 + 0.45 * Math.sin(p.life * 9 + p.phase));
      const spr = sprite(p.hue), d = p.r * 10;
      ctx.globalAlpha = Math.max(0, a);
      ctx.drawImage(spr, p.x - d / 2, p.y - d / 2, d, d);
    }
    ctx.globalAlpha = 1;
    ctx.globalCompositeOperation = "source-over";
    requestAnimationFrame(frame);
  }
  document.addEventListener("visibilitychange", () => {
    running = !document.hidden;
    if (running) { last = 0; requestAnimationFrame(frame); }
  });
  window.addEventListener("resize", size, { passive: true });
  size();
  requestAnimationFrame(frame);
})();
