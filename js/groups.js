/* Somebody Pulled — members-only Group Finder.
   Members save Characters (name, class, spec, Role), post a Group for an Activity, and join others'
   Groups of up to five. The database (schema.sql, "Group Finder") enforces every rule; this page
   shows the board and keeps it live. Words follow GLOSSARY.md. */
(function () {
  "use strict";
  const $ = s => document.querySelector(s), $$ = s => [...document.querySelectorAll(s)];
  const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  const S = window.SPStore, SP = window.SP, G = window.SP_GROUPS, P = window.SP_PARSES;
  let client = null, me = null, chars = [], linked = [], board = [];

  function toast(msg, ms) { const t = $("#toast"); t.textContent = msg; t.classList.add("show"); clearTimeout(t._h); t._h = setTimeout(() => t.classList.remove("show"), ms || 3500); }
  const rpc = async (fn, args) => { const { data, error } = await client.rpc(fn, args || {}); if (error) throw new Error(error.message); return data; };
  const sel = async q => { const { data, error } = await q; if (error) throw new Error(error.message); return data || []; };
  const act = fn => async (...a) => { try { await fn(...a); } catch (e) { toast(e.message, 5000); } };

  const specName = (cls, spec) => ((P.SPECS[cls] || []).find(s => s[0] === spec) || [spec, spec])[1];
  const label = g => G.activityLabel(g.activity, g.title);
  const mine = () => board.find(g => g.players.some(p => p.user_id === me));
  const fmtWhen = ms => new Date(ms).toLocaleString([], { weekday: "short", month: "short", day: "numeric", hour: "numeric", minute: "2-digit" });
  const ago = ms => { const m = Math.round((Date.now() - ms) / 60000); return m < 60 ? m + " min ago" : Math.floor(m / 60) + " h " + (m % 60) + " min ago"; };
  // <input type=datetime-local> value for a time, in this browser's time zone
  const localInput = ms => { const d = new Date(ms - new Date(ms).getTimezoneOffset() * 60000); return d.toISOString().slice(0, 16); };

  /* ================= CHARACTERS ================= */
  async function loadChars() {
    chars = await sel(client.from("saved_characters").select("*").order("created_at"));
    drawChars();
  }
  function fillSpecs(spec) {
    const cls = $("#cClass").value;
    $("#cSpec").innerHTML = (P.SPECS[cls] || []).map(([k, n]) => `<option value="${k}" ${k === spec ? "selected" : ""}>${n}</option>`).join("");
    $("#cRole").value = G.defaultRole(cls, $("#cSpec").value);
  }
  function editChar(c) {
    $("#cName").value = c.name; $("#cClass").value = c.class; fillSpecs(c.spec);
    if (c.role) $("#cRole").value = c.role;
    $("#cName").focus();
  }
  function drawChars() {
    $("#chars").innerHTML = chars.length ? chars.map(c => `<div class="gf-char" style="--cc:${SP.classColor(c.class)}">
        ${SP.emblem(c.class, 22)}<button type="button" class="gf-name" data-edit="${esc(c.id)}" title="Change spec or Role">${esc(c.name)}</button>
        <span class="muted small">${esc(specName(c.class, c.spec))}</span>${SP.roleIcon(c.role, 16)}
        <button type="button" class="x" data-del="${esc(c.id)}" title="Remove ${esc(c.name)}">✕</button></div>`).join("")
      : `<p class="muted">Add a character to post or join groups.</p>`;
    $$("#chars [data-edit]").forEach(b => b.addEventListener("click", () => editChar(chars.find(c => c.id === b.dataset.edit))));
    $$("#chars [data-del]").forEach(b => b.addEventListener("click", act(async () => {
      const c = chars.find(x => x.id === b.dataset.del);
      if (!confirm(`Remove ${c.name} from your characters?`)) return;
      await sel(client.from("saved_characters").delete().eq("id", c.id));
      await loadChars();
    })));
    // linked (Blizzard) characters not saved yet: one click fills the form
    const have = new Set(chars.map(c => c.name.toLowerCase()));
    const quick = linked.filter(w => w.name && SP.CLASSES.includes(w.class) && !have.has(w.name.toLowerCase()));
    $("#linkedRow").hidden = !quick.length;
    $("#linkedRow").innerHTML = "From your linked characters: " + quick.map((w, i) =>
      `<button type="button" class="gf-link" data-q="${i}" style="color:${SP.classColor(w.class)}">${esc(w.name)}</button>`).join(" ");
    $$("#linkedRow [data-q]").forEach(b => b.addEventListener("click", () => editChar({ name: quick[+b.dataset.q].name, class: quick[+b.dataset.q].class })));
    // "Playing as" keeps its choice across redraws
    const keep = $("#playAs").value || localStorage.getItem("sp:gf_char");
    $("#playAs").innerHTML = chars.map(c => `<option value="${esc(c.id)}">${esc(c.name)} · ${esc(specName(c.class, c.spec))} ${esc(c.role)}</option>`).join("");
    if (chars.some(c => c.id === keep)) $("#playAs").value = keep;
    $("#pPost").disabled = !chars.length;
    drawBoard();
  }
  $("#charForm").addEventListener("submit", act(async e => {
    e.preventDefault();
    const row = { name: $("#cName").value.trim(), class: $("#cClass").value, spec: $("#cSpec").value, role: $("#cRole").value };
    if (row.name.length < 2) throw new Error("Type the character's name.");
    const same = chars.find(c => c.name.toLowerCase() === row.name.toLowerCase());
    await sel(same ? client.from("saved_characters").update(row).eq("id", same.id) : client.from("saved_characters").insert(row));
    $("#cName").value = "";
    await loadChars();
    toast(same ? row.name + " updated" : row.name + " saved");
  }));

  /* ================= POSTING ================= */
  function drawActivities() {
    const opt = a => `<option value="${a.key}">${esc(a.name)}${a.levels ? ` (${a.levels})` : ""}</option>`;
    $("#pAct").innerHTML = `<optgroup label="Dungeons">${G.DUNGEONS.map(opt).join("")}</optgroup><optgroup label="Other activities">${G.OTHER.map(opt).join("")}</optgroup>`;
    const sync = () => { const a = G.activity($("#pAct").value); $("#pTitleRow").hidden = a.key !== "other"; $("#pHint").textContent = a.hint || ""; };
    $("#pAct").addEventListener("change", sync); sync();
  }
  // a start time from the form; null = Open Group
  function startFrom(radioName, input) {
    if ($(`input[name=${radioName}]:checked`).value === "open") return null;
    const v = $(input).value; if (!v) throw new Error("Pick a start time, or choose Open.");
    return new Date(v).toISOString();
  }
  // one Group at a time: confirm before leaving the current one
  const okToLeave = verb => { const g = mine(); return !g || confirm(`Leave ${label(g)} and ${verb}?`); };
  $("#postForm").addEventListener("submit", act(async e => {
    e.preventDefault();
    const starts = startFrom("pWhen", "#pStart");
    if (!okToLeave("post this group")) return;
    await rpc("group_create", { act: $("#pAct").value, gtitle: $("#pTitle").value, gnote: $("#pNote").value, gstart: starts, cid: $("#playAs").value });
    $("#pNote").value = ""; $("#pTitle").value = "";
    await loadBoard();
    toast("Group posted");
  }));
  $("#playAs").addEventListener("change", () => localStorage.setItem("sp:gf_char", $("#playAs").value));
  $("#pStart").addEventListener("focus", () => { $("input[name=pWhen][value=at]").checked = true; });

  /* ================= BOARD ================= */
  async function loadBoard() { board = await rpc("group_board") || []; drawBoard(); }
  function drawBoard() {
    const now = Date.now();
    // running now (Open, or start time passed) first, newest first; then upcoming, soonest first
    const when = g => g.starts_at ? Date.parse(g.starts_at) : null;
    const live = g => when(g) === null || when(g) <= now;
    const list = [...board].sort((a, b) => live(b) - live(a) || (live(a) ? Date.parse(b.created_at) - Date.parse(a.created_at) : when(a) - when(b)));
    const myG = mine();
    $("#count").textContent = board.length ? `${board.length} open` : "";
    $("#board").innerHTML = list.length ? list.map(g => {
      const a = G.activity(g.activity), full = g.players.length >= 5, inIt = myG && myG.id === g.id, lead = g.leader === me, t = when(g);
      const players = g.players.map(p => `<li style="--cc:${SP.classColor(p.class)}">${SP.roleIcon(p.role, 16)}${SP.emblem(p.class, 20)}
          <b>${esc(p.name)}</b><span class="muted small">${esc(specName(p.class, p.spec))}</span>
          ${p.user_id === g.leader ? `<span class="gf-tag">Leader</span>` : ""}
          ${lead && p.user_id !== me ? `<button type="button" class="x" data-kick="${esc(p.user_id)}" data-g="${esc(g.id)}" title="Remove ${esc(p.name)} from the group">✕</button>` : ""}</li>`).join("");
      const buttons = inIt
        ? `<button class="btn sm" data-leave>Leave</button>${lead ? `<button class="btn sm" data-edit="${esc(g.id)}">Edit</button><button class="btn sm danger" data-close="${esc(g.id)}">Close group</button>` : ""}`
        : `<button class="btn sm primary" data-join="${esc(g.id)}" ${full || !chars.length ? "disabled" : ""} title="${!chars.length ? "Add a character first" : full ? "This group is full" : ""}">Join</button>`;
      return `<article class="rp-card gf-group ${inIt ? "mine" : ""}">
        <div class="gf-top"><div><h3>${esc(label(g))}</h3>
          <span class="muted small">${a && a.levels ? "Level " + a.levels + " · " : ""}${t === null ? "Open group" : t > now ? "Starts " + fmtWhen(t) : "Started " + ago(t)}</span></div>
          <span class="gf-count ${full ? "full" : ""}">${full ? "Full" : g.players.length + "/5"}</span></div>
        ${g.note ? `<p class="gf-note">${esc(g.note)}</p>` : ""}
        <ul class="gf-players">${players}</ul>
        <div class="gf-actions">${buttons}</div>
        <form class="gf-form gf-edit" data-form="${esc(g.id)}" hidden>
          <label>Note <input class="inp" name="note" maxlength="200" value="${esc(g.note || "")}"></label>
          <fieldset class="gf-when"><legend>When</legend>
            <label><input type="radio" name="w-${esc(g.id)}" value="open" ${t === null ? "checked" : ""}> Open, no set time</label>
            <label><input type="radio" name="w-${esc(g.id)}" value="at" ${t !== null ? "checked" : ""}> Starts at
              <input class="inp" type="datetime-local" name="start" value="${t !== null ? localInput(t) : ""}"></label></fieldset>
          <button class="btn sm primary">Save</button></form>
      </article>`;
    }).join("") : `<div class="rp-card ps-empty"><h2>No groups right now</h2><p class="muted">Start one on the left; guildmates see it straight away.</p></div>`;

    $$("#board [data-join]").forEach(b => b.addEventListener("click", act(async () => {
      if (!okToLeave("join this one")) return;
      await rpc("group_join", { gid: b.dataset.join, cid: $("#playAs").value }); await loadBoard();
    })));
    $$("#board [data-leave]").forEach(b => b.addEventListener("click", act(async () => { await rpc("group_leave"); await loadBoard(); })));
    $$("#board [data-kick]").forEach(b => b.addEventListener("click", act(async () => { await rpc("group_kick", { gid: b.dataset.g, uid: b.dataset.kick }); await loadBoard(); })));
    $$("#board [data-close]").forEach(b => b.addEventListener("click", act(async () => {
      if (!confirm("Close this group for everyone?")) return;
      await rpc("group_close", { gid: b.dataset.close }); await loadBoard();
    })));
    $$("#board [data-edit]").forEach(b => b.addEventListener("click", () => { const f = $(`form[data-form="${b.dataset.edit}"]`); f.hidden = !f.hidden; }));
    $$("#board form[data-form]").forEach(f => f.addEventListener("submit", act(async e => {
      e.preventDefault();
      const id = f.dataset.form, open = f.querySelector(`input[name="w-${id}"]:checked`).value === "open";
      if (!open && !f.start.value) throw new Error("Pick a start time, or choose Open.");
      await rpc("group_update", { gid: id, gnote: f.note.value, gstart: open ? null : new Date(f.start.value).toISOString() });
      await loadBoard(); toast("Group updated");
    })));
  }

  /* ================= LIVE ================= */
  let pending = null;
  const soon = () => { clearTimeout(pending); pending = setTimeout(() => loadBoard().catch(() => {}), 250); };
  function subscribe() {
    client.channel("group-finder")
      .on("postgres_changes", { event: "*", schema: "public", table: "groups" }, soon)
      .on("postgres_changes", { event: "*", schema: "public", table: "group_players" }, soon)
      .subscribe();
  }

  /* ================= BOOT ================= */
  (async function boot() {
    let acc = null;
    try { acc = S.access ? await S.access() : null; } catch (e) {}
    $("#loading").hidden = true;
    if (acc) $("#acctBtn").textContent = "My Account";
    if (S.mode === "demo") { $("#gate").hidden = false; $("#gateMsg").textContent = "The Group Finder needs the site's database; it isn't available in demo mode."; return; }
    if (!(acc && acc.active && acc.role_id)) {
      $("#gate").hidden = false;
      if (acc) $("#gateMsg").textContent = acc.active ? "Your account doesn't have a guild rank yet. Ask an officer to approve it." : "This account has been disabled.";
      return;
    }
    client = await S.client();
    me = acc.id;
    $("#cClass").innerHTML = SP.CLASSES.map(c => `<option>${c}</option>`).join("");
    $("#cClass").addEventListener("change", () => fillSpecs());
    $("#cSpec").addEventListener("change", () => { $("#cRole").value = G.defaultRole($("#cClass").value, $("#cSpec").value); });
    fillSpecs();
    drawActivities();
    $("#pStart").value = localInput(Date.now() + 3600000);
    $("#main").hidden = false;
    try { linked = S.wowList ? await S.wowList() : []; } catch (e) { linked = []; }
    try { await loadChars(); await loadBoard(); } catch (e) { toast(e.message, 6000); }
    subscribe();
    setInterval(() => loadBoard().catch(() => {}), 60000);   // backup for missed live updates; also closes Stale Groups
  })();
})();
