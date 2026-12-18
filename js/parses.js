/* Somebody Pulled — members-only Parses page.
   Raid reports from Warcraft Logs (fetched and cached by the database), an in-game style
   character window with gear from Blizzard's armory, upgrade paths against the guild's BiS
   lists, enchant checks, and the Raid Logger's own pull/loot history. */
(function () {
  "use strict";
  const $ = s => document.querySelector(s), $$ = s => [...document.querySelectorAll(s)];
  const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  const S = window.SPStore, SP = window.SP, D = window.SP_PARSES;
  const WH = id => `https://www.wowhead.com/forever/item=${encodeURIComponent(id)}`;
  const WH_SEARCH = q => `https://www.wowhead.com/forever/search?q=${encodeURIComponent(q)}`;
  const TIER_ORDER = { P1: 0, PRE: 1, BUDGET: 2 }, TIER_NAME = { P1: "Phase 1 raid BiS", PRE: "Pre-raid BiS", BUDGET: "Budget" };
  const ICON_OK = /^https:\/\/([a-z0-9.-]+\.(worldofwarcraft|blizzard)\.com|wow\.zamimg\.com)\//;
  let client = null, demo = false, INFO = {}, ROSTER = [], ENCHANTS = [];
  const ITEMS = new Map();          // item id → item info (stats, icon…)
  const BIS = new Map();            // "class:spec" → rows

  function toast(msg, ms) { const t = $("#toast"); t.textContent = msg; t.classList.add("show"); clearTimeout(t._h); t._h = setTimeout(() => t.classList.remove("show"), ms || 3000); }
  const fmtDate = ms => new Date(ms).toLocaleDateString([], { weekday: "short", month: "short", day: "numeric" });
  const fmtDur = ms => { const s = Math.max(0, Math.round(ms / 1000)); return Math.floor(s / 60) + ":" + String(s % 60).padStart(2, "0"); };
  const fmtNum = n => n >= 1e6 ? (n / 1e6).toFixed(2) + "M" : n >= 1e4 ? (n / 1e3).toFixed(1) + "k" : Math.round(n).toLocaleString();

  /* ---------------- data access: database when live, made-up data in demo mode ---------------- */
  const rpc = async (fn, args) => { const { data, error } = await client.rpc(fn, args || {}); if (error) throw new Error(error.message); return data; };
  const sel = async q => { const { data, error } = await q; if (error) throw new Error(error.message); return data || []; };
  const wait = ms => new Promise(r => setTimeout(r, ms));
  const API = {
    info: () => demo ? { wcl: true, site: "https://forever.warcraftlogs.com", blizzard: true, can_edit_bis: false, demo: true } : rpc("parses_info"),
    reports: force => demo ? D.DEMO.reports : rpc("wcl_reports", { force: !!force }),
    report: code => demo ? D.DEMO.report : rpc("wcl_report", { rcode: code }),
    fight: (code, fid) => demo ? D.DEMO.fight(fid) : rpc("wcl_fight", { rcode: code, fid }),
    roster: () => demo ? D.DEMO.roster : rpc("guild_gear_roster"),
    gear: (cid, force) => demo ? D.DEMO.gear[cid] : rpc("character_gear", { cid, force: !!force }),
    items: ids => demo ? ids.map(id => D.DEMO.items[id] || { id, missing: true }) : rpc("item_info", { ids }),
    bis: (cls, spec) => demo ? D.DEMO.bis.filter(r => r.class === cls && r.spec === spec)
      : sel(client.from("bis_items").select("*").eq("class", cls).eq("spec", spec)),
    enchants: () => demo ? D.DEMO.enchants : sel(client.from("bis_enchants").select("*")),
    saveBis: r => rpc("save_bis_item", { bid: r.id || null, cls: r.class, sp: r.spec, t: r.tier, sl: r.slot, rk: r.rank, iid: r.item_id, iname: r.name, src: r.source || null }),
    deleteBis: id => rpc("delete_bis_item", { bid: id }),
    sessions: () => demo ? [] : S.raidSessions(),
    pulls: sid => sel(client.from("raid_pulls").select("*").eq("session_id", sid).order("started_at")),
    loot: sid => sel(client.from("raid_loot").select("*").eq("session_id", sid).order("at")),
  };

  async function ensureItems(ids, onRound) {
    let need = [...new Set(ids.filter(id => id > 0 && !ITEMS.has(id)))];
    for (let round = 0; need.length && round < 8; round++) {
      const got = [];
      for (let i = 0; i < need.length; i += 60) got.push(...(await API.items(need.slice(i, i + 60)) || []));
      const pending = [];
      got.forEach(x => { if (x.pending) pending.push(x.id); else ITEMS.set(x.id, x); });
      onRound && onRound();
      need = pending; if (need.length) await wait(300);
    }
  }
  async function bisRows(cls, spec) {
    const k = cls + ":" + spec;
    if (!BIS.has(k)) BIS.set(k, (await API.bis(cls, spec)).sort((a, b) => TIER_ORDER[a.tier] - TIER_ORDER[b.tier] || a.rank - b.rank));
    return BIS.get(k);
  }

  /* ---------------- item stats: Blizzard stats + the numbers inside "Equip:" lines ---------------- */
  const EQUIP_RULES = [
    [/damage and healing done by magical spells and effects by up to (\d+)/i, "SPELL_POWER"],
    [/healing done by spells and effects by up to (\d+)/i, "HEALING"],
    [/damage done by fire spells and effects by up to (\d+)/i, "FIRE_DAMAGE"], [/damage done by frost spells and effects by up to (\d+)/i, "FROST_DAMAGE"],
    [/damage done by shadow spells and effects by up to (\d+)/i, "SHADOW_DAMAGE"], [/damage done by arcane spells and effects by up to (\d+)/i, "ARCANE_DAMAGE"],
    [/damage done by nature spells and effects by up to (\d+)/i, "NATURE_DAMAGE"], [/damage done by holy spells and effects by up to (\d+)/i, "HOLY_DAMAGE"],
    [/critical strike with spells by (\d+(?:\.\d+)?)%/i, "SPELL_CRIT"], [/chance to hit with spells by (\d+(?:\.\d+)?)%/i, "SPELL_HIT"],
    [/critical strike by (\d+(?:\.\d+)?)%/i, "CRIT"], [/chance to hit by (\d+(?:\.\d+)?)%/i, "HIT"],
    [/\+(\d+) ranged attack power/i, "RANGED_ATTACK_POWER"], [/\+(\d+) attack power/i, "ATTACK_POWER"],
    [/restores (\d+) mana per 5 sec/i, "MP5"], [/restores (\d+) health per 5 sec/i, "HP5"],
    [/increased defense \+(\d+)/i, "DEFENSE"], [/dodge an attack by (\d+(?:\.\d+)?)%/i, "DODGE"], [/parry an attack by (\d+(?:\.\d+)?)%/i, "PARRY"],
    [/block attacks with a shield by (\d+(?:\.\d+)?)%/i, "BLOCK"], [/block value of your shield by (\d+)/i, "BLOCK_VALUE"],
    [/reduces .*target'?s? .*resistances by (\d+)/i, "SPELL_PEN"],
  ];
  function statsOf(it) {
    const m = {};
    if (!it) return m;
    (it.stats || []).forEach(s => { if (!s.neg && s.t) m[s.t] = (m[s.t] || 0) + (s.v || 0); });
    if (it.armor) m.ARMOR = it.armor;
    if (it.weapon && it.weapon.dps) { const n = parseFloat(String(it.weapon.dps).replace(/[^\d.]/g, "")); if (n) m.DPS = n; }
    (it.spells || []).forEach(line => {
      if (!/^equip:/i.test(line)) return;
      for (const [re, k] of EQUIP_RULES) { const x = line.match(re); if (x) { m[k] = (m[k] || 0) + +x[1]; break; } }
    });
    return m;
  }
  const statName = k => D.STAT[k] || k.toLowerCase().replace(/_/g, " ").replace(/\b\w/g, c => c.toUpperCase());
  function diffRows(a, b, role) {
    const sa = statsOf(a), sb = statsOf(b), key = D.KEY_STATS[role] || [];
    const keys = [...new Set([...Object.keys(sa), ...Object.keys(sb)])];
    const rows = keys.map(k => ({ k, d: Math.round(((sb[k] || 0) - (sa[k] || 0)) * 10) / 10, key: key.includes(k) })).filter(r => r.d);
    const lv = (b && b.level || 0) - (a && a.level || 0);
    if (a && b && lv) rows.push({ k: "ITEM_LEVEL", d: lv, key: false });
    rows.sort((x, y) => (y.key - x.key) || (key.indexOf(x.k) - key.indexOf(y.k)) || Math.abs(y.d) - Math.abs(x.d));
    return rows;
  }
  // compare like with like: when the guide data (Wowhead) has the equipped item too, use it for both sides
  const statBase = it => { const w = it && ITEMS.get(it.id); return w && !w.missing && w.stats ? w : it; };
  const diffHTML = rows => rows.length ? `<ul class="diff">${rows.map(r => `<li class="${r.d > 0 ? "up" : "down"}${r.key ? " key" : ""}">${r.d > 0 ? "+" : ""}${r.d} ${esc(statName(r.k))}</li>`).join("")}</ul>` : `<p class="muted small">No stat difference.</p>`;

  /* ---------------- WoW-style tooltip ---------------- */
  const qcol = q => D.QCOLOR[String(q || "").toUpperCase()] || "#fff";
  function tipHTML(it, extra) {
    if (!it) return "";
    const L = [];
    L.push(`<div class="t-name" style="color:${qcol(it.quality)}">${esc(it.name || "Item " + it.id)}</div>`);
    if (it.level) L.push(`<div class="t-gold">Item Level ${it.level}</div>`);
    if (it.bind) L.push(`<div>${esc(it.bind)}</div>`);
    if (it.unique) L.push(`<div>${esc(it.unique)}</div>`);
    if (it.slot || it.kind) L.push(`<div class="t-row"><span>${esc(it.slot || "")}</span><span>${esc(it.kind && it.kind !== "Miscellaneous" ? it.kind : "")}</span></div>`);
    if (it.weapon) L.push(`<div class="t-row"><span>${esc(it.weapon.damage || "")}</span><span>${esc(it.weapon.speed || "")}</span></div><div>${esc(it.weapon.dps || "")}</div>`);
    if (it.armor) L.push(`<div>${it.armor} Armor</div>`);
    (it.stats || []).forEach(s => L.push(`<div${s.neg ? ' class="t-red"' : ""}>${esc(s.d || ((s.v > 0 ? "+" : "") + s.v + " " + statName(s.t)))}</div>`));
    (it.enchants || []).forEach(e => L.push(`<div class="t-green">${esc(e.d)}</div>`));
    if (it.durability) L.push(`<div>${esc(it.durability)}</div>`);
    if (it.req) L.push(`<div>Requires Level ${it.req}</div>`);
    (it.spells || []).forEach(s => L.push(`<div class="t-green">${esc(s)}</div>`));
    if (it.set) {
      L.push(`<div class="t-set">${esc(it.set.name || "")}</div>`);
      (it.set.items || []).forEach(x => L.push(`<div class="t-setitem${x.on ? " on" : ""}">  ${esc(x.n)}</div>`));
      (it.set.effects || []).forEach(x => L.push(`<div class="${x.on ? "t-green" : "t-grey"}">${esc(x.d)}</div>`));
    }
    if (it.desc) L.push(`<div class="t-desc">"${esc(it.desc)}"</div>`);
    if (it.missing) L.push(`<div class="t-grey">Blizzard has no details for this item yet.</div>`);
    if (extra) L.push(extra);
    return L.join("");
  }
  const tip = $("#tip");
  function showTip(html, ev) { if (!html) return; tip.innerHTML = html; tip.hidden = false; moveTip(ev); }
  function moveTip(ev) {
    if (tip.hidden || !ev) return;
    const pad = 16, w = tip.offsetWidth, h = tip.offsetHeight;
    let x = ev.clientX + pad, y = ev.clientY + pad;
    if (x + w > innerWidth - 8) x = ev.clientX - w - pad;
    if (y + h > innerHeight - 8) y = Math.max(8, innerHeight - h - 8);
    tip.style.left = Math.max(8, x) + "px"; tip.style.top = y + "px";
  }
  const hideTip = () => { tip.hidden = true; };
  document.addEventListener("mousemove", moveTip);
  document.addEventListener("scroll", hideTip, true);
  // anything with data-item shows that item's tooltip on hover
  document.addEventListener("mouseover", ev => {
    const el = ev.target.closest("[data-item]");
    if (!el) return;
    const id = +el.dataset.item;
    const it = el.dataset.at && G.char ? itemAt(el.dataset.at) : ITEMS.get(id);
    showTip(it ? tipHTML(it, el.dataset.tipnote ? `<div class="t-note">${esc(el.dataset.tipnote)}</div>` : "") : `<div class="t-grey">Loading item…</div>`, ev);
    if (!it && id) ensureItems([id]).then(() => { if (!tip.hidden) showTip(tipHTML(ITEMS.get(id)), ev); });
  });
  document.addEventListener("mouseout", ev => { if (ev.target.closest("[data-item]") && !ev.relatedTarget?.closest?.("[data-item]")) hideTip(); });

  const iconURL = (id, fallback) => { const it = ITEMS.get(id); const u = (it && it.icon) || fallback; return u && ICON_OK.test(u) ? u : ""; };
  const itemLink = (id, name, q) => `<a class="itl" href="${WH(id)}" target="_blank" rel="noopener" data-item="${+id}" style="color:${qcol(q || (ITEMS.get(id) || {}).quality)}">[${esc(name || (ITEMS.get(id) || {}).name || "Item " + id)}]</a>`;

  /* ================= VIEW SWITCHING ================= */
  const SHORT = { Shoulders: "Shldr", Trinket: "Trink", Finger: "Ring", "Main Hand": "Main", "Off Hand": "Off", Ranged: "Rngd", Tabard: "Tabrd" };
  const VIEWS = ["reports", "gear", "logger"];
  let started = {};
  function go(view, arg, push = true) {
    if (!VIEWS.includes(view)) view = "reports";
    VIEWS.forEach(v => { $("#v-" + v).hidden = v !== view; });
    $$("#psTabs button").forEach(b => b.setAttribute("aria-selected", b.dataset.v === view));
    if (push) history.replaceState(null, "", "#" + view + (arg ? "/" + arg : ""));
    hideTip();
    if (view === "reports") startReports(arg);
    if (view === "gear") startGear(arg);
    if (view === "logger" && !started.logger) { started.logger = 1; loadSessions(); }
  }

  /* ================= RAID REPORTS ================= */
  let REP = null, FIGHT = undefined;
  async function startReports(code) {
    if (!started.reports) { started.reports = 1; await loadReports(false); }
    if (code && (!REP || REP.code !== code)) openReport(code);
  }
  async function loadReports(force) {
    const box = $("#reports");
    if (!INFO.wcl) {
      box.innerHTML = `<p class="muted">Warcraft Logs isn't connected yet.</p><p class="small muted">${INFO.is_officer ? "Add the Warcraft Logs API keys and the guild's page in Admin → Settings." : "An officer needs to connect it in the admin Settings."}</p>`;
      return;
    }
    if (INFO.guild_url) $("#wclLink").innerHTML = `<a href="${esc(INFO.guild_url)}" target="_blank" rel="noopener">Guild page on Warcraft Logs ↗</a>`;
    try {
      const list = await API.reports(force) || [];
      box.innerHTML = list.length ? list.map(r => `<button class="ps-item" data-code="${esc(r.code)}"><b>${esc(r.title || r.code)}</b>
          <span class="muted">${esc((r.zone && r.zone.name) || "")}${r.zone && r.zone.name ? " · " : ""}${fmtDate(r.startTime)} · ${fmtDur((r.endTime || r.startTime) - r.startTime)}</span>
          <span class="muted small">${esc(r.owner && r.owner.name ? "logged by " + r.owner.name : "")}</span></button>`).join("")
        : `<p class="muted">No reports uploaded for the guild yet.</p>`;
      $$("#reports .ps-item").forEach(b => b.addEventListener("click", () => openReport(b.dataset.code)));
      markActiveReport();
    } catch (e) { box.innerHTML = `<p class="msg err">${esc(e.message)}</p>`; }
  }
  const markActiveReport = () => $$("#reports .ps-item").forEach(b => b.classList.toggle("on", !!REP && b.dataset.code === REP.code));

  async function openReport(code) {
    const box = $("#report");
    box.innerHTML = `<div class="rp-card"><p class="muted">Loading report…</p></div>`;
    history.replaceState(null, "", "#reports/" + code);
    try { REP = await API.report(code); } catch (e) { box.innerHTML = `<div class="rp-card"><p class="msg err">${esc(e.message)}</p></div>`; return; }
    markActiveReport();
    const fights = REP.fights || [];
    const kills = fights.filter(f => f.kill).length;
    box.innerHTML = `<div class="rp-card ps-rhead">
        <div><h2>${esc(REP.title || code)}</h2><p class="muted">${esc((REP.zone && REP.zone.name) || "")} · ${fmtDate(REP.startTime)} · ${fmtDur(REP.endTime - REP.startTime)} · ${kills} kill${kills === 1 ? "" : "s"}, ${fights.length - kills} wipe${fights.length - kills === 1 ? "" : "s"}</p></div>
        <a class="btn sm" href="${esc((INFO.site || "https://forever.warcraftlogs.com") + "/reports/" + encodeURIComponent(code))}" target="_blank" rel="noopener">Open on Warcraft Logs ↗</a>
      </div>
      <div class="ps-fights" id="fights"><button class="chip on" data-f="">All bosses</button>${fights.map(f =>
        `<button class="chip ${f.kill ? "kill" : "wipe"}" data-f="${f.id}" title="${f.kill ? "Kill" : "Wipe" + (f.fightPercentage != null ? " at " + (f.fightPercentage / 100).toFixed(1) + "%" : "")}">${esc(f.name)} <small>${fmtDur(f.endTime - f.startTime)}${f.kill ? "" : " ✕"}</small></button>`).join("")}</div>
      <div id="fightBody"></div>`;
    $$("#fights .chip").forEach(b => b.addEventListener("click", () => { $$("#fights .chip").forEach(x => x.classList.toggle("on", x === b)); openFight(b.dataset.f ? +b.dataset.f : null); }));
    openFight(null);
  }

  async function openFight(fid) {
    FIGHT = fid;
    const body = $("#fightBody");
    body.innerHTML = `<div class="rp-card"><p class="muted">Loading ${fid ? "fight" : "all boss fights"}…</p></div>`;
    let d; try { d = await API.fight(REP.code, fid); } catch (e) { body.innerHTML = `<div class="rp-card"><p class="msg err">${esc(e.message)}</p></div>`; return; }
    if (FIGHT !== fid) return;
    const pct = {};
    [d.dps, d.hps].forEach((rk, i) => (rk || []).forEach(f => Object.values(f.roles || {}).forEach(role => (role.characters || []).forEach(c => {
      pct[(i ? "h:" : "d:") + c.name] = c.rankPercent ?? c.bracketPercent;
    }))));
    const secs = (d.dmg && d.dmg.totalTime || d.heal && d.heal.totalTime || 1) / 1000;
    body.innerHTML = `<div class="ps-tables">${table("Damage done", "DPS", d.dmg, "d:", pct, secs)}${table("Healing", "HPS", d.heal, "h:", pct, secs)}</div>${deaths(d.deaths)}
      ${fid ? "" : `<p class="muted small">Parse percentiles are per boss — pick a boss above to see them.</p>`}`;
    $$("#fightBody .who").forEach(a => a.addEventListener("click", e => { e.preventDefault(); openPlayer(a.dataset.name); }));
  }
  function table(title, unit, t, pre, pct, secs) {
    const rows = ((t && t.entries) || []).slice().sort((a, b) => b.total - a.total);
    if (!rows.length) return `<div class="rp-card"><h2>${title}</h2><p class="muted">Nothing recorded.</p></div>`;
    const top = rows[0].total || 1, sum = rows.reduce((s, r) => s + (r.total || 0), 0);
    return `<div class="rp-card"><h2>${title} <span class="muted small">${fmtNum(sum)} total</span></h2><div class="ps-rows">${rows.map((r, i) => {
      const p = pct[pre + r.name], col = SP.classColor(r.type), spec = (r.icon || "").split("-")[1] || "";
      return `<div class="ps-row" style="--cc:${col}"><span class="rk">${i + 1}</span>
        <span class="pp" style="color:${D.parseColor(p)}" title="${p != null ? "Parse: " + Math.round(p) + "th percentile" : "No parse for this view"}">${p != null ? Math.floor(p) : "–"}</span>
        <a class="who" href="#" data-name="${esc(r.name)}" title="${esc(spec ? spec + " " : "")}${esc(r.type || "")} · open gear">${SP.emblem(r.type, 16)}${esc(r.name)}</a>
        <span class="ps-bar"><i style="width:${(r.total / top * 100).toFixed(1)}%"></i></span>
        <b>${fmtNum(r.total / secs)}</b><span class="muted small">${fmtNum(r.total)}</span></div>`;
    }).join("")}</div><p class="muted small">${unit} uses fight time · parse colors: <span style="color:#e5cc80">100</span> <span style="color:#e268a8">99</span> <span style="color:#ff8000">95+</span> <span style="color:#a335ee">75+</span> <span style="color:#0070ff">50+</span> <span style="color:#1eff00">25+</span> <span style="color:#9d9d9d">&lt;25</span></p></div>`;
  }
  function deaths(t) {
    const rows = ((t && t.entries) || []).slice().sort((a, b) => (a.timestamp || 0) - (b.timestamp || 0));
    return `<div class="rp-card"><h2>Deaths <span class="muted small">${rows.length}</span></h2>${rows.length ? `<div class="ps-deaths">${rows.map(r =>
      `<div style="--cc:${SP.classColor(r.type)}"><b>${esc(r.name)}</b><span class="muted">${r.timestamp != null && REP ? fmtDur(r.timestamp - (REP.fights.find(f => f.id === FIGHT) || { startTime: 0 }).startTime) : ""}</span><span>${esc(r.killingBlow || r.ability || "")}</span></div>`).join("")}</div>` : `<p class="muted">Nobody died. 🎉</p>`}</div>`;
  }
  async function openPlayer(name) {
    await loadRoster();
    const n = (name || "").toLowerCase();
    const c = ROSTER.find(r => (r.name || "").toLowerCase().split(" ")[0] === n) || ROSTER.find(r => (r.name || "").toLowerCase().startsWith(n));
    if (!c) return toast(`${name} hasn't linked a WoW Forever character on the site yet.`, 4000);
    go("gear", c.id);
  }

  /* ================= GEAR & UPGRADES ================= */
  const G = { char: null, cls: null, spec: null, rows: [], role: "caster", sel: null };
  let rosterP = null;
  const loadRoster = () => rosterP || (rosterP = Promise.resolve(API.roster()).then(r => (ROSTER = r || [])).catch(e => { rosterP = null; throw e; }));
  async function startGear(cid) {
    if (!started.gear) {
      started.gear = 1;
      try { ENCHANTS = await API.enchants(); } catch (e) { ENCHANTS = []; }
      $("#charPick").addEventListener("change", e => go("gear", e.target.value));
      $("#specPick").addEventListener("change", e => { try { localStorage.setItem("sp.spec." + G.char.id, e.target.value); } catch (x) {} setSpec(e.target.value); });
      $("#gearRefresh").addEventListener("click", () => G.char && openChar(G.char.id, true));
    }
    try { await loadRoster(); } catch (e) { $("#charWin").innerHTML = `<div class="rp-card"><p class="msg err">${esc(e.message)}</p></div>`; return; }
    if (!ROSTER.length) {
      $("#charPick").innerHTML = "";
      $("#charWin").innerHTML = `<div class="rp-card"><h2>No characters yet</h2><p>Members link their WoW Forever characters under <a href="admin.html#me">My Account</a>. Once linked, their gear shows up here.</p></div>`;
      return;
    }
    $("#charPick").innerHTML = ROSTER.map(r => `<option value="${esc(r.id)}">${esc(r.name)}${r.level ? " · " + r.level : ""} ${esc(r.class || "")}${r.mine ? " (you)" : " — " + esc(r.member)}</option>`).join("");
    const want = cid && ROSTER.find(r => r.id === cid) ? cid : (G.char ? G.char.id : ROSTER[0].id);
    $("#charPick").value = want;
    if (!G.char || G.char.id !== want) openChar(want, false);
  }
  async function openChar(cid, force) {
    $("#gearNote").textContent = force ? "Asking Blizzard for the latest gear…" : "";
    if (!G.char || G.char.id !== cid) $("#charWin").innerHTML = `<div class="rp-card"><p class="muted">Loading gear…</p></div>`;
    let g; try { g = await API.gear(cid, force); } catch (e) { $("#charWin").innerHTML = `<div class="rp-card"><p class="msg err">${esc(e.message)}</p></div>`; return; }
    G.char = g; G.sel = null;
    history.replaceState(null, "", "#gear/" + cid);
    $("#gearNote").textContent = (g.error ? g.error + " " : "") + (g.items_at ? "Gear from " + new Date(g.items_at).toLocaleString([], { month: "short", day: "numeric", hour: "numeric", minute: "2-digit" }) : "");
    Object.entries(g.icons || {}).forEach(([id, u]) => { const x = ITEMS.get(+id); if (x && !x.icon) x.icon = u; });
    const specs = D.SPECS[g.class] || [];
    $("#specPick").innerHTML = specs.map(([k, n]) => `<option value="${k}">${n}</option>`).join("");
    let sp = null; try { sp = localStorage.getItem("sp.spec." + cid); } catch (e) {}
    if (!specs.some(s => s[0] === sp)) sp = specs[0] && specs[0][0];
    $("#specPick").value = sp || "";
    await setSpec(sp);
  }
  async function setSpec(spec) {
    const g = G.char; G.cls = (g.class || "").toLowerCase(); G.spec = spec;
    G.role = D.ROLE[G.cls + ":" + spec] || "caster";
    G.rows = spec ? await bisRows(G.cls, spec).catch(() => []) : [];
    drawChar(); drawPanel(); drawSummary();
    const ids = [...(g.items || []).map(i => i.id), ...G.rows.map(r => r.item_id)];
    ensureItems(ids, () => { drawChar(); drawPanel(); drawSummary(); });
  }
  const itemAt = at => {
    const eqp = (G.char && G.char.items || []).find(i => i.at === at); if (!eqp) return null;
    const info = ITEMS.get(eqp.id) || {};
    return Object.assign({}, info, eqp, { icon: eqp.icon || info.icon || (G.char.icons || {})[eqp.id] });
  };
  const isTwoHand = it => !!it && (/TWOHWEAPON/.test(it.slot_type || "") || /two-hand/i.test(it.slot || "") || /staff|polearm|two-handed/i.test(it.kind || ""));
  const listFor = slot => G.rows.filter(r => r.slot === slot);

  // the BiS slot a window slot compares against, and the candidate list
  function slotPlan(at) {
    const def = D.SLOTS.find(s => s[0] === at); let bis = def[2];
    if (!bis) return { bis: null, list: [] };
    const cur = itemAt(at), main = itemAt("MAIN_HAND");
    if (at === "MAIN_HAND") bis = isTwoHand(cur) || (!cur && !listFor("Main Hand").length) || (!listFor("Main Hand").length && listFor("Two-Hand").length) ? "Two-Hand" : "Main Hand";
    if (at === "OFF_HAND" && isTwoHand(main)) return { bis: "Off Hand", list: [], note: "Using a two-handed weapon." };
    if (at === "RANGED" && D.RELIC_CLASSES.includes(G.char.class)) bis = "Relic";
    let list = listFor(bis);
    const other = { FINGER_1: "FINGER_2", FINGER_2: "FINGER_1", TRINKET_1: "TRINKET_2", TRINKET_2: "TRINKET_1" }[at];
    if (other) { const o = itemAt(other); if (o && (!cur || o.id !== cur.id)) list = list.filter(r => r.item_id !== o.id); }
    return { bis, list, cur };
  }
  // where the equipped item sits in the list → next step up and the best
  function upgrade(at) {
    const p = slotPlan(at); if (!p.bis || !p.list.length) return Object.assign(p, { state: p.bis ? "nolist" : "none" });
    const { list, cur } = p, best = list[0];
    const pos = cur ? list.findIndex(r => r.item_id === cur.id) : -1;
    if (pos === 0) return Object.assign(p, { state: "bis", best, pos });
    let next = null;
    if (pos > 0) next = list[pos - 1];
    else {
      const lvl = cur ? cur.level || 0 : 0;
      const steps = ["BUDGET", "PRE", "P1"].map(t => list.find(r => r.tier === t)).filter(Boolean);
      next = steps.find(r => { const it = ITEMS.get(r.item_id); return !cur || !it || !it.level || it.level > lvl; }) || null;
      if (!next && cur) return Object.assign(p, { state: "offlist", best, pos });
    }
    // path: next, then each better tier's top pick, ending at BiS
    const path = [next];
    ["PRE", "P1"].forEach(t => { const r = list.find(x => x.tier === t); if (r && TIER_ORDER[t] < TIER_ORDER[path[path.length - 1].tier] && !path.includes(r)) path.push(r); });
    if (path[path.length - 1] !== best && !path.includes(best)) path.push(best);
    return Object.assign(p, { state: "up", best, next, path, pos });
  }
  function enchantCheck(at) {
    const p = slotPlan(at), cur = p.cur; if (!cur || !p.bis) return null;
    let slot = p.bis === "Relic" ? null : p.bis; if (!slot) return null;
    if (at === "OFF_HAND" && !/SHIELD|WEAPON/.test(cur.slot_type || "") && !/shield/i.test(cur.kind || "")) return null;
    const rec = ENCHANTS.find(e => e.role === G.role && e.slot === slot) || null;
    const perm = (cur.enchants || []).find(e => !e.slot || e.slot === "PERMANENT");
    const must = ["Back", "Chest", "Wrist", "Feet", "Main Hand", "Two-Hand"].includes(slot);
    if (!rec && !must && !perm) return null;
    if (!ENCHANTS.length && !perm && !must) return null;
    let ok = false; if (rec && perm) { try { ok = new RegExp(rec.match || rec.name, "i").test(perm.d); } catch (e) { ok = false; } }
    const state = perm ? (rec ? (ok ? "ok" : "other") : "ok") : "missing";
    return { state, rec, perm };
  }

  function slotHTML(def) {
    const [at, label] = def, it = itemAt(at), u = def[2] ? upgrade(at) : null, en = enchantCheck(at);
    const icon = it ? iconURL(it.id, it.icon) : "";
    const badge = !u ? "" : u.state === "bis" ? `<span class="cw-b bis" title="Best in slot">★</span>` : u.state === "up" ? `<span class="cw-b up" title="Upgrade available">▲</span>` : "";
    const eb = en && en.state !== "ok" ? `<span class="cw-e ${en.state}" title="${en.state === "missing" ? "No enchant" : "Not the recommended enchant"}"></span>` : "";
    return `<button class="cw-slot${it ? "" : " empty"}${G.sel === at ? " sel" : ""}" data-at="${at}" ${it ? `data-item="${it.id}"` : ""} style="--q:${it ? qcol(it.quality) : "#3a2a1a"}" aria-label="${esc(label)}${it ? ": " + esc(it.name) : " (empty)"}">
      ${icon ? `<img src="${esc(icon)}" alt="" loading="lazy">` : `<span class="cw-ph">${it ? esc((it.name || "?")[0]) : esc(SHORT[label] || label)}</span>`}${badge}${eb}</button>`;
  }
  function drawChar() {
    const g = G.char; if (!g) return;
    const L = D.SLOTS.filter(s => s[3] === "L"), R = D.SLOTS.filter(s => s[3] === "R"), B = D.SLOTS.filter(s => s[3] === "B");
    const model = [g.main_url, g.inset_url].find(u => u && ICON_OK.test(u));
    const specName = ((D.SPECS[g.class] || []).find(s => s[0] === G.spec) || [, ""])[1];
    $("#charWin").innerHTML = `<div class="cw" style="--cc:${SP.classColor(g.class)}">
      <div class="cw-title">${g.avatar_url && ICON_OK.test(g.avatar_url) ? `<img class="cw-av" src="${esc(g.avatar_url)}" alt="">` : `<span class="cw-av em">${SP.emblem(g.class, 34)}</span>`}
        <div><b>${esc(g.name || "Character")}</b><small>Level ${g.level || "?"} ${esc(g.race || "")} <span style="color:var(--cc)">${esc(specName)} ${esc(g.class || "")}</span>${g.guild ? ` · &lt;${esc(g.guild)}&gt;` : ""}</small></div>
        ${g.item_level ? `<span class="cw-il" title="Average item level">${g.item_level}<small>ilvl</small></span>` : ""}</div>
      <div class="cw-body">
        <div class="cw-col">${L.map(slotHTML).join("")}</div>
        <div class="cw-model">${model ? `<img src="${esc(model)}" alt="">` : `<div class="cw-em">${SP.emblem(g.class, 120)}</div>`}</div>
        <div class="cw-col">${R.map(slotHTML).join("")}</div>
      </div>
      <div class="cw-bottom">${B.map(slotHTML).join("")}</div>
      <div class="cw-legend"><span><b class="lg-bis">★</b> best in slot</span><span><b class="lg-up">▲</b> upgrade on the list</span><span><i class="lg-miss"></i> no enchant</span><span><i class="lg-other"></i> not the suggested enchant</span></div>
      ${g.items && !g.items.length ? `<p class="muted small" style="text-align:center">No gear from Blizzard yet — log out in game, then press Refresh gear.</p>` : ""}
    </div>`;
    $$("#charWin .cw-slot").forEach(b => b.addEventListener("click", () => { G.sel = b.dataset.at; drawChar(); drawPanel(); if (innerWidth < 1000) $("#slotPanel").scrollIntoView({ behavior: "smooth" }); }));
  }

  function candHTML(r, cur, label) {
    const it = ITEMS.get(r.item_id);
    const icon = iconURL(r.item_id);
    return `<div class="cand"><div class="cand-h">${icon ? `<img src="${esc(icon)}" alt="" data-item="${r.item_id}">` : ""}<div>
        <small>${esc(label || TIER_NAME[r.tier])}${r.rank > 1 ? " · option " + r.rank : ""}</small>
        ${itemLink(r.item_id, r.name, it && it.quality)}${it && it.level ? ` <span class="muted small">ilvl ${it.level}</span>` : ""}
        <div class="muted small">${esc(r.source || "")} · <a href="${WH(r.item_id)}" target="_blank" rel="noopener">Wowhead ↗</a></div></div></div>
      ${it ? diffHTML(diffRows(statBase(cur), it, G.role)) : `<p class="muted small">Loading stats…</p>`}</div>`;
  }
  function drawPanel() {
    const box = $("#slotPanel"), at = G.sel;
    if (!at || !G.char) { box.innerHTML = `<h2>Slot details</h2><p class="muted">Hover a slot to see the item. Click it for the upgrade path, stat differences and enchant check.</p>`; return; }
    const def = D.SLOTS.find(s => s[0] === at), cur = itemAt(at), u = def[2] ? upgrade(at) : null, en = enchantCheck(at);
    let h = `<h2>${esc(def[1])}${u && u.bis && u.bis !== def[1] ? ` <span class="muted small">(${esc(u.bis)} list)</span>` : ""}</h2>`;
    h += cur ? `<div class="cur">${iconURL(cur.id, cur.icon) ? `<img src="${esc(iconURL(cur.id, cur.icon))}" alt="">` : ""}<div><small>Equipped</small>${itemLink(cur.id, cur.name, cur.quality)}${cur.level ? ` <span class="muted small">ilvl ${cur.level}</span>` : ""}
        <div class="small"><a href="${WH(cur.id)}" target="_blank" rel="noopener">Wowhead ↗</a></div></div></div>` : `<p class="muted">Nothing equipped here.</p>`;
    if (en) {
      const recTxt = en.rec ? `<a href="${WH_SEARCH(en.rec.name)}" target="_blank" rel="noopener">${esc(en.rec.name)}</a>${en.rec.effect ? ` <span class="muted">(${esc(en.rec.effect)})</span>` : ""}` : "";
      h += `<div class="ench ${en.state}"><b>${en.state === "ok" ? "✓ Enchanted" : en.state === "other" ? "◐ Different enchant" : "✕ No enchant"}</b>
        ${en.perm ? `<div class="t-green small">${esc(en.perm.d)}</div>` : ""}
        ${en.rec && en.state !== "ok" ? `<div class="small">Suggested: ${recTxt}${en.rec.source ? ` · ${esc(en.rec.source)}` : ""}</div>` : en.rec ? `<div class="small muted">Matches the suggested ${esc(en.rec.name)}.</div>` : ""}</div>`;
    }
    if (!u || u.state === "none") h += "";
    else if (u.note) h += `<p class="muted">${esc(u.note)}</p>`;
    else if (u.state === "nolist") h += `<p class="muted">No ${esc(u.bis)} list for ${esc(specLabel())} yet.${INFO.can_edit_bis ? "" : " Ask a raid officer to add one."}</p>`;
    else if (u.state === "bis") h += `<div class="isbis">★ Best in slot for ${esc(specLabel())}</div>`;
    else if (u.state === "offlist") h += `<p class="muted">What you're wearing isn't on the ${esc(u.bis)} list and is a higher item level than its pre-raid picks. The top pick:</p>${candHTML(u.best, cur, "Best in slot")}`;
    else {
      h += `<h3>Upgrade path</h3>` + u.path.map((r, i) => candHTML(r, cur, i === u.path.length - 1 && r === u.best ? "Best in slot · " + TIER_NAME[r.tier] : i === 0 ? "Next upgrade · " + TIER_NAME[r.tier] : TIER_NAME[r.tier])).join("");
    }
    if (u && u.list && u.list.length > 1) {
      h += `<details class="alts"><summary>Whole ${esc(u.bis)} list (${u.list.length})</summary>${["P1", "PRE", "BUDGET"].map(t => {
        const rows = u.list.filter(r => r.tier === t); if (!rows.length) return "";
        return `<div class="alt-t">${TIER_NAME[t]}</div>` + rows.map(r => `<div class="alt">${r.item_id === (cur && cur.id) ? "➤ " : ""}${itemLink(r.item_id, r.name)} <span class="muted small">${esc(r.source || "")}</span></div>`).join("");
      }).join("")}</details>`;
    }
    if (INFO.can_edit_bis && u && u.bis) h += `<p><button class="btn sm" id="editList">Edit ${esc(u.bis)} list</button></p><div id="editor"></div>`;
    box.innerHTML = h;
    const eb = $("#editList"); eb && eb.addEventListener("click", () => editor(u.bis));
  }
  const specLabel = () => (((D.SPECS[G.char.class] || []).find(s => s[0] === G.spec) || [, ""])[1] + " " + (G.char.class || "")).trim();

  function drawSummary() {
    const box = $("#gearSummary"); if (!G.char) { box.hidden = true; return; }
    const rows = D.SLOTS.filter(s => s[2]).map(def => ({ def, u: upgrade(def[0]), en: enchantCheck(def[0]), cur: itemAt(def[0]) }))
      .filter(r => r.u.bis && !r.u.note);
    const bis = rows.filter(r => r.u.state === "bis").length, ups = rows.filter(r => r.u.state === "up"), miss = rows.filter(r => r.en && r.en.state !== "ok");
    box.hidden = false;
    box.innerHTML = `<h2>Upgrade checklist · ${esc(specLabel())}</h2>
      <div class="rp-stats"><div><small>Best in slot</small><b>${bis} / ${rows.length}</b></div><div><small>Slots with upgrades</small><b>${ups.length}</b></div><div><small>Enchants to fix</small><b class="${miss.length ? "warn" : ""}">${miss.length}</b></div></div>
      <div class="ps-check">${rows.map(({ def, u, en, cur }) => `<div class="chk" data-at="${def[0]}">
        <span class="sl">${esc(def[1])}</span>
        <span>${cur ? itemLink(cur.id, cur.name, cur.quality) : '<span class="muted">empty</span>'}</span>
        <span>${u.state === "bis" ? '<b class="lg-bis">★ BiS</b>' : u.state === "up" ? "→ " + itemLink(u.next.item_id, u.next.name) : u.state === "nolist" ? '<span class="muted">no list</span>' : u.state === "offlist" ? '<span class="muted">above list</span>' : ""}</span>
        <span>${en ? (en.state === "ok" ? '<span class="ok">✓</span>' : `<span class="${en.state}">${en.state === "missing" ? "✕ enchant" : "◐ enchant"}</span>`) : ""}</span></div>`).join("")}</div>`;
    $$("#gearSummary .chk .sl").forEach(s => s.addEventListener("click", () => { G.sel = s.parentNode.dataset.at; drawChar(); drawPanel(); $("#charWin").scrollIntoView({ behavior: "smooth" }); }));
  }

  /* ---- officers: edit a slot's list ---- */
  function editor(slot) {
    const box = $("#editor"), rows = listFor(slot);
    const row = r => `<div class="ed-row" data-id="${r.id || ""}"><select class="inp t">${["P1", "PRE", "BUDGET"].map(t => `<option${r.tier === t ? " selected" : ""}>${t}</option>`).join("")}</select>
      <input class="inp r" type="number" min="1" max="9" value="${r.rank || 1}" title="Order within the tier (1 = best)">
      <input class="inp i" type="number" min="1" value="${r.item_id || ""}" placeholder="Item ID" title="The number in the Wowhead link, item=12345">
      <input class="inp n" value="${esc(r.name || "")}" placeholder="Item name"><input class="inp s" value="${esc(r.source || "")}" placeholder="Where it drops">
      <button class="btn sm save">Save</button>${r.id ? '<button class="btn sm danger del">✕</button>' : ""}</div>`;
    box.innerHTML = `<div class="ed">${rows.map(row).join("")}${row({ tier: "PRE", rank: rows.length + 1 })}<p class="muted small">Changes apply to everyone viewing ${esc(specLabel())}.</p></div>`;
    $$("#editor .ed-row").forEach(el => {
      el.querySelector(".save").addEventListener("click", async () => {
        const r = { id: +el.dataset.id || null, class: G.cls, spec: G.spec, slot, tier: el.querySelector(".t").value, rank: +el.querySelector(".r").value || 1,
          item_id: +el.querySelector(".i").value, name: el.querySelector(".n").value.trim(), source: el.querySelector(".s").value.trim() };
        if (!r.item_id || !r.name) return toast("Add the item ID and name");
        try { await API.saveBis(r); BIS.delete(G.cls + ":" + G.spec); await setSpec(G.spec); toast("Saved"); editor(slot); } catch (e) { toast(e.message, 5000); }
      });
      const d = el.querySelector(".del");
      d && d.addEventListener("click", async () => {
        if (!d.dataset.armed) { d.dataset.armed = 1; d.textContent = "Sure?"; return; }
        try { await API.deleteBis(+el.dataset.id); BIS.delete(G.cls + ":" + G.spec); await setSpec(G.spec); editor(slot); } catch (e) { toast(e.message, 5000); }
      });
    });
  }

  /* ================= RAID LOGGER ================= */
  async function loadSessions() {
    const box = $("#sessions");
    if (demo) { box.innerHTML = `<p class="muted">Raid Logger history needs the site's database; it isn't available in demo mode.</p>`; return; }
    try {
      const list = await API.sessions();
      box.innerHTML = list.length ? list.map(s => `<button class="ps-item" data-id="${esc(s.id)}"><b>${esc(s.archive_name || s.zone || "Raid")}</b>
        <span class="muted">${fmtDate(Date.parse(s.started_at))} · ${(s.raid_pulls && s.raid_pulls[0] && s.raid_pulls[0].count) || 0} pulls · ${(s.raid_loot && s.raid_loot[0] && s.raid_loot[0].count) || 0} drops</span></button>`).join("")
        : `<p class="muted">No raids recorded yet. See Admin → Raid nights to set up the Raid Logger.</p>`;
      $$("#sessions .ps-item").forEach(b => b.addEventListener("click", () => { $$("#sessions .ps-item").forEach(x => x.classList.toggle("on", x === b)); openSession(list.find(s => s.id === b.dataset.id)); }));
    } catch (e) { box.innerHTML = `<p class="msg err">${esc(e.message)}</p>`; }
  }
  async function openSession(s) {
    const box = $("#session");
    box.innerHTML = `<div class="rp-card"><p class="muted">Loading…</p></div>`;
    try {
      const [pulls, loot] = await Promise.all([API.pulls(s.id), API.loot(s.id)]);
      const t0 = Date.parse(s.started_at);
      ensureItems(loot.map(l => l.item_id).filter(Boolean));
      box.innerHTML = `<div class="rp-card"><h2>${esc(s.archive_name || s.zone || "Raid")}</h2><p class="muted">${esc(s.zone || "")} · ${new Date(t0).toLocaleString([], { weekday: "short", month: "short", day: "numeric", hour: "numeric", minute: "2-digit" })} · ${fmtDur(Date.parse(s.last_at) - t0)}</p></div>
        <div class="ps-tables"><div class="rp-card"><h2>Pulls <span class="muted small">${pulls.filter(p => p.success).length} kills / ${pulls.length}</span></h2>${pulls.length ? `<div class="ps-pulls">${pulls.map(p =>
          `<div class="${p.success ? "kill" : p.ended_at ? "wipe" : ""}"><b>${esc(p.name || "Boss")}</b><span>${p.ended_at ? fmtDur(Date.parse(p.ended_at) - Date.parse(p.started_at)) : "…"}</span><span>${p.success ? "Kill" : p.ended_at ? "Wipe" : "In progress"}</span><span class="muted small">+${fmtDur(Date.parse(p.started_at) - t0)}</span></div>`).join("")}</div>` : `<p class="muted">No boss pulls.</p>`}</div>
        <div class="rp-card"><h2>Loot <span class="muted small">${loot.length}</span></h2>${loot.length ? `<div class="ps-loot">${loot.map(l =>
          `<div>${l.item_id ? itemLink(l.item_id, l.item_name, l.quality) : `<span class="itl">[${esc(l.item_name || "Item")}]</span>`}<span class="muted small">${esc(l.player || "")}${l.boss ? " · " + esc(l.boss) : ""}</span></div>`).join("")}</div>` : `<p class="muted">No drops recorded.</p>`}</div></div>`;
    } catch (e) { box.innerHTML = `<div class="rp-card"><p class="msg err">${esc(e.message)}</p></div>`; }
  }

  /* ================= BOOT ================= */
  (async function boot() {
    demo = S.mode === "demo";
    let acc = null;
    try { acc = S.access ? await S.access() : null; } catch (e) {}
    $("#loading").hidden = true;
    if (acc) { $("#acctBtn").textContent = "My Account"; }
    const member = !!(acc && acc.active && acc.role_id);
    if (!member) {
      $("#gate").hidden = false;
      if (acc) $("#gateMsg").textContent = acc.active ? "Your account doesn't have a guild rank yet. Ask an officer to approve it." : "This account has been disabled.";
      else if (demo) $("#gateMsg").textContent = "Demo mode: sign in on the admin page (guildmaster / demo) to try this page.";
      return;
    }
    if (!demo) client = await S.client();
    try { INFO = await API.info() || {}; } catch (e) { INFO = {}; toast(e.message, 5000); }
    INFO.is_officer = (acc.permissions || []).includes("settings.manage");
    $("#psTabs").hidden = false;
    $$("#psTabs button").forEach(b => b.addEventListener("click", () => go(b.dataset.v)));
    const [view, arg] = (location.hash || "#reports").slice(1).split("/");
    go(view, arg, false);
  })();
})();
