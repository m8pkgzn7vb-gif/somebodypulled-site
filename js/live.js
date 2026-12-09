/* Somebody Pulled — live raid map + loot board.
   Draws raiders and bosses from the raid_live table (pushed by a paired Raid Logger),
   updates in real time, and lists the night's loot with the top drop. */
(function () {
  "use strict";
  const $ = s => document.querySelector(s);
  const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  const S = window.SPStore, SP = window.SP, MAPS = window.SP_RAID_MAPS || {};
  const QUALITY = { Poor: 0, Common: 1, Uncommon: 2, Rare: 3, Epic: 4, Legendary: 5, Artifact: 6, POOR: 0, COMMON: 1, UNCOMMON: 2, RARE: 3, EPIC: 4, LEGENDARY: 5 };
  const QCOLOR = { 0: "#9d9d9d", 1: "#ffffff", 2: "#1eff00", 3: "#0070dd", 4: "#a335ee", 5: "#ff8000", 6: "#e6cc80" };
  const units = new Map(); let loot = [], pull = null, session = null, C = null, signedIn = false, hideNames = false, client = null, lastData = 0;
  let view = null;   // smoothed map bounds {x0,y0,x1,y1} in screen space (sx = -worldY, sy = -worldX)

  /* ---------- who's who (class + role from the guild roster when the log doesn't say) ---------- */
  const rosterBy = () => {
    const m = {}; ((C && C.roster && C.roster.members) || []).forEach(r => { if (r.name) m[r.name.toLowerCase()] = r; });
    return m;
  };
  let ROSTER = {};
  const nameKey = n => (n || "").toLowerCase().split("-")[0].trim();
  const classOf = u => u.class || (ROSTER[nameKey(u.name)] || ROSTER[(u.name || "").toLowerCase()] || {}).cls || null;
  const roleOf = u => (ROSTER[nameKey(u.name)] || ROSTER[(u.name || "").toLowerCase()] || {}).role || "";
  const showName = () => $("#showNames").checked && !(hideNames && !signedIn);

  /* ---------- drawing ---------- */
  function activeMap() {
    const now = Date.now(), count = {};
    for (const u of units.values()) if (u.kind === "raider" && u.map_id && now - u.t < 120000) count[u.map_id] = (count[u.map_id] || 0) + 1;
    let best = null; for (const m in count) if (!best || count[m] > count[best]) best = m;
    return best ? +best : null;
  }
  function draw() {
    const svg = $("#map"), now = Date.now();
    const m = activeMap();
    const list = [...units.values()].filter(u => u.map_id === m && u.x != null && now - u.t < 600000);
    $("#empty").hidden = list.length > 0;
    const cal = m && MAPS[m];
    let toXY, bg = "", W = 1000, H = 1000;
    if (cal) {
      W = cal.width; H = cal.height; svg.setAttribute("viewBox", `0 0 ${W} ${H}`);
      toXY = u => [(u.y - cal.topLeft.y) / (cal.bottomRight.y - cal.topLeft.y) * W, (u.x - cal.topLeft.x) / (cal.bottomRight.x - cal.topLeft.x) * H];
      bg = `<image href="${esc(cal.image)}" x="0" y="0" width="${W}" height="${H}" opacity=".9"/>`;
      $("#mapNote").textContent = `${cal.name} · map art © Blizzard Entertainment`;
    } else {
      svg.setAttribute("viewBox", "0 0 1000 1000");
      // fit the units, with padding; grow instantly, shrink slowly so the map doesn't jump around
      let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
      list.forEach(u => { const sx = -u.y, sy = -u.x; x0 = Math.min(x0, sx); x1 = Math.max(x1, sx); y0 = Math.min(y0, sy); y1 = Math.max(y1, sy); });
      if (!list.length) { x0 = -50; x1 = 50; y0 = -50; y1 = 50; }
      const pad = 15, span = Math.max(60, x1 - x0 + 2 * pad, y1 - y0 + 2 * pad), cx = (x0 + x1) / 2, cy = (y0 + y1) / 2;
      const want = { x0: cx - span / 2, y0: cy - span / 2, x1: cx + span / 2, y1: cy + span / 2 };
      if (!view || view.m !== m) view = Object.assign({ m }, want);
      else {
        const k = 0.15;
        view.x0 = want.x0 < view.x0 ? want.x0 : view.x0 + (want.x0 - view.x0) * k;
        view.y0 = want.y0 < view.y0 ? want.y0 : view.y0 + (want.y0 - view.y0) * k;
        view.x1 = want.x1 > view.x1 ? want.x1 : view.x1 + (want.x1 - view.x1) * k;
        view.y1 = want.y1 > view.y1 ? want.y1 : view.y1 + (want.y1 - view.y1) * k;
      }
      const sp = Math.max(view.x1 - view.x0, view.y1 - view.y0), sc = 1000 / sp;
      toXY = u => [(-u.y - view.x0) * sc, (-u.x - view.y0) * sc];
      const step = sp > 400 ? 50 : sp > 160 ? 20 : 10;
      let g = "";
      for (let v = Math.ceil(view.x0 / step) * step; v <= view.x0 + sp; v += step) { const X = (v - view.x0) * sc; g += `<line x1="${X}" y1="0" x2="${X}" y2="1000"/>`; }
      for (let v = Math.ceil(view.y0 / step) * step; v <= view.y0 + sp; v += step) { const Y = (v - view.y0) * sc; g += `<line x1="0" y1="${Y}" x2="1000" y2="${Y}"/>`; }
      bg = `<g class="grid">${g}</g><text class="scale" x="16" y="984">grid: ${step} yards · north is up</text>`;
      $("#mapNote").textContent = m ? (m >= 900000 ? `${(session && session.zone) || "Instance " + (m - 900000)} · no background yet` : `Map ${m} · no background yet`) : "";
    }
    const sorted = list.sort((a, b) => (a.kind === "boss") - (b.kind === "boss"));
    const r = cal ? Math.max(W, H) / 110 : 9;
    const dots = sorted.map(u => {
      const [X, Y] = toXY(u), stale = now - u.t > 5000;
      if (u.kind === "boss") {
        const R = r * 1.9, w = R * 4;
        return `<g class="boss${u.dead ? " dead" : ""}"><circle cx="${X}" cy="${Y}" r="${R}"/><text x="${X}" y="${Y + R * 0.38}" text-anchor="middle" font-size="${R}">☠</text>
          <rect class="hpbg" x="${X - w / 2}" y="${Y - R - 16}" width="${w}" height="7" rx="3"/><rect class="hp" x="${X - w / 2}" y="${Y - R - 16}" width="${w * (u.hp || 0) / 100}" height="7" rx="3"/>
          <text class="nm" x="${X}" y="${Y - R - 22}" text-anchor="middle">${esc(u.name || "Boss")}</text></g>`;
      }
      const cls = classOf(u), col = u.dead ? "#555" : SP.classColor(cls), role = roleOf(u);
      return `<g class="raider${u.dead ? " dead" : ""}${stale ? " stale" : ""}"><circle cx="${X}" cy="${Y}" r="${r}" fill="${col}"/>
        ${role === "Tank" ? `<circle class="ring tank" cx="${X}" cy="${Y}" r="${r + 3.5}"/>` : role === "Healer" ? `<circle class="ring heal" cx="${X}" cy="${Y}" r="${r + 3.5}"/>` : ""}
        ${u.dead ? `<text x="${X}" y="${Y + r * 0.45}" text-anchor="middle" font-size="${r * 1.3}" class="x">✕</text>` : ""}
        ${showName() ? `<text class="nm" x="${X + r + 4}" y="${Y + 4}">${esc((u.name || "").split("-")[0])}</text>` : ""}<title>${esc(u.name || "")}${cls ? " · " + esc(cls) : ""} · ${u.hp ?? "?"}%</title></g>`;
    }).join("");
    svg.innerHTML = bg + dots;
  }

  function side() {
    const now = Date.now();
    const live = [...units.values()].filter(u => now - u.t < 600000);
    const raiders = live.filter(u => u.kind === "raider").sort((a, b) => (a.dead - b.dead) || (classOf(a) || "").localeCompare(classOf(b) || "") || (a.name || "").localeCompare(b.name || ""));
    const bosses = live.filter(u => u.kind === "boss");
    $("#raidCount").textContent = raiders.length ? `${raiders.filter(u => !u.dead).length} / ${raiders.length} alive` : "";
    $("#raiders").innerHTML = raiders.map(u => {
      const cls = classOf(u);
      return `<div class="lr${u.dead ? " dead" : ""}" style="--cc:${SP.classColor(cls)}">${SP.emblem(cls, 18)}<span>${showName() ? esc((u.name || "").split("-")[0]) : esc(cls || "Raider")}</span><i style="width:${u.dead ? 0 : u.hp || 0}%"></i></div>`;
    }).join("") || `<p class="muted">No raiders yet.</p>`;
    $("#pullName").textContent = pull && !pull.ended_at ? pull.name || "Boss pull" : "No boss pulled";
    $("#bosses").innerHTML = bosses.map(b => `<div class="lb"><span>${esc(b.name || "Boss")}</span><b>${b.dead ? "Dead" : (b.hp ?? "?") + "%"}</b><i style="width:${b.dead ? 0 : b.hp || 0}%"></i></div>`).join("");
    $("#pullTimer").textContent = pull && !pull.ended_at ? "Pull time " + fmtDur(now - new Date(pull.started_at)) : pull && pull.ended_at ? `Last pull: ${esc(pull.name || "boss")} · ${pull.success ? "killed" : "wipe"}` : "";
    const fresh = now - lastData < 15000;
    $("#liveDot").className = "lv-dot" + (fresh ? " on" : "");
    $("#liveLabel").textContent = fresh ? "Live raid" : "Live raid · waiting";
    $("#liveSub").textContent = session ? (session.zone ? session.zone + " · " : "") + (fresh ? "updated " + Math.round((now - lastData) / 1000) + "s ago" : lastData ? "last update " + new Date(lastData).toLocaleTimeString([], { hour: "numeric", minute: "2-digit" }) : "") : "";
  }
  const fmtDur = ms => { const s = Math.max(0, Math.round(ms / 1000)); return Math.floor(s / 60) + ":" + String(s % 60).padStart(2, "0"); };

  /* top drop: highest item level, then quality, then vendor value */
  const score = l => [(l.item_level || 0), QUALITY[l.quality] ?? -1, l.sell_price || 0];
  const better = (a, b) => { const x = score(a), y = score(b); for (let i = 0; i < 3; i++) if (x[i] !== y[i]) return x[i] > y[i]; return false; };
  function drawLoot() {
    const item = l => { const q = QUALITY[l.quality]; return `<span class="it" style="color:${QCOLOR[q] || "var(--gold-hi)"}">[${esc(l.item_name || "Item")}]</span>`; };
    const meta = l => [l.item_level ? "ilvl " + l.item_level : "", l.quality || "", l.sell_price ? money(l.sell_price) : ""].filter(Boolean).join(" · ");
    if (!loot.length) { $("#topDrop").innerHTML = ""; $("#loot").innerHTML = `<p class="muted">No drops yet. The logger needs <code>/chatlog</code> on in game.</p>`; return; }
    let top = loot[0]; loot.forEach(l => { if (better(l, top)) top = l; });
    const byBoss = {}; loot.forEach(l => { const k = l.boss || "Other"; if (!byBoss[k] || better(l, byBoss[k])) byBoss[k] = l; });
    $("#topDrop").innerHTML = `<div class="top"><small>Top drop tonight</small>${item(top)}<span class="muted">${esc(top.player || "")}${meta(top) ? " · " + meta(top) : ""}${top.boss ? " · " + esc(top.boss) : ""}</span></div>`
      + Object.entries(byBoss).filter(([k]) => k !== "Other").map(([k, l]) => `<div class="pb"><small>Best from ${esc(k)}</small>${item(l)} <span class="muted">${esc(l.player || "")}</span></div>`).join("");
    $("#loot").innerHTML = loot.slice().reverse().map(l => `<div class="ll">${item(l)}<span class="muted">${esc(l.player || "")}${meta(l) ? " · " + meta(l) : ""}</span></div>`).join("");
  }
  const money = c => { const g = Math.floor(c / 10000), s = Math.floor(c / 100) % 100, cc = c % 100; return (g ? g + "g " : "") + (s ? s + "s " : "") + (!g && !s ? cc + "c" : "").trim(); };

  /* ---------- data ---------- */
  const keep = row => { row.t = Date.parse(row.updated_at) || Date.now(); lastData = Math.max(lastData, row.t); units.set(row.unit, row); };
  async function loadAll() {
    const since = new Date(Date.now() - 600000).toISOString();
    const [lv, ss] = await Promise.all([
      client.from("raid_live").select("*").gte("updated_at", since),
      client.from("raid_sessions").select("*").order("last_at", { ascending: false }).limit(1),
    ]);
    if (lv.data) { units.clear(); lv.data.forEach(keep); }
    session = (ss.data || [])[0] || null;
    if (session) {
      const [pl, lt] = await Promise.all([
        client.from("raid_pulls").select("*").eq("session_id", session.id).order("started_at", { ascending: false }).limit(1),
        client.from("raid_loot").select("*").eq("session_id", session.id).order("at"),
      ]);
      pull = (pl.data || [])[0] || null; loot = lt.data || [];
    }
    drawLoot();
  }
  let rtOk = false;
  function subscribe() {
    client.channel("raid-live")
      .on("postgres_changes", { event: "*", schema: "public", table: "raid_live" }, p => {
        if (p.eventType === "DELETE") units.delete(p.old.unit); else keep(p.new);
      })
      .on("postgres_changes", { event: "INSERT", schema: "public", table: "raid_loot" }, p => {
        if (session && p.new.session_id !== session.id) return loadAll();
        loot.push(p.new); drawLoot();
      })
      .subscribe(status => { rtOk = status === "SUBSCRIBED"; });
  }

  (async function boot() {
    try { C = await S.loadContent(); } catch (e) { C = SP.merge(SP.DEFAULTS, {}); }
    ROSTER = rosterBy();
    hideNames = !!(C.auth && C.auth.liveMapHideNames);
    if (S.mode === "demo") { $("#gate").hidden = false; $("#gate").innerHTML = `<h2>Live raid map</h2><p>The live map needs the site's database; it isn't available in demo mode.</p>`; return; }
    client = await S.client();
    signedIn = !!(await S.session().catch(() => null));
    const { data: canView } = await client.rpc("raid_can_view");
    if (!canView) { $("#gate").hidden = false; return; }
    if (!signedIn && hideNames) { $("#showNames").checked = false; $("#showNames").disabled = true; }
    $("#main").hidden = false;
    await loadAll(); subscribe();
    $("#showNames").addEventListener("change", () => { draw(); side(); });
    setInterval(() => { draw(); side(); }, 500);
    setInterval(() => { if (!rtOk) loadAll(); else client.from("raid_pulls").select("*").eq("session_id", session ? session.id : "00000000-0000-0000-0000-000000000000").order("started_at", { ascending: false }).limit(1).then(r => { pull = (r.data || [])[0] || pull; }); }, 3000);
    setInterval(loadAll, 60000);
  })();
})();
