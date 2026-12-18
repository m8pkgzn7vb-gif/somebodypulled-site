/* The site header on every page (markup: src/nav.html).
   This runs before the header is drawn and marks <html> with what this browser last knew
   (sp-signed, sp-member, sp-discord); css/site.css shows or hides the header's items from those marks,
   so the Members Only menu is right on first paint instead of popping in. Then it checks with the
   database and corrects itself. This only shapes the menu: each Members-only Page still runs its own check. */
(function () {
  "use strict";
  const $ = (s, r = document) => r.querySelector(s);
  const $$ = (s, r = document) => [...r.querySelectorAll(s)];
  const esc = s => String(s == null ? "" : s).replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  const AVATAR = /^https:\/\/(cdn\.discordapp\.com|static-cdn\.jtvnw\.net|lh3\.googleusercontent\.com|[a-z0-9.-]+\.worldofwarcraft\.com|[a-z0-9.-]+\.blizzard\.com)\//;
  const KEY = "sp:nav";
  const pageOf = path => (path.split("/").pop() || "index").replace(/\.html$/, "");
  const page = pageOf(location.pathname);

  let st = {};   // s: signed in · m: Member · n: name · p: picture · d: Discord link
  try { st = JSON.parse(localStorage.getItem(KEY)) || {}; } catch (e) {}
  let ready = false;   // the header's markup is parsed
  function update(patch) {
    st = Object.assign({}, st, patch);
    try { localStorage.setItem(KEY, JSON.stringify(st)); } catch (e) {}
    draw();
  }

  let live = false;   // the Live raid pill is showing
  const discord = () => /^https:\/\//i.test(st.d || "");
  /* what the bar needs, in px without the guild name (measured 2026-12-18: the base bar, plus
     Join Discord, Members Only, an avatar, the Live raid pill); past it the tabs fold into ☰ */
  function fit() {
    const html = document.documentElement;
    const need = 1190 + (discord() ? 145 : 0) + (st.m ? 160 : 0) + (st.s ? 30 : 0) + (live ? 135 : 0);
    html.classList.toggle("nav-fold", innerWidth < need);
    html.classList.toggle("nav-noname", innerWidth < need + 200);
  }
  addEventListener("resize", fit);

  function draw() {
    const html = document.documentElement;
    html.classList.toggle("sp-signed", !!st.s);
    html.classList.toggle("sp-member", !!st.m);
    html.classList.toggle("sp-discord", discord());
    fit();
    if (!ready) return;
    const av = AVATAR.test(st.p || "") ? `<img class="av" src="${esc(st.p)}" alt="">` : "";
    $("#acctBtn").innerHTML = `${av}My Account <span aria-hidden="true">▾</span>`;
    $("#acctBtn").title = st.n ? "Signed in as " + st.n : "Signed in";
    const img = $("#acctBtn img"); if (img) img.onerror = () => img.remove();   // pages whose CSP blocks avatar hosts
    $("#discordBtn").href = discord() ? st.d : "#";
    const f = $("#footerLogin");
    if (f) f.textContent = st.s ? (st.n ? `My Account (${st.n})` : "My Account") : "Member Login";
  }
  draw();

  /* the Members Only item for this page (the home page marks its own tabs) */
  function markCurrent() {
    if (!ready) return;
    $$("#membersMenu [aria-current]").forEach(e => e.removeAttribute("aria-current"));
    const view = location.hash.slice(1).split("/")[0] || "reports";
    const cur = $$("#membersList a").find(a => {
      const u = new URL(a.href, location.href);
      return pageOf(u.pathname) === page && (!u.hash || u.hash.slice(1) === view);
    });
    if (cur) { cur.setAttribute("aria-current", "page"); $("#membersMenu .menu-btn").setAttribute("aria-current", "page"); }
  }
  addEventListener("hashchange", markCurrent);

  window.SPNav = {
    discord: url => update({ d: url || "" }),   // the home page passes the link it loaded
    mark: markCurrent,                          // Parses calls this when it switches view itself
  };

  document.addEventListener("DOMContentLoaded", async () => {
    ready = true;
    draw();
    markCurrent();

    /* drop-down menus: click or tap to open, Escape or a click elsewhere to close */
    const closeMenus = () => $$(".topbar .menu.open").forEach(m => { m.classList.remove("open"); $(".menu-btn", m).setAttribute("aria-expanded", "false"); });
    $$(".topbar .menu-btn").forEach(b => b.addEventListener("click", () => {
      const m = b.closest(".menu"), open = !m.classList.contains("open");
      closeMenus();
      m.classList.toggle("open", open); b.setAttribute("aria-expanded", open);
    }));
    document.addEventListener("click", e => { if (!e.target.closest(".topbar .menu")) closeMenus(); });
    document.addEventListener("keydown", e => {
      const m = e.key === "Escape" && $(".topbar .menu.open");
      if (m) { closeMenus(); $(".menu-btn", m).focus(); }
    });
    /* the ☰ menu on narrow screens */
    const nav = $("#siteNav"), menuBtn = $("#menuBtn");
    const setMobile = open => { nav.classList.toggle("open", open); menuBtn.setAttribute("aria-expanded", open); };
    menuBtn.addEventListener("click", () => setMobile(!nav.classList.contains("open")));
    nav.addEventListener("click", e => { if (e.target.closest("a")) { setMobile(false); closeMenus(); } });

    /* the Raid Logger stops if its window leaves the page, so header links open a new tab there */
    if (page === "logger") $$(".topbar a[href]").forEach(a => { a.target = "_blank"; a.rel = "noopener"; });

    const S = window.SPStore;
    if (!S) { $("#navSignOut").hidden = true; return; }   // the Raid Logger page has no database client: stay as remembered
    $("#navSignOut").addEventListener("click", async () => {
      const ev = new Event("sp:signout", { cancelable: true });
      if (!document.dispatchEvent(ev)) return;   // a page with unsaved changes said no
      try { await S.signOut(); if (window.SPRemember) window.SPRemember.set(false); } catch (e) {}
      update({ s: 0, m: 0, n: "", p: "" });
      location.reload();
    });

    let uid;   // who the header was last checked for
    async function check(sess) {
      const id = sess && sess.user ? sess.user.id : null;
      if (id === uid) return;
      uid = id;
      if (!id) return update({ s: 0, m: 0, n: "", p: "" });
      const md = sess.user.user_metadata || {};
      const next = { s: 1, n: (md.custom_claims && md.custom_claims.global_name) || md.display_name || md.nickname || md.full_name || md.name || "", p: md.avatar_url || "" };
      try { const a = S.access && await S.access(); if (a) { next.p = a.picture_url || next.p; next.m = a.active && a.role_id ? 1 : 0; } } catch (e) {}
      update(next);
    }
    try { await check(await S.session()); } catch (e) {}   // couldn't check: keep what we remembered
    if (S.onAuth) S.onAuth(s => check(s));   // signing in or out on the admin page doesn't reload it

    if (page !== "index" && st.d === undefined && S.loadContent) {
      try { const c = await S.loadContent(); update({ d: (c.general || {}).discordUrl || "" }); } catch (e) {}
    }
    /* a raid is live right now? show the pill */
    if (page !== "live" && S.mode !== "demo" && S.client) {
      try {
        const cl = await S.client();
        const { count } = await cl.from("raid_live").select("unit", { count: "exact", head: true }).gte("updated_at", new Date(Date.now() - 60000).toISOString());
        $("#livePill").hidden = !count; live = !!count; fit();
      } catch (e) {}
    }
  });
})();
