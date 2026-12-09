/* Somebody Pulled — Raid Logger page.
   Pairs with a member account by ID + code, follows the newest WoW combat and chat logs,
   and sends raiders, bosses and loot to the site about once a second. */
(function () {
  "use strict";
  const $ = s => document.querySelector(s);
  const cfg = window.SP_CONFIG || {};
  const P = window.SPRaidParse;
  const toast = (m, ms = 3500) => { const t = $("#toast"); t.textContent = m; t.classList.add("show"); clearTimeout(t._h); t._h = setTimeout(() => t.classList.remove("show"), ms); };
  const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));

  /* ---------- install as an app (Chrome / Edge) ---------- */
  const standalone = matchMedia("(display-mode: standalone)").matches || navigator.standalone;
  if ("serviceWorker" in navigator) navigator.serviceWorker.register("sw-logger.js", { scope: "./logger.html" }).catch(() => {});
  let installEvt = null;
  if (standalone) { $("#installCard").hidden = true; }
  else {
    const isEdge = /Edg\//.test(navigator.userAgent), isChromium = !!window.chrome;
    $("#installHint").textContent = !isChromium ? "Open this page in Chrome or Edge on your gaming PC to install it."
      : isEdge ? "If no button appears: ⋯ menu → Apps → Install this site as an app."
      : "If no button appears: ⋮ menu → Cast, save and share → Install page as app.";
    window.addEventListener("beforeinstallprompt", e => { e.preventDefault(); installEvt = e; $("#installBtn").hidden = false; $("#installHint").textContent = ""; });
    $("#installBtn").addEventListener("click", async () => {
      if (!installEvt) return; installEvt.prompt();
      const r = await installEvt.userChoice; installEvt = null; $("#installBtn").hidden = true;
      if (r.outcome === "accepted") $("#installText").textContent = "Installed. Open “Raid Logger” from your desktop, Start menu or taskbar.";
    });
    window.addEventListener("appinstalled", () => { $("#installText").textContent = "Installed. Open “Raid Logger” from your desktop, Start menu or taskbar."; $("#installBtn").hidden = true; });
    if (location.hash === "#install") $("#installCard").classList.add("glow");
  }

  if (!("showDirectoryPicker" in window)) { $("#unsupported").hidden = false; $("#folderCard").hidden = true; $("#runCard").hidden = true; }
  if (!cfg.supabaseUrl) { $("#pairState").textContent = "The site isn't connected to its database (demo mode), so pairing is off."; }
  const sb = cfg.supabaseUrl ? window.supabase.createClient(cfg.supabaseUrl, cfg.supabaseAnonKey, { auth: { persistSession: false, autoRefreshToken: false } }) : null;

  /* ---------- this logger's identity (kept in this browser only) ---------- */
  const KEY = "sp:raidlogger";
  let me = (() => { try { return JSON.parse(localStorage.getItem(KEY) || "null"); } catch (e) { return null; } })();
  let paired = false;
  async function hello() {
    if (!sb) return;
    try {
      const { data, error } = await sb.rpc("logger_hello", { lid: me && me.id, lsecret: me && me.secret });
      if (error) throw error;
      if (data.secret) { me = { id: data.id, secret: data.secret }; localStorage.setItem(KEY, JSON.stringify(me)); }
      $("#lgId").textContent = data.id;
      paired = !!data.paired;
      if (paired) {
        $("#lgCode").textContent = "✓"; $("#lgCodeLeft").textContent = "";
        $("#pairState").innerHTML = `Paired to <b>${esc(data.paired_name || "a member")}</b> until ${new Date(data.paired_until).toLocaleTimeString([], { hour: "numeric", minute: "2-digit" })}.`;
        $("#pairCard").classList.add("done");
      } else {
        $("#lgCode").textContent = data.code || "……";
        const left = Math.max(0, Math.round((new Date(data.code_expires) - Date.now()) / 1000));
        $("#lgCodeLeft").textContent = left ? `changes in ${Math.ceil(left / 60)} min` : "";
        $("#pairState").textContent = "Waiting to be paired…";
        $("#pairCard").classList.remove("done");
      }
      updateButtons();
    } catch (e) { $("#pairState").textContent = "Couldn't reach the site: " + (e.message || e); }
  }
  hello(); setInterval(hello, 15000);

  /* ---------- folder access (remembered between visits) ---------- */
  let dir = null;
  const idb = () => new Promise((res, rej) => { const r = indexedDB.open("sp-raidlogger", 1); r.onupgradeneeded = () => r.result.createObjectStore("kv"); r.onsuccess = () => res(r.result); r.onerror = () => rej(r.error); });
  const idbGet = async k => { const db = await idb(); return new Promise(res => { const r = db.transaction("kv").objectStore("kv").get(k); r.onsuccess = () => res(r.result); r.onerror = () => res(null); }); };
  const idbSet = async (k, v) => { const db = await idb(); return new Promise(res => { const tx = db.transaction("kv", "readwrite"); tx.objectStore("kv").put(v, k); tx.oncomplete = res; tx.onerror = res; }); };

  async function useDir(h) { dir = h; $("#folderName").textContent = "Reading: " + h.name; $("#resume").hidden = true; $("#folderCard").classList.add("done"); updateButtons(); }
  $("#pickFolder").addEventListener("click", async () => {
    try { const h = await window.showDirectoryPicker({ id: "wow-logs", mode: "read" }); await idbSet("dir", h); await useDir(h); }
    catch (e) { if (e.name !== "AbortError") toast("Couldn't open that folder: " + e.message, 6000); }
  });
  (async () => {
    if (!("showDirectoryPicker" in window)) return;
    const h = await idbGet("dir"); if (!h) return;
    if ((await h.queryPermission({ mode: "read" })) === "granted") return useDir(h);
    $("#resume").hidden = false; $("#folderName").textContent = "Last folder: " + h.name;
    $("#resume").addEventListener("click", async () => { if ((await h.requestPermission({ mode: "read" })) === "granted") useDir(h); });
  })();

  async function newest(prefix) {
    let best = null;
    for await (const [name, h] of dir.entries()) {
      if (h.kind !== "file" || !name.startsWith(prefix) || !name.endsWith(".txt")) continue;
      const f = await h.getFile();
      if (!best || f.lastModified > best.file.lastModified) best = { name, handle: h, file: f };
    }
    return best;
  }

  /* ---------- following a growing file ---------- */
  function follower(prefix, onLine) {
    const st = { name: null, offset: 0, rest: "", dec: new TextDecoder("utf-8") };
    return {
      st,
      async poll(fromStart) {
        const n = await newest(prefix); if (!n) return 0;
        if (n.name !== st.name) { st.name = n.name; st.offset = fromStart ? 0 : n.file.size; st.rest = ""; st.dec = new TextDecoder("utf-8"); }
        const f = await n.handle.getFile();
        if (f.size < st.offset) st.offset = 0;   // file was rewritten
        if (f.size === st.offset) return 0;
        const end = Math.min(f.size, st.offset + 8 * 1024 * 1024);   // at most 8 MB per read
        const text = st.rest + st.dec.decode(await f.slice(st.offset, end).arrayBuffer(), { stream: true });
        st.offset = end;
        const lines = text.split(/\r?\n/); st.rest = lines.pop();
        lines.forEach(onLine);
        return lines.length;
      },
    };
  }

  /* ---------- copy the log-mirror script (for WoW installed under Program Files) ---------- */
  $("#copyMirror").addEventListener("click", async () => {
    try {
      const txt = await fetch("tools/wow-log-mirror.ps1", { cache: "no-store" }).then(r => { if (!r.ok) throw new Error("couldn't load the script"); return r.text(); });
      await navigator.clipboard.writeText(txt);
      $("#copyMirrorMsg").textContent = "Copied. Paste it into Windows PowerShell and press Enter.";
    } catch (e) { $("#copyMirrorMsg").textContent = "Couldn't copy: " + (e.message || e) + ". Open “Read it first” and copy the text from there."; }
  });
  if (location.hash === "#programfiles") $("#pfHelp").open = true;

  /* ---------- running ---------- */
  let state = P.newState(), combat = null, chat = null, timer = null, running = false, sending = false, lineCount = 0, lastRateAt = Date.now();
  function updateButtons() {
    $("#start").disabled = !(dir && paired && sb) || running;
    $("#checkBtn").disabled = !dir;
  }
  async function tick() {
    try {
      const a = await combat.poll(false), b = await chat.poll(false);
      lineCount += a + b;
      $("#stCombat").textContent = combat.st.name ? combat.st.name.replace(/^WoWCombatLog-?/, "").replace(/\.txt$/, "") || "current" : "waiting for /combatlog";
      const now = Date.now();
      if (now - lastRateAt >= 3000) { $("#stRate").textContent = Math.round(lineCount * 1000 / (now - lastRateAt)); lineCount = 0; lastRateAt = now; }
      let r = 0, bo = 0; for (const u of state.units.values()) u.k === "raider" ? r++ : bo++;
      $("#stUnits").textContent = `${r} · ${bo}`;
      $("#stPull").textContent = state.encounter ? state.encounter.name : "—";
      const batch = P.drain(state);
      if (!sending && (batch.units.length || batch.events.length || batch.loot.length)) {
        sending = true;
        const { data, error } = await sb.rpc("push_raid", { lid: me.id, lsecret: me.secret, batch });
        sending = false;
        if (error) {
          if (/not_paired/.test(error.message)) { stop(); paired = false; hello(); return showErr("This logger isn't paired any more (pairing lasts 12 hours, or it was revoked). Pair it again to keep sending."); }
          // keep events and loot for the next try
          state.events.unshift(...batch.events); state.loot.unshift(...batch.loot);
          batch.units.forEach(u => { const s = state.units.get(u.g); if (s) s.dirty = true; });
          return showErr("Couldn't send: " + error.message);
        }
        $("#sendErr").hidden = true;
        $("#stSent").textContent = new Date().toLocaleTimeString() + (data && data.loot ? ` · ${data.loot} loot` : "");
      }
    } catch (e) { showErr("Reading the logs failed: " + (e.message || e)); }
  }
  function showErr(m) { const el = $("#sendErr"); el.textContent = m; el.hidden = false; }
  async function start() {
    state = P.newState();
    combat = follower("WoWCombatLog", l => P.combatLine(state, l));
    chat = follower("WoWChatLog", l => P.chatLine(state, l));
    await combat.poll(false); await chat.poll(false);   // start at the end: don't resend old raids
    running = true; $("#stStatus").textContent = "Sending"; $("#stStatus").className = "live";
    $("#start").hidden = true; $("#stop").hidden = false; updateButtons();
    timer = setInterval(tick, 1000);
  }
  function stop() {
    running = false; clearInterval(timer); timer = null;
    $("#stStatus").textContent = "Stopped"; $("#stStatus").className = "";
    $("#start").hidden = false; $("#stop").hidden = true; updateButtons();
  }
  $("#start").addEventListener("click", start);
  $("#stop").addEventListener("click", stop);
  document.addEventListener("visibilitychange", () => { $("#hiddenWarn").hidden = !(running && document.hidden); });
  window.addEventListener("beforeunload", e => { if (running) { e.preventDefault(); e.returnValue = ""; } });

  /* ---------- log check: read the newest logs locally, send nothing ---------- */
  $("#checkBtn").addEventListener("click", async () => {
    const out = $("#checkOut"); out.innerHTML = `<p class="muted">Reading…</p>`;
    try {
      const s = P.newState();
      const c = follower("WoWCombatLog", l => P.combatLine(s, l)), h = follower("WoWChatLog", l => P.chatLine(s, l));
      let guard = 0; while ((await c.poll(true)) && guard++ < 200);
      guard = 0; while ((await h.poll(true)) && guard++ < 200);
      const r = P.report(s);
      const row = (ok, text) => `<li class="${ok === true ? "ok" : ok === false ? "bad" : "meh"}">${text}</li>`;
      const raiders = [...s.units.values()].filter(u => u.k === "raider").length;
      out.innerHTML = `<ul class="checks">
        ${row(!!c.st.name, c.st.name ? `Combat log found: <code>${esc(c.st.name)}</code> (${r.lines.toLocaleString()} lines)` : "No combat log in this folder yet: type <code>/combatlog</code> in game")}
        ${row(r.advanced === true ? true : r.advanced === false ? false : null, r.advanced === true ? "Advanced Combat Logging is on" : r.advanced === false ? "Advanced Combat Logging is <b>off</b>: tick it under System → Network" : "Couldn't tell whether Advanced Combat Logging is on")}
        ${row(r.positions, r.positions ? `Positions found on maps ${r.mapIds.map(esc).join(", ")}: <b>the live map will work</b>` : "No positions found in this log")}
        ${row(raiders > 0 ? true : null, `${raiders} group members seen, ${r.encounters} boss pull${r.encounters === 1 ? "" : "s"}`)}
        ${row(!!h.st.name, h.st.name ? `Chat log found: <code>${esc(h.st.name)}</code>` : "No chat log yet: type <code>/chatlog</code> in game for the loot board")}
        ${row(r.lootLines ? true : null, r.lootLines ? `${r.lootLines} loot lines${r.lootHasIds ? ", with item IDs" : ", item names only (looked up by name)"}` : "No loot lines yet")}
      </ul>`;
    } catch (e) { out.innerHTML = `<div class="msg err">${esc(e.message || e)}</div>`; }
  });
})();
