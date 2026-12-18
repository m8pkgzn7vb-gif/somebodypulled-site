/* Generated from the page; edit here. */
(function () {
"use strict";
const $ = (s, r = document) => r.querySelector(s);
const $$ = (s, r = document) => [...r.querySelectorAll(s)];
const esc = s => String(s == null ? "" : s).replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const safeUrl = u => /^https:\/\//i.test(u || "") ? u : "#";
let C = null;

function toast(msg) { const t = $("#toast"); t.textContent = msg; t.classList.add("show"); clearTimeout(t._h); t._h = setTimeout(() => t.classList.remove("show"), 2800); }

/* ---------- tabs ---------- */
const tabs = $$("nav.tabs button");
function show(id, push = true) {
  if (!document.getElementById(id) || !$("#" + id).classList.contains("panel")) id = "welcome";
  tabs.forEach(b => b.setAttribute("aria-selected", b.dataset.tab === id));
  $$("section.panel").forEach(p => p.classList.toggle("active", p.id === id));
  $("nav.tabs").classList.remove("open"); $("#menuBtn").setAttribute("aria-expanded", "false");
  if (push) history.replaceState(null, "", "#" + id);
  window.scrollTo({ top: 0, behavior: "smooth" });
  if (id === "raids") animateBars();
}
tabs.forEach(b => b.addEventListener("click", () => show(b.dataset.tab)));
$("[data-go]").addEventListener("click", e => { e.preventDefault(); show("welcome"); });
$("#menuBtn").addEventListener("click", () => { const n = $("nav.tabs"); n.classList.toggle("open"); $("#menuBtn").setAttribute("aria-expanded", n.classList.contains("open")); });
$("#watchBtn").addEventListener("click", () => { show("welcome"); setTimeout(() => $("#stream").scrollIntoView({ behavior: "smooth", block: "center" }), 350); });

/* ---------- render ---------- */
function render() {
  $$("[data-t]").forEach(el => {
    const [sec, key] = el.dataset.t.split(".");
    el.textContent = (C[sec] || {})[key] ?? "";
  });
  document.title = `${C.general.guildName} · WoW Forever Guild`;
  const d = $("#discordBtn"); d.href = safeUrl(C.general.discordUrl); d.hidden = !C.general.discordUrl;

  $("#news").innerHTML = C.welcome.news.length ? C.welcome.news.map(n => `
    <div class="post"><div class="date">${esc(n.date)}</div><div><h3 class="cinzel">${esc(n.title)}</h3><p style="white-space:pre-line">${esc(n.body)}</p></div></div>`).join("")
    : `<p class="empty-note">No news yet.</p>`;

  const days = Object.fromEntries(SP.DAYS);
  $("#nights").innerHTML = C.raids.nights.map(n => `
    <div class="card night"><div class="day">${esc((days[n.day] || "?").slice(0, 3).toUpperCase())}</div>
    <div><div class="kicker">${esc(fmtTime(n.time))} · ${esc(n.length)}</div><h3>${esc(n.name)}</h3><p class="muted">${esc(n.note)}</p></div></div>`).join("")
    || `<p class="empty-note">Raid schedule coming soon.</p>`;
  $("#progress").innerHTML = C.raids.progress.map(p => {
    const k = +p.killed || 0, t = Math.max(+p.total || 1, 1);
    return `<div class="prog"><div class="row"><span>${esc(p.raid)}</span><span class="gold-text">${k}/${t}</span></div>
    <div class="bar-track"><div class="bar-fill" data-w="${Math.max(Math.min(k / t, 1) * 100, 2)}"></div></div></div>`; }).join("");
  $("#rules").innerHTML = C.raids.rules.map(r => `<li>${esc(r.text)}</li>`).join("");

  const label = { open: "OPEN", low: "LOW", closed: "CLOSED" };
  $("#recruit").innerHTML = C.join.recruitment.map(r => `<tr><td class="cinzel" style="font-size:15px">${esc(r.cls)}</td>
    <td><span class="status ${esc(r.status)}">${label[r.status] || esc(r.status)}</span></td></tr>`).join("");
  $("#clsSelect").innerHTML = `<option value="">Choose…</option>` + SP.CLASSES.map(c => `<option>${c}</option>`).join("");
  $("#applyForm").hidden = !C.join.formOpen; $("#formClosed").hidden = !!C.join.formOpen;

  $("#values").innerHTML = C.about.values.map(v => `<li>${esc(v.text)}</li>`).join("");
  $("#officers").innerHTML = C.about.officers.map(o => `
    <div class="card member"><div class="avatar">${esc((o.name || "?").replace(/[\[\]]/g, "").charAt(0) || "?")}</div>
    <h3>${esc(o.name)}</h3><div class="role">${esc(o.role)}</div><p class="muted">${esc(o.cls)}</p></div>`).join("");

  const items = C.accomplishments.items;
  const cats = ["All", ...new Set(items.map(a => a.cat).filter(Boolean))];
  $("#filters").innerHTML = cats.map((c, i) => `<button class="${i ? "" : "on"}" data-cat="${esc(c)}">${esc(c)}</button>`).join("");
  $("#timeline").innerHTML = items.map(a => `
    <div class="card ach ${a.upcoming ? "upcoming" : ""}" data-cat="${esc(a.cat)}">
     <div class="meta"><span class="kicker">${esc(a.date)}</span>${a.cat ? `<span class="tag">${esc(a.cat)}</span>` : ""}</div>
     <h3 style="margin-top:6px">${esc(a.title)}</h3><p>${esc(a.text)}</p></div>`).join("") || `<p class="empty-note">Our first entry is coming soon.</p>`;
  $$("#filters button").forEach(b => b.addEventListener("click", () => {
    $$("#filters button").forEach(x => x.classList.toggle("on", x === b));
    $$(".ach").forEach(a => (a.hidden = !(b.dataset.cat === "All" || a.dataset.cat === b.dataset.cat)));
  }));

  renderStream();
  renderRoster();
  tick();
}

/* ---------- roster ---------- */
let rView = "raid", rTeam = null, rClass = "All", rSearch = "";
$$("#rosterTabs button").forEach(b => b.addEventListener("click", () => {
  rView = b.dataset.v; $$("#rosterTabs button").forEach(x => x.classList.toggle("on", x === b));
  $("#rosterRaid").hidden = rView !== "raid"; $("#rosterGuild").hidden = rView !== "guild";
}));
function rankOrder() { const o = {}; C.roster.guildRanks.forEach((r, i) => (o[r.name] = i)); return o; }
function renderRoster() {
  const R = C.roster, byId = Object.fromEntries(R.members.map(m => [m.id, m]));
  R.teams.forEach(t => (t.size = Math.min(Math.max(Math.floor(+t.size) || 0, 0), 40)));  // bad saved sizes must not break the page
  if (!rTeam || !R.teams.find(t => t.id === rTeam)) rTeam = (R.teams[0] || {}).id;
  /* raid teams */
  const filled = t => (t.slots || []).filter(id => id && byId[id]).length;
  const team = R.teams.find(t => t.id === rTeam);
  let html = `<div class="team-pick">${R.teams.map(t => `<button data-t="${esc(t.id)}" class="${t.id === rTeam ? "on" : ""}">${esc(t.name)}<small>${filled(t)}/${t.size}</small></button>`).join("")}</div>`;
  if (team) {
    const ids = Array.from({ length: team.size }, (_, i) => (team.slots || [])[i] || null);
    const mem = ids.map(id => (id && byId[id]) || null);
    const rc = r => mem.filter(m => m && m.role === r).length;
    html += `<div class="card"><div class="team-head"><div><div class="kicker">${team.size}-player roster</div><h3 class="gold-text">${esc(team.name)}</h3>
      ${team.note ? `<p class="muted" style="margin:4px 0 0">${esc(team.note)}</p>` : ""}</div>
      <div class="role-counts">${SP.ROLES.map(r => `<span title="${r}">${SP.roleIcon(r, 16)} ${rc(r)}</span>`).join("")}<span>${filled(team)}/${team.size}</span></div></div>
      <div class="groups">${Array.from({ length: Math.ceil(team.size / 5) }, (_, g) => `<div class="rgrp"><div class="rgrp-h">Group ${g + 1}</div>${
        mem.slice(g * 5, g * 5 + 5).map(m => m ? `<div class="slot" style="--cc:${SP.classColor(m.cls)}">${SP.emblem(m.cls, 22)}<span class="nm">${esc(m.name)}</span>${SP.roleIcon(m.role, 15)}</div>`
          : `<div class="slot empty">Open spot</div>`).join("")}</div>`).join("")}</div></div>`;
  }
  $("#rosterRaid").innerHTML = html;
  $$("#rosterRaid .team-pick button").forEach(b => b.addEventListener("click", () => { rTeam = b.dataset.t; renderRoster(); }));
  /* guild roster */
  const ro = rankOrder();
  const counts = SP.CLASSES.map(c => [c, R.members.filter(m => m.cls === c).length]).filter(x => x[1]);
  const list = R.members.filter(m => (rClass === "All" || m.cls === rClass) && (!rSearch || (m.name || "").toLowerCase().includes(rSearch)))
    .sort((a, b) => ((ro[a.rank] ?? 99) - (ro[b.rank] ?? 99)) || (a.name || "").localeCompare(b.name || ""));
  $("#rosterGuild").innerHTML = R.members.length ? `<div class="card">
    <div class="kicker">${R.members.length} members</div>
    <div class="comp">${counts.map(([c, n]) => `<span title="${c}: ${n}" style="width:${n / R.members.length * 100}%;background:${SP.classColor(c)}"></span>`).join("")}</div>
    <div class="legend" style="margin-bottom:14px">${counts.map(([c, n]) => `<span>${SP.emblem(c, 18)}<b style="color:${SP.classColor(c)}">${n}</b> ${c}</span>`).join("")}</div>
    <div class="roster-tools"><div class="class-filter"><button class="all ${rClass === "All" ? "on" : ""}" data-c="All">All</button>
      ${SP.CLASSES.map(c => `<button data-c="${c}" class="${rClass === c ? "on" : ""}" title="${c}">${SP.emblem(c, 28)}</button>`).join("")}</div>
      <input type="search" id="rSearch" placeholder="Search members…" value="${esc(rSearch)}"></div>
    <table class="groster"><thead><tr><th>Member</th><th>Rank</th><th class="hide-sm">Class</th><th>Role</th><th class="hide-sm">Level</th><th class="hide-sm">Note</th></tr></thead><tbody>
    ${list.map(m => `<tr><td><span class="mname" style="color:${SP.classColor(m.cls)}">${SP.emblem(m.cls, 24)}${esc(m.name)}</span></td>
      <td class="rankcell">${esc(m.rank)}</td><td class="hide-sm" style="color:${SP.classColor(m.cls)}">${esc(m.cls)}</td>
      <td>${SP.roleIcon(m.role, 16)} ${esc(m.role || "")}</td><td class="hide-sm">${esc(m.level || "")}</td><td class="hide-sm muted">${esc(m.note || "")}</td></tr>`).join("")
      || `<tr><td colspan="6" class="empty-note">No members match.</td></tr>`}</tbody></table></div>`
    : `<p class="empty-note">The guild roster is being put together — check back soon.</p>`;
  $$("#rosterGuild .class-filter button").forEach(b => b.addEventListener("click", () => { rClass = b.dataset.c; renderRoster(); }));
  const si = $("#rSearch"); si && si.addEventListener("input", e => { rSearch = e.target.value.toLowerCase(); const pos = e.target.selectionStart; renderRoster(); const n = $("#rSearch"); n.focus(); n.setSelectionRange(pos, pos); });
}
function fmtTime(t) { if (!t) return ""; const [h, m] = t.split(":").map(Number); return `${(h % 12) || 12}:${String(m || 0).padStart(2, "0")} ${h < 12 ? "AM" : "PM"}`; }
function animateBars() { $$(".bar-fill").forEach(b => { b.style.width = "0"; requestAnimationFrame(() => requestAnimationFrame(() => (b.style.width = b.dataset.w + "%"))); }); }

/* ---------- countdown ---------- */
function nowInTZ(tz) {
  try {
    const p = new Intl.DateTimeFormat("en-US", { timeZone: tz, hourCycle: "h23", year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", second: "2-digit" })
      .formatToParts(new Date()).reduce((a, x) => ((a[x.type] = x.value), a), {});
    return new Date(+p.year, p.month - 1, +p.day, +p.hour, +p.minute, +p.second);
  } catch (e) { return new Date(); }
}
function tick() {
  if (!C) return;
  const nights = C.raids.nights.filter(n => n.time && n.day !== "");
  $("#countdownWrap").hidden = !nights.length;
  if (!nights.length) return;
  const now = nowInTZ(C.raids.timezone); let best = null;
  for (const n of nights) {
    const [h, m] = n.time.split(":").map(Number);
    const d = new Date(now); d.setHours(h, m || 0, 0, 0);
    d.setDate(d.getDate() + ((+n.day - now.getDay() + 7) % 7));
    if (d <= now) d.setDate(d.getDate() + 7);
    if (!best || d < best.at) best = { at: d, n };
  }
  let s = Math.floor((best.at - now) / 1000);
  $("#cd-d").textContent = Math.floor(s / 86400); s %= 86400;
  $("#cd-h").textContent = String(Math.floor(s / 3600)).padStart(2, "0"); s %= 3600;
  $("#cd-m").textContent = String(Math.floor(s / 60)).padStart(2, "0");
  $("#cd-s").textContent = String(s % 60).padStart(2, "0");
  $(".next-raid-label").textContent = `Next raid · ${best.n.name} · in`;
}
setInterval(tick, 1000);

/* ---------- Twitch ---------- */
let chatTimer = null, statTimer = null;
function renderStream() {
  const S = C.stream;
  $("#streamBlock").hidden = !S.enabled;
  clearInterval(chatTimer); clearInterval(statTimer);
  if (!S.enabled) return;
  const ch = SP.parseTwitchChannel(S.channelUrl);
  const vid = SP.parseVideoId(S.featuredVideo);
  const yt = $("#ytLink"); yt.hidden = !/^https:\/\//.test(S.youtubeUrl || ""); yt.href = safeUrl(S.youtubeUrl);
  const tw = $("#twitchLink"); tw.textContent = S.showFollow ? "Follow on Twitch" : "Watch on Twitch";
  const box = $("#stream");
  if (ch) {
    const parents = [...new Set([location.hostname, ...String(S.extraDomains || "").split(/[\s,]+/)].filter(Boolean))]
      .map(p => "parent=" + encodeURIComponent(p)).join("&");
    const src = vid ? `https://player.twitch.tv/?video=v${vid}&${parents}` : `https://player.twitch.tv/?channel=${ch}&${parents}`;
    tw.href = `https://www.twitch.tv/${ch}`;
    $("#playerSlot").innerHTML = `<iframe class="player" title="Twitch stream" allowfullscreen
      src="${src}&autoplay=${S.autoplay ? "true" : "false"}&muted=${S.startMuted ? "true" : "false"}"></iframe>`;
    $("#chatSlot").innerHTML = S.showChat ? `<iframe class="chat" title="Twitch chat"
      src="https://www.twitch.tv/embed/${ch}/chat?${parents}${S.chatDark ? "&darkpopout" : ""}"></iframe>` : "";
    box.classList.toggle("no-chat", !S.showChat);
    $("#streamNote").textContent = "";
    if (!location.hostname) $("#streamNote").textContent = "The Twitch player only loads when the site is served from a web address.";
    return;
  }
  /* no channel yet → simulated preview */
  tw.href = "#";
  box.classList.remove("no-chat");
  $("#playerSlot").innerHTML = `<a class="player" id="player" href="#" aria-label="Stream preview">
      <img src="stream_preview.png" alt="Stream preview: a guild dungeon run in World of Warcraft">
      <div class="badge"><span class="lv">LIVE</span><span id="viewers">● 42 viewers</span></div>
      <div class="play"><div><svg viewBox="0 0 24 24"><path d="M6 4l14 8-14 8z"/></svg></div></div>
      <div class="ctrl"><svg viewBox="0 0 24 24"><path d="M6 4l14 8-14 8z"/></svg><span class="sp"></span><span id="uptime">LIVE 1:24:07</span></div></a>`;
  $("#chatSlot").innerHTML = `<aside class="chat" aria-label="Stream chat (preview)"><div class="chat-h">Stream Chat</div><div class="chat-log" id="chatLog"></div><div class="chat-in">Send a message</div></aside>`;
  $("#streamNote").textContent = "Preview: connect the real Twitch channel from Member Login.";
  [$("#player"), tw].forEach(el => el.onclick = e => { e.preventDefault(); toast("Twitch channel not connected yet"); });
  const names = [["Pulledbyme", "#ff4f4f"], ["Tankadin", "#f58cba"], ["Frostbolt4u", "#69ccf0"], ["Rendrunner", "#c79c6e"], ["Lockedin", "#9482c9"], ["Totemtom", "#0070de"]];
  const lines = ["who pulled", "LUL", "GG", "is that UBRS?", "attuned yet?", "Ony tomorrow lets gooo", "that pull was 100% intentional", "wipe incoming KEKW", "nice AoE"];
  const log = $("#chatLog");
  const add = () => { const [n, c] = names[Math.random() * names.length | 0]; const p = document.createElement("p");
    p.innerHTML = `<b style="color:${c}">${n}</b>: ${lines[Math.random() * lines.length | 0]}`; log.appendChild(p);
    while (log.children.length > 14) log.firstChild.remove(); };
  for (let i = 0; i < 6; i++) add();
  chatTimer = setInterval(add, 2600);
  let v = 42, up = 5047;
  statTimer = setInterval(() => { v = Math.max(12, v + (Math.random() * 7 | 0) - 3); const vw = $("#viewers"); if (!vw) return; vw.textContent = `● ${v} viewers`; up++;
    $("#uptime").textContent = `LIVE ${up / 3600 | 0}:${String((up % 3600) / 60 | 0).padStart(2, "0")}:${String(up % 60).padStart(2, "0")}`; }, 1000);
}

/* ---------- application form ---------- */
$("#applyForm").addEventListener("submit", async e => {
  e.preventDefault();
  const f = e.target, fd = new FormData(f);
  if (fd.get("website")) return; // bot trap
  const btn = f.querySelector("button[type=submit]"); btn.disabled = true;
  try {
    await SPStore.submitApplication({ name: fd.get("name").trim(), cls: fd.get("cls"), level: fd.get("level") ? +fd.get("level") : null,
      discord: (fd.get("discord") || "").trim() || null, about: (fd.get("about") || "").trim() || null });
    toast(`Thanks, ${fd.get("name")}! Your application was sent.`); f.reset();
  } catch (err) {
    const m = err && err.message || "";
    toast(/application/i.test(m) ? m : "Couldn't send the application — please try again or message us on Discord.");
  }
  btn.disabled = false;
});

/* ---------- boot ---------- */
(async function boot() {
  const defaults = () => SP.merge(SP.DEFAULTS, {});
  const fallback = setTimeout(() => { if (!C) { C = defaults(); render(); document.body.classList.remove("loading"); show((location.hash || "#welcome").slice(1), false); } }, 4000);
  try { C = await SPStore.loadContent(); }
  catch (e) { console.warn("Content load failed, using defaults", e); C = defaults(); }
  clearTimeout(fallback);
  render();
  document.body.classList.remove("loading");
  show((location.hash || "#welcome").slice(1), false);
  /* signed in? turn "Member Login" into "My Account" */
  try {
    const sess = await SPStore.session();
    if (sess && sess.user) {
      const md = sess.user.user_metadata || {};
      const name = (md.custom_claims && md.custom_claims.global_name) || md.display_name || md.nickname || md.full_name || md.name || "";
      let pic = md.avatar_url || "";
      try { const a = SPStore.access && await SPStore.access(); if (a) { pic = a.picture_url || pic; if (a.active && a.role_id) $("#parsesTab").hidden = $("#groupsTab").hidden = false; } } catch (e) {}
      const av = /^https:\/\/(cdn\.discordapp\.com|static-cdn\.jtvnw\.net|lh3\.googleusercontent\.com|[a-z0-9.-]+\.worldofwarcraft\.com|[a-z0-9.-]+\.blizzard\.com)\//.test(pic) ? `<img class="av" src="${esc(pic)}" alt="">` : "";
      $("#memberBtn").innerHTML = `${av}My Account`; $("#memberBtn").title = name ? "Signed in as " + name : "Signed in";
      $("#footerLogin").textContent = name ? "My Account (" + name + ")" : "My Account";
    }
  } catch (e) {}
  /* a raid is live right now? show the pill in the top bar */
  try {
    if (SPStore.mode !== "demo" && SPStore.client) {
      const cl = await SPStore.client();
      const { count } = await cl.from("raid_live").select("unit", { count: "exact", head: true }).gte("updated_at", new Date(Date.now() - 60000).toISOString());
      if (count) $("#livePill").hidden = false;
    }
  } catch (e) {}
  if (SPStore.mode === "demo") {
    const b = document.createElement("a"); b.className = "mode-badge"; b.href = "admin.html"; b.textContent = "Demo mode · Admin";
    document.body.appendChild(b);
  }
})();
})();
