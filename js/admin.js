/* Generated from the page; edit here. */
(function () {
"use strict";
const $ = (s, r = document) => r.querySelector(s);
const $$ = (s, r = document) => [...r.querySelectorAll(s)];
const esc = s => String(s == null ? "" : s).replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const clone = o => JSON.parse(JSON.stringify(o));
const S = window.SPStore;
const RECOVERY = /type=recovery/.test(location.hash);

/* Anti-clickjacking: the live console refuses to run inside another site's frame. */
let framed = false; try { framed = window.top !== window.self; } catch (e) { framed = true; }
if (framed && S.mode === "live") {
  document.body.innerHTML = '<div class="auth-wrap"><div class="auth-card"><h1 class="gold-text">Member Login</h1><p class="sub">For your security, sign-in only opens in its own tab.</p><a class="btn primary block" target="_top" href="' + location.href.replace(/"/g, "") + '">Open Member Login</a></div></div>';
  return;
}

let ACC = null;        // my access: {role, permissions, is_super, ...}
let C = null;          // all site content
let route = "dashboard";
let W = null;          // working copy for the section being edited
let dirty = false;
const can = p => !!ACC && ACC.active !== false && (ACC.is_super || (ACC.permissions || []).includes(p));

function toast(msg, ms = 2600) { const t = $("#toast"); t.textContent = msg; t.classList.add("show"); clearTimeout(t._h); t._h = setTimeout(() => t.classList.remove("show"), ms); }
function msg(el, type, text) { el.innerHTML = text ? `<div class="msg ${type}">${esc(text)}</div>` : ""; }
/* ---------- optional Cloudflare Turnstile bot check ---------- */
const TS_KEY = (window.SP_CONFIG || {}).turnstileSiteKey || "";
let tsReady = null;
function loadTurnstile() {
  if (!TS_KEY || S.mode !== "live") return Promise.resolve(false);
  if (!tsReady) tsReady = new Promise(res => { const sc = document.createElement("script");
    sc.src = "https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit"; sc.onload = () => res(true); sc.onerror = () => res(false); document.head.appendChild(sc); });
  return tsReady;
}
async function mountCaptchas() {
  if (!(await loadTurnstile())) return;
  $$("[data-captcha]").forEach(el => { if (!el.dataset.wid && !el.closest(".hide")) el.dataset.wid = window.turnstile.render(el, { sitekey: TS_KEY, theme: "dark" }); });
}
function captchaToken(form) {
  const el = form.querySelector("[data-captcha]");
  if (!TS_KEY || S.mode !== "live" || !el || !el.dataset.wid) return undefined;
  const t = window.turnstile.getResponse(el.dataset.wid);
  if (!t) throw new Error("Please complete the bot check first.");
  return t;
}
function resetCaptcha(form) { const el = form && form.querySelector("[data-captcha]"); if (el && el.dataset.wid && window.turnstile) window.turnstile.reset(el.dataset.wid); }

const PIC_OK = /^https:\/\/(cdn\.discordapp\.com|static-cdn\.jtvnw\.net|lh3\.googleusercontent\.com|[a-z0-9.-]+\.worldofwarcraft\.com|[a-z0-9.-]+\.blizzard\.com)\//;
const avatar = (url, name, size = 26) => url && PIC_OK.test(url)
  ? `<img src="${esc(url)}" alt="" width="${size}" height="${size}" style="border-radius:50%;vertical-align:middle;margin-right:8px;border:1px solid var(--gold-lo)">`
  : "";
const fmtDate = d => d ? new Date(d).toLocaleString([], { month: "short", day: "numeric", year: "numeric", hour: "numeric", minute: "2-digit" }) : "—";

/* ======================= AUTH ======================= */
let authMode = "login";
function setAuthMode(m) {
  authMode = m;
  ["login", "signup", "forgot", "reset"].forEach(x => $("#" + x + "Form").classList.toggle("hide", x !== m));
  $("#mfaView").classList.add("hide"); $(".auth-links").classList.remove("hide");
  $('[data-mode="login"]').classList.toggle("hide", m === "login");
  $("#signupLink").classList.toggle("hide", m === "signup" || !(C && C.auth.allowSignup));
  $('[data-mode="forgot"]').classList.toggle("hide", m === "forgot" || m === "reset");
  const on = pv => !!(C && C.auth && C.auth[pv + "Login"]);
  const formMode = m === "login" || m === "signup";
  $("#discordWrap").classList.toggle("hide", !on("discord") || !formMode);
  $("#discordLabel").textContent = m === "signup" ? "Join with Discord" : "Sign in with Discord";
  $("#discordNote").textContent = m === "signup" ? "Guild members: one click — your Discord becomes your member account." : "Guild members: sign in with your Discord account.";
  const extra = ["google", "apple", "twitch"].filter(on);
  $$("#socialWrap [data-provider]").forEach(b => b.classList.toggle("hide", !on(b.dataset.provider)));
  $("#socialWrap").classList.toggle("hide", !extra.length || !formMode);
  $("#socialOr").textContent = m === "signup" ? "OR JOIN WITH" : "OR CONTINUE WITH";
  $("#orLabel").textContent = m === "signup" ? "OR CREATE AN EMAIL ACCOUNT" : "OR USE EMAIL / USERNAME";
  $("#authTitle").textContent = { login: "Member Login", signup: "Create Account", forgot: "Reset Password", reset: "Set New Password" }[m];
  $("#authSub").textContent = { login: "Sign in to your guild account", signup: "Join the guild site", forgot: "We'll email you a reset link", reset: "Choose a new password" }[m];
  msg($("#authMsg"));
  if (m === "login") showLastUsed(); else $$(".last-used").forEach(e => e.remove());
  mountCaptchas();
}
$$(".auth-links a").forEach(a => a.addEventListener("click", () => setAuthMode(a.dataset.mode)));
function showAuth(mode) { $("#appView").classList.add("hide"); $("#authView").classList.remove("hide"); setAuthMode(mode || "login"); }

/* the database blocks new accounts while sign-ups are off; Supabase reports that as a generic error */
const authErr = m => /database error saving new user/i.test(m || "") ? "Sign-ups are closed right now. Ask an officer." : m;
async function busy(form, fn) {
  const b = form.querySelector("button[type=submit]"); b.disabled = true;
  try { await fn(); } catch (e) { msg($("#authMsg"), "err", authErr(e.message || String(e))); }
  resetCaptcha(form); b.disabled = false;
}
$("#loginForm").addEventListener("submit", e => { e.preventDefault(); const f = new FormData(e.target);
  busy(e.target, async () => {
    window.SPRemember.set(!!f.get("remember")); markFreshAuth(); notePending("email", f.get("email").trim());
    await S.signIn(f.get("email").trim(), f.get("password"), captchaToken(e.target)); await enter(); }); });
$("#signupForm").addEventListener("submit", e => { e.preventDefault(); const f = new FormData(e.target);
  busy(e.target, async () => {
    const r = await S.signUp(f.get("email").trim(), f.get("password"), f.get("name").trim(), captchaToken(e.target), f.get("username").trim());
    if (r.needsConfirm) { setAuthMode("login"); msg($("#authMsg"), "ok", "Account created! Check your email to confirm it, then sign in."); }
    else await enter();
  }); });
$("#forgotForm").addEventListener("submit", e => { e.preventDefault(); const f = new FormData(e.target);
  busy(e.target, async () => { await S.resetPassword(f.get("email").trim(), captchaToken(e.target)); msg($("#authMsg"), "ok", "If that email has an account, a reset link is on its way."); }); });
$("#resetForm").addEventListener("submit", e => { e.preventDefault(); const f = new FormData(e.target);
  busy(e.target, async () => {
    if (f.get("password") !== f.get("password2")) throw new Error("The passwords don't match");
    await S.updatePassword(f.get("password")); history.replaceState(null, "", location.pathname); toast("Password updated"); await enter();
  }); });
/* "Last used" — how this browser last signed in (never the password), so signing back in is quick */
const LAST_KEY = "sp:last_login";
const lastLogin = () => { try { return JSON.parse(localStorage.getItem(LAST_KEY) || "null"); } catch (e) { return null; } };
const notePending = (method, id) => { try { sessionStorage.setItem("sp:pending_login", JSON.stringify({ method, id: id || "" })); } catch (e) {} };
const commitLastLogin = () => {
  try { const p = sessionStorage.getItem("sp:pending_login"); if (p) { localStorage.setItem(LAST_KEY, p); sessionStorage.removeItem("sp:pending_login"); } } catch (e) {}
};
const forgetLastLogin = () => { try { localStorage.removeItem(LAST_KEY); } catch (e) {} };
function showLastUsed() {
  $$(".last-used").forEach(e => e.remove());
  const l = lastLogin(); if (!l) return;
  const tag = '<span class="last-used">Last used</span>';
  if (l.method === "email") { const f = $("#loginForm [name=email]"); if (f && !f.value && l.id) f.value = l.id; const b = $("#loginForm button[type=submit]"); b && b.insertAdjacentHTML("beforeend", tag); }
  else { const b = l.method === "discord" ? $("#discordLogin") : $(`#socialWrap [data-provider="${l.method}"]`); b && b.insertAdjacentHTML("beforeend", tag); }
}
const socialSignIn = async pv => { try { window.SPRemember.set($("#rememberMe").checked); markFreshAuth(); notePending(pv); await S.signInWith(pv); } catch (e) { msg($("#authMsg"), "err", e.message); } };
$("#discordLogin").addEventListener("click", () => socialSignIn("discord"));
$$("#socialWrap [data-provider]").forEach(b => b.addEventListener("click", () => socialSignIn(b.dataset.provider)));
/* Sign out lives in the site header's account menu (js/nav.js); it asks here first */
document.addEventListener("sp:signout", e => { if (dirty) { e.preventDefault(); confirmLeave(); } });
/* the header's "My Account" links to admin.html#/me, which only changes the hash when already here */
addEventListener("hashchange", () => {
  const r = (location.hash.match(/^#\/([\w-]+)/) || [])[1];
  if (!ACC || !r || r === route) return;
  if (dirty) { history.replaceState(null, "", "#/" + route); confirmLeave(); } else go(r);
});
$("#resetDemo").addEventListener("click", async e => { e.preventDefault(); S.resetDemo(); location.reload(); });

/* "Remember this computer": the 60 days start once sign-in (incl. two-factor) is complete */
function markFreshAuth() { try { sessionStorage.setItem("sp:fresh_auth", "1"); } catch (e) {} }
function completeFreshAuth() {
  let fresh = false; try { fresh = sessionStorage.getItem("sp:fresh_auth") === "1"; sessionStorage.removeItem("sp:fresh_auth"); } catch (e) {}
  if (fresh && window.SPRemember.active()) window.SPRemember.set(true);
  commitLastLogin();
}

async function enter() {
  ACC = await S.access();
  if (!ACC) { showAuth(); return; }
  if (ACC.active === false) { await S.signOut(); showAuth(); msg($("#authMsg"), "err", "This account has been disabled. Contact the Super Admin."); return; }
  if (S.mfaSupported) {
    const a = await S.aal();
    if (a.nextLevel === "aal2" && a.currentLevel !== "aal2") return showMfa("challenge");
    if (ACC.is_super && !ACC.has_mfa) return showMfa("enroll");
  }
  completeFreshAuth();
  $("#authView").classList.add("hide"); $("#appView").classList.remove("hide");
  buildNav();
  go((location.hash.match(/^#\/([\w-]+)/) || [])[1] || "dashboard", true);
}

/* ======================= TWO-FACTOR ======================= */
function enrollWidget(box, onDone, defaultName) {
  box.innerHTML = `<p class="muted">Setting up…</p>`;
  S.mfaEnroll(defaultName || "Phone").then(e => {
    box.innerHTML = `<ol style="margin:0 0 10px 18px;padding:0;font-size:16px">
        <li>Open an authenticator app (Google Authenticator, Microsoft Authenticator, Authy, 1Password…)</li>
        <li>Scan this code, or type the key below</li><li>Enter the 6-digit code it shows</li></ol>
      <img class="qr" alt="QR code for your authenticator app" src="${esc(e.qr)}">
      <div class="secret">${esc(e.secret)}</div>
      <label class="field"><span>6-digit code</span><input class="inp code-inp" inputmode="numeric" autocomplete="one-time-code" maxlength="6" data-code></label>
      <button class="btn primary block" data-verify>Turn on two-factor</button><div data-m style="margin-top:10px"></div>`;
    const go2 = async () => { const btn = $("[data-verify]", box); btn.disabled = true;
      try { await S.mfaVerify(e.factorId, $("[data-code]", box).value); onDone(); }
      catch (err) { msg($("[data-m]", box), "err", "That code didn't work — check the time on your phone and try the newest code."); btn.disabled = false; } };
    $("[data-verify]", box).addEventListener("click", go2);
    $("[data-code]", box).addEventListener("keydown", ev => { if (ev.key === "Enter") go2(); });
    $("[data-code]", box).focus();
  }).catch(err => { box.innerHTML = `<div class="msg err">${esc(err.message)}</div>`; });
}
async function showMfa(kind) {
  $("#appView").classList.add("hide"); $("#authView").classList.remove("hide");
  ["login", "signup", "forgot", "reset"].forEach(x => $("#" + x + "Form").classList.add("hide"));
  $(".auth-links").classList.add("hide"); $("#discordWrap").classList.add("hide"); $("#socialWrap").classList.add("hide"); msg($("#authMsg"));
  const v = $("#mfaView"); v.classList.remove("hide");
  const done = async () => { toast("Two-factor verified"); await enter(); };
  if (kind === "challenge") {
    $("#authTitle").textContent = "Two-Factor Check"; $("#authSub").textContent = "Enter the code from your authenticator app";
    const fs = await S.mfaFactors();
    v.innerHTML = `${fs.length > 1 ? `<label class="field"><span>Authenticator</span><select class="inp" id="mfaWhich">${fs.map(x => `<option value="${esc(x.id)}">${esc(x.friendly_name || "Authenticator")}</option>`).join("")}</select></label>` : ""}
      <label class="field"><span>6-digit code</span><input class="inp code-inp" inputmode="numeric" autocomplete="one-time-code" maxlength="6" id="mfaCode"></label>
      <button class="btn primary block" id="mfaGo">Verify</button><div id="mfaMsg" style="margin-top:10px"></div>
      <p style="text-align:center;margin:14px 0 0"><a id="mfaOut" style="cursor:pointer;font-size:15px">Sign out</a></p>`;
    const go2 = async () => { $("#mfaGo").disabled = true;
      try { await S.mfaVerify($("#mfaWhich") ? $("#mfaWhich").value : fs[0].id, $("#mfaCode").value); await done(); }
      catch (e) { msg($("#mfaMsg"), "err", "That code didn't work — try the newest one."); $("#mfaGo").disabled = false; } };
    $("#mfaGo").addEventListener("click", go2); $("#mfaCode").addEventListener("keydown", e => e.key === "Enter" && go2()); $("#mfaCode").focus();
  } else {
    $("#authTitle").textContent = "Protect Your Account"; $("#authSub").textContent = "Super Admin accounts must use two-factor login";
    v.innerHTML = `<div id="enrollBox"></div><p style="text-align:center;margin:14px 0 0"><a id="mfaOut" style="cursor:pointer;font-size:15px">Sign out</a></p>`;
    enrollWidget($("#enrollBox"), done);
  }
  $("#mfaOut").addEventListener("click", async () => { await S.signOut(); ACC = null; showAuth(); });
}

/* ======================= NAV ======================= */
function navItems() {
  const items = [{ id: "dashboard", label: "Dashboard", icon: "⌂", grp: null }];
  SP.SECTIONS.forEach(s => can(s.perm) && items.push({ id: "edit-" + s.id, label: s.label, icon: s.icon, grp: "Edit Website" }));
  if (can("content.roster")) items.push({ id: "roster", label: "Roster & Raid Teams", icon: "⚑", grp: "Edit Website" });
  if (can("stream.manage")) items.push({ id: "stream", label: "Twitch Stream", icon: "▶", grp: "Edit Website" });
  if (can("applications.view")) items.push({ id: "applications", label: "Applications", icon: "✉", grp: "Guild" });
  items.push({ id: "raids", label: "Raid nights", icon: "☠", grp: "Guild" });
  if (ACC && ACC.active && ACC.role_id) items.push({ id: "parses", label: "Parses & gear", icon: "⚔", grp: "Guild", href: "parses.html" });
  if (ACC && ACC.active && ACC.role_id) items.push({ id: "groups", label: "Group Finder", icon: "⚑", grp: "Guild", href: "groups.html" });
  if (can("users.manage")) items.push({ id: "accounts", label: "Accounts", icon: "☻", grp: "Administration" });
  if (can("roles.manage")) items.push({ id: "ranks", label: "Ranks & Permissions", icon: "♛", grp: "Administration" });
  if (can("settings.manage")) items.push({ id: "settings", label: "Settings", icon: "⚙", grp: "Administration" });
  items.push({ id: "me", label: "My Account", icon: "✎", grp: "You" });
  return items;
}
let newApps = 0;
function buildNav() {
  let html = "", last;
  navItems().forEach(it => {
    if (it.grp !== last && it.grp) html += `<div class="grp">${esc(it.grp)}</div>`;
    last = it.grp;
    if (it.href) { html += `<a class="nav" href="${esc(it.href)}"><i>${it.icon}</i>${esc(it.label)} ↗</a>`; return; }
    html += `<a class="nav" data-r="${it.id}"><i>${it.icon}</i>${esc(it.label)}${it.id === "applications" && newApps ? `<span class="dot" title="${newApps} new"></span>` : ""}</a>`;
  });
  $("#sideNav").innerHTML = html;
  $$("#sideNav a.nav[data-r]").forEach(a => a.addEventListener("click", () => go(a.dataset.r)));
  $("#mobileNav").innerHTML = navItems().filter(it => !it.href).map(it => `<option value="${it.id}">${esc((it.grp ? it.grp + " · " : "") + it.label)}</option>`).join("");
  $("#mobileNav").onchange = e => go(e.target.value);
  $("#meBox").innerHTML = `<b>${avatar(ACC.avatar_url, "", 22)}${esc(ACC.display_name || ACC.email)}</b><span class="rank-pill ${ACC.is_super ? "super" : ""}">${esc(ACC.role || "No rank")}</span>`;
  $("#demoStrip").classList.toggle("hide", S.mode !== "demo");
  $$("#sideNav a.nav").forEach(a => a.classList.toggle("on", a.dataset.r === route));
}
function confirmLeave() { toast("You have unsaved changes — save or discard them first."); flashSave(); return false; }
function flashSave() { const s = $("#saveState"); s.animate([{ transform: "scale(1)" }, { transform: "scale(1.15)" }, { transform: "scale(1)" }], { duration: 400 }); }
function setDirty(v) {
  dirty = v;
  $("#saveState").textContent = v ? "● Unsaved changes" : "";
  $("#saveState").classList.toggle("dirty", v);
  $("#saveBtn").classList.toggle("hide", !v); $("#discardBtn").classList.toggle("hide", !v);
}
window.addEventListener("beforeunload", e => { if (dirty) { e.preventDefault(); e.returnValue = ""; } });

function go(r, force) {
  if (!force && dirty) return confirmLeave();
  const allowed = navItems().filter(i => !i.href).map(i => i.id);
  if (!allowed.includes(r)) r = "dashboard";
  route = r; setDirty(false); W = null;
  history.replaceState(null, "", "#/" + r);
  $$("#sideNav a.nav").forEach(a => a.classList.toggle("on", a.dataset.r === r));
  $("#mobileNav").value = r;
  const it = navItems().find(i => i.id === r);
  $("#pageTitle").textContent = it ? it.label : "";
  $("#page").innerHTML = `<p class="muted">Loading…</p>`;
  window.scrollTo(0, 0);
  const pages = { dashboard: pgDashboard, roster: pgRoster, stream: pgStream, applications: pgApps, accounts: pgAccounts, ranks: pgRanks, settings: pgSettings, me: pgMe, raids: pgRaids };
  (r.startsWith("edit-") ? () => pgSection(r.slice(5)) : pages[r])().catch(e => {
    $("#page").innerHTML = `<div class="msg err">${esc(e.message || e)}</div>`;
  });
}
$("#saveBtn").addEventListener("click", () => saveHandler && saveHandler());
$("#discardBtn").addEventListener("click", () => { setDirty(false); go(route, true); toast("Changes discarded"); });
let saveHandler = null;

/* ======================= FORM BUILDER ======================= */
const getAt = (o, path) => path.split(".").reduce((a, k) => (a == null ? a : a[k]), o);
function setAt(o, path, v) { const ks = path.split("."); const last = ks.pop(); const t = ks.reduce((a, k) => a[k], o); t[last] = v; }

function fieldHTML(f, val, path) {
  const w = f.w ? ` w${f.w}` : "";
  const ph = f.placeholder ? ` placeholder="${esc(f.placeholder)}"` : "";
  if (f.type === "bool")
    return `<div class="field${w}"><span>${esc(f.label)}</span><label class="switch"><input type="checkbox" data-p="${path}" ${val ? "checked" : ""}><em>${val ? "On" : "Off"}</em></label></div>`;
  if (f.type === "textarea")
    return `<label class="field${w}"><span>${esc(f.label)}</span><textarea data-p="${path}" rows="${f.rows || 3}"${ph}>${esc(val)}</textarea>${f.help ? `<small>${esc(f.help)}</small>` : ""}</label>`;
  if (f.type === "select")
    return `<label class="field${w}"><span>${esc(f.label)}</span><select data-p="${path}">${f.options.map(([v, l]) => `<option value="${esc(v)}" ${String(val) === String(v) ? "selected" : ""}>${esc(l)}</option>`).join("")}</select></label>`;
  if (f.type === "list") {
    const items = val || [];
    return `<div class="field"><span>${esc(f.label)}</span>
      <div class="list" data-list="${path}">${items.map((it, i) => `
        <div class="li"><div class="li-num">${esc(f.itemLabel)} ${i + 1}</div>
          <div class="li-tools">
            <button type="button" title="Move up" data-act="up" data-l="${path}" data-i="${i}" ${i === 0 ? "disabled" : ""}>▲</button>
            <button type="button" title="Move down" data-act="down" data-l="${path}" data-i="${i}" ${i === items.length - 1 ? "disabled" : ""}>▼</button>
            <button type="button" title="Duplicate" data-act="dup" data-l="${path}" data-i="${i}">⧉</button>
            <button type="button" class="del" title="Remove" data-act="del" data-l="${path}" data-i="${i}">✕</button>
          </div>
          <div class="fgrid">${f.fields.map(sf => fieldHTML(sf, it[sf.key], `${path}.${i}.${sf.key}`)).join("")}</div>
        </div>`).join("")}</div>
      <button type="button" class="btn sm" data-act="add" data-l="${path}">+ Add ${esc(f.itemLabel)}</button></div>`;
  }
  const type = { url: "url", number: "number", time: "time" }[f.type] || "text";
  return `<label class="field${w}"><span>${esc(f.label)}</span><input type="${type}" data-p="${path}" value="${esc(val)}"${ph}>${f.help ? `<small>${esc(f.help)}</small>` : ""}</label>`;
}
function blankItem(f) { const o = {}; f.fields.forEach(sf => (o[sf.key] = sf.type === "bool" ? false : sf.type === "number" ? 0 : sf.type === "select" ? sf.options[0][0] : "")); return o; }
function findListField(fields, path) {
  // path like "news" or "nights"
  return fields.find(f => f.key === path);
}
function bindForm(root, fields, onChange) {
  root.addEventListener("input", e => {
    const el = e.target; const p = el.dataset.p; if (!p) return;
    let v = el.type === "checkbox" ? el.checked : el.type === "number" ? (el.value === "" ? 0 : +el.value) : el.value;
    if (el.type === "checkbox") el.nextElementSibling.textContent = v ? "On" : "Off";
    setAt(W, p, v); setDirty(true); onChange && onChange(p);
  });
  root.addEventListener("change", e => { if (e.target.tagName === "SELECT" && e.target.dataset.p) { setAt(W, e.target.dataset.p, e.target.value); setDirty(true); onChange && onChange(e.target.dataset.p); } });
  root.addEventListener("click", e => {
    const b = e.target.closest("button[data-act]"); if (!b) return;
    const lp = b.dataset.l, arr = getAt(W, lp), i = +b.dataset.i, f = findListField(fields, lp);
    if (b.dataset.act === "add") { f.addTop ? arr.unshift(blankItem(f)) : arr.push(blankItem(f)); }
    if (b.dataset.act === "del") arr.splice(i, 1);
    if (b.dataset.act === "dup") arr.splice(i + 1, 0, clone(arr[i]));
    if (b.dataset.act === "up" && i > 0) [arr[i - 1], arr[i]] = [arr[i], arr[i - 1]];
    if (b.dataset.act === "down" && i < arr.length - 1) [arr[i + 1], arr[i]] = [arr[i], arr[i + 1]];
    setDirty(true);
    const y = window.scrollY; root._render(); window.scrollTo(0, y);
  });
}

/* ======================= PAGES ======================= */
async function freshContent() { C = await S.loadContent(); return C; }

async function pgDashboard() {
  await freshContent();
  let apps = [], users = [], meta = [];
  try { if (can("applications.view")) apps = await S.listApplications(); } catch (e) {}
  try { if (can("users.manage")) users = await S.listUsers(); } catch (e) {}
  try { meta = await S.contentMeta(); } catch (e) {}
  newApps = apps.filter(a => a.status === "new").length; buildNav();
  const perms = ACC.is_super ? ["Everything (Super Admin)"] : (ACC.permissions || []).map(p => (SP.PERMS.find(x => x.id === p) || { label: p }).label);
  const quick = navItems().filter(i => i.id !== "dashboard" && i.id !== "me");
  const secLabel = k => (SP.SECTIONS.find(s => s.id === k) || { label: { stream: "Twitch Stream", auth: "Sign-in settings", roster: "Roster & Raid Teams" }[k] || k }).label;
  $("#page").innerHTML = `
    <div class="stat-grid">
      <div class="stat"><div class="l">Signed in as</div><div class="n" style="font-size:20px">${esc(ACC.display_name || ACC.email)}</div><span class="rank-pill ${ACC.is_super ? "super" : ""}">${esc(ACC.role || "No rank")}</span></div>
      ${can("applications.view") ? `<div class="stat"><div class="l">New applications</div><div class="n">${newApps}</div><a class="muted" data-go="applications" style="cursor:pointer">Open inbox →</a></div>` : ""}
      ${can("users.manage") ? `<div class="stat"><div class="l">Accounts</div><div class="n">${users.length}</div><span class="muted">${users.filter(u => !u.active).length} disabled</span></div>` : ""}
      <div class="stat"><div class="l">Backend</div><div class="n" style="font-size:18px">${S.mode === "demo" ? "Demo mode" : "Connected"}</div><span class="muted">${S.mode === "demo" ? "Saves in this browser only" : "Supabase database"}</span></div>
    </div>
    ${quick.length ? `<div class="panelbox"><h2>What you can edit</h2><p class="help">Pick a section — every box on the website is editable here.</p>
      <div class="quick">${quick.map(i => `<a data-go="${i.id}"><span>${i.icon} ${esc(i.label)}</span></a>`).join("")}</div></div>`
      : `<div class="panelbox"><h2>Welcome, ${esc(ACC.display_name || "member")}!</h2>
          <p class="help">You're signed in as a guild <b>${esc(ACC.role || "Member")}</b>. Here's what's on the guild site:</p>
          <div class="quick">
            <a href="./#roster" target="_blank"><span>⚑ Roster & Raid Teams</span><small>See who's in which raid team</small></a>
            <a href="./#raids" target="_blank"><span>☠ Raid Schedule</span><small>Raid nights and progression</small></a>
            <a href="./#accomplishments" target="_blank"><span>♛ Accomplishments</span><small>Kills, firsts and blunders</small></a>
            <a data-go="raids"><span>☠ Raid nights</span><small>Live raid map, pair a Raid Logger</small></a>
            <a data-go="me"><span>✎ My Account</span><small>Name, linked accounts, password, two-factor</small></a>
          </div>
          ${ACC.has_password === false ? `<p class="help" style="margin:14px 0 0">Becoming an officer? Officer and admin ranks need an email account with a password — add one under <a data-go="me" style="cursor:pointer">My Account</a>.</p>` : ""}
        </div>`}
    ${perms.length ? `<div class="panelbox"><h2>Your permissions</h2><div class="perm-list">${perms.map(p => `<span>${esc(p)}</span>`).join("")}</div></div>` : ""}
    ${meta.length ? `<div class="panelbox"><h2>Recent edits</h2><table class="tbl"><thead><tr><th>Section</th><th>Last saved</th></tr></thead><tbody>
      ${meta.sort((a, b) => (b.updated_at || "").localeCompare(a.updated_at || "")).slice(0, 8).map(m => `<tr><td>${esc(secLabel(m.key))}</td><td>${fmtDate(m.updated_at)}</td></tr>`).join("")}</tbody></table></div>` : ""}`;
  $$("[data-go]", $("#page")).forEach(a => a.addEventListener("click", () => go(a.dataset.go)));
}

async function pgSection(id) {
  const sec = SP.SECTIONS.find(s => s.id === id);
  await freshContent();
  W = clone(C[id]);
  const page = $("#page");
  page.innerHTML = `<div class="panelbox"><h2>${esc(sec.label)}</h2><p class="help">${esc(sec.help || "Edit any box below, then press Save changes. The website updates right away.")}</p>
    <div class="fgrid" id="form"></div></div>
    <div class="savebar"><button class="btn ghost" id="restoreDefaults">Restore defaults</button><button class="btn primary" id="save2">Save changes</button></div>`;
  const form = $("#form");
  form._render = () => { form.innerHTML = sec.fields.map(f => fieldHTML(f, W[f.key], f.key)).join(""); };
  form._render(); bindForm(form, sec.fields);
  saveHandler = async () => {
    try { await S.saveContent(id, W); C[id] = clone(W); setDirty(false); toast(`${sec.label} saved — live on the website`); }
    catch (e) { toast("Save failed: " + e.message, 5000); }
  };
  $("#save2").addEventListener("click", saveHandler);
  $("#restoreDefaults").addEventListener("click", () => { W = clone(SP.DEFAULTS[id]); form._render(); setDirty(true); toast("Defaults loaded — press Save to apply"); });
}

async function pgRoster() {
  await freshContent();
  W = clone(C.roster);
  const uid = () => "m" + Math.random().toString(36).slice(2, 9);
  const normalize = () => {
    W.teams.forEach(t => {
      if (!t.id) t.id = "t" + Math.random().toString(36).slice(2, 7);
      t.size = Math.min(Math.max(Math.floor(+t.size) || 10, 1), 40);
      t.slots = Array.from({ length: t.size }, (_, i) => (t.slots || [])[i] || null);
      const ids = new Set(W.members.map(m => m.id)); t.slots = t.slots.map(id => (id && ids.has(id) ? id : null));
    });
  };
  normalize();
  let view = "builder", teamId = (W.teams[0] || {}).id, selected = null, inspect = null;
  let fCls = "All", fRole = "All", fQ = "", hint = "";
  const page = $("#page");
  const byId = id => W.members.find(m => m.id === id);
  const team = () => W.teams.find(t => t.id === teamId) || W.teams[0];
  const rankNames = () => W.guildRanks.map(r => r.name).filter(Boolean);
  const changed = () => { setDirty(true); draw(); };
  const opt = (list, cur) => list.map(v => `<option ${v === cur ? "selected" : ""}>${esc(v)}</option>`).join("");
  function place(id, idx) {
    const t = team(), j = t.slots.indexOf(id);
    if (j === idx) return;
    if (j >= 0) t.slots[j] = t.slots[idx];
    t.slots[idx] = id; changed();
  }
  function removeMember(id) {
    W.members = W.members.filter(m => m.id !== id);
    W.teams.forEach(t => (t.slots = t.slots.map(s => (s === id ? null : s))));
    if (inspect === id) inspect = null; if (selected === id) selected = null; changed();
  }

  function draw() {
    const y = window.scrollY;
    page.innerHTML = `<div class="tabs-mini">
      <button data-view="builder" class="${view === "builder" ? "on" : ""}">Raid Builder</button>
      <button data-view="members" class="${view === "members" ? "on" : ""}">Guild Members (${W.members.length})</button>
      <button data-view="setup" class="${view === "setup" ? "on" : ""}">Guild Ranks & Teams</button></div>
      <div id="rview"></div>
      <div class="savebar"><button class="btn primary" id="save2">Save changes</button></div>`;
    $$(".tabs-mini button", page).forEach(b => b.addEventListener("click", () => { view = b.dataset.view; draw(); }));
    $("#save2").addEventListener("click", saveHandler);
    ({ builder: drawBuilder, members: drawMembers, setup: drawSetup })[view]();
    window.scrollTo(0, y);
  }

  /* ---------------- raid builder ---------------- */
  function drawBuilder() {
    const t = team(); const inTeam = new Set(t.slots.filter(Boolean));
    const pool = W.members.filter(m => (fCls === "All" || m.cls === fCls) && (fRole === "All" || m.role === fRole) && (!fQ || m.name.toLowerCase().includes(fQ)))
      .sort((a, b) => (inTeam.has(a.id) - inTeam.has(b.id)) || a.name.localeCompare(b.name));
    const mem = t.slots.map(byId);
    const rc = r => mem.filter(m => m && m.role === r).length;
    const insp = inspect && byId(inspect);
    $("#rview").innerHTML = `<div class="rb">
      <div class="panelbox rb-pool">
        <div style="display:flex;justify-content:space-between;align-items:center"><span class="lbl">Members</span><button class="btn sm" id="newMem">+ New</button></div>
        <input class="inp" id="poolQ" placeholder="Search…" value="${esc(fQ)}" style="margin-top:8px">
        <div class="rb-filters"><button class="txt ${fCls === "All" ? "on" : ""}" data-fc="All">All</button>${SP.CLASSES.map(c => `<button data-fc="${c}" class="${fCls === c ? "on" : ""}" title="${c}">${SP.emblem(c, 24)}</button>`).join("")}</div>
        <div class="rb-filters"><button class="txt ${fRole === "All" ? "on" : ""}" data-fr="All">Any role</button>${SP.ROLES.map(r => `<button class="txt ${fRole === r ? "on" : ""}" data-fr="${r}">${SP.roleIcon(r, 11)} ${r}</button>`).join("")}</div>
        <div class="pool-list" id="pool">${pool.map(m => `<div class="chip-m ${selected === m.id ? "sel" : ""} ${inTeam.has(m.id) ? "in" : ""}" draggable="true" data-mid="${esc(m.id)}" style="--cc:${SP.classColor(m.cls)}">
          ${SP.emblem(m.cls, 20)}<span class="nm">${esc(m.name)}</span>${SP.roleIcon(m.role, 13)}${inTeam.has(m.id) ? '<span class="tag">IN</span>' : ""}</div>`).join("") || `<p class="empty-note" style="font-size:15px">No members yet — add some with + New or in Guild Members.</p>`}</div>
      </div>
      <div>
        <div class="team-row">${W.teams.map(x => `<button data-team="${esc(x.id)}" class="${x.id === t.id ? "on" : ""}">${esc(x.name)}<small>${x.slots.filter(Boolean).length}/${x.size}</small></button>`).join("")}</div>
        <div class="panelbox">
          <div class="fgrid"><label class="field w2"><span>Team name</span><input class="inp" id="tName" value="${esc(t.name)}"></label>
            <label class="field w3"><span>Note (shown on the site)</span><input class="inp" id="tNote" value="${esc(t.note || "")}" placeholder="e.g. Tuesday 7:30 PM"></label>
            <div class="field w1"><span>&nbsp;</span><button class="btn sm ghost" id="clearTeam">Clear team</button></div></div>
          <div class="role-counts" style="margin-bottom:10px">${SP.ROLES.map(r => `<span>${SP.roleIcon(r, 15)} ${rc(r)} ${r}</span>`).join("")}<span>${mem.filter(Boolean).length}/${t.size} filled</span></div>
          <div class="hint">${esc(hint || (selected ? `Placing ${byId(selected) ? byId(selected).name : ""} — click a spot (or drag).` : "Drag members into spots, drag between spots to swap, or drag back to the list to remove."))}</div>
          <div class="groups edit">${Array.from({ length: Math.ceil(t.size / 5) }, (_, g) => `<div class="rgrp"><div class="rgrp-h">Group ${g + 1}</div>${
            mem.slice(g * 5, g * 5 + 5).map((m, k) => { const i = g * 5 + k;
              return m ? `<div class="slot filled ${inspect === m.id ? "inspect" : ""}" draggable="true" data-idx="${i}" data-mid="${esc(m.id)}" style="--cc:${SP.classColor(m.cls)}">${SP.emblem(m.cls, 22)}<span class="nm">${esc(m.name)}</span>${SP.roleIcon(m.role, 14)}<button class="x" data-rm="${i}" title="Remove from team">✕</button></div>`
                : `<div class="slot empty ${selected ? "armed" : ""}" data-idx="${i}">${selected ? "Place here" : "Open spot"}</div>`; }).join("")}</div>`).join("")}</div>
        </div>
        ${insp ? `<div class="panelbox"><h2>Edit member</h2><p class="help">Changes apply everywhere this member appears.</p>${memberForm(insp)}</div>` : ""}
      </div></div>`;
    hint = "";
    bindBuilder();
  }
  function memberForm(m) {
    return `<div class="fgrid" data-edit-mid="${esc(m.id)}">
      <label class="field w2"><span>Name</span><input class="inp" data-mf="name" maxlength="24" value="${esc(m.name)}"></label>
      <label class="field w2"><span>Guild rank</span><select class="inp" data-mf="rank">${opt(rankNames(), m.rank)}</select></label>
      <label class="field w1"><span>Level</span><input class="inp" data-mf="level" type="number" min="1" max="60" value="${esc(m.level || "")}"></label>
      <label class="field w1"><span>Role</span><select class="inp" data-mf="role">${opt(SP.ROLES, m.role)}</select></label>
      <div class="field"><span>Class — <b style="color:${SP.classColor(m.cls)}">${esc(m.cls)}</b></span><div class="class-pick">${SP.CLASSES.map(c => `<button type="button" data-pick="${c}" class="${m.cls === c ? "on" : ""}" title="${c}">${SP.emblem(c, 30)}</button>`).join("")}</div></div>
      <label class="field w4"><span>Note</span><input class="inp" data-mf="note" maxlength="80" value="${esc(m.note || "")}"></label>
      <div class="field w2"><span>&nbsp;</span><button class="btn sm danger" data-delmem="${esc(m.id)}">Remove from guild</button></div></div>`;
  }
  function bindMemberForm(root) {
    $$("[data-edit-mid]", root).forEach(box => {
      const m = byId(box.dataset.editMid);
      $$("[data-mf]", box).forEach(el => el.addEventListener("change", () => {
        m[el.dataset.mf] = el.type === "number" ? (+el.value || null) : el.value; changed(); }));
      $$("[data-pick]", box).forEach(b => b.addEventListener("click", () => { m.cls = b.dataset.pick; changed(); }));
      const del = $("[data-delmem]", box);
      del.addEventListener("click", () => {
        if (!del.dataset.armed) { del.dataset.armed = 1; del.textContent = "Click again to remove"; setTimeout(() => { delete del.dataset.armed; del.textContent = "Remove from guild"; }, 3000); return; }
        removeMember(m.id); toast(`${m.name} removed — press Save to apply`); });
    });
  }
  function bindBuilder() {
    const r = $("#rview");
    $("#poolQ").addEventListener("input", e => { fQ = e.target.value.toLowerCase(); const p = e.target.selectionStart; draw(); const n = $("#poolQ"); n.focus(); n.setSelectionRange(p, p); });
    $$("[data-fc]", r).forEach(b => b.addEventListener("click", () => { fCls = b.dataset.fc; draw(); }));
    $$("[data-fr]", r).forEach(b => b.addEventListener("click", () => { fRole = b.dataset.fr; draw(); }));
    $$("[data-team]", r).forEach(b => b.addEventListener("click", () => { teamId = b.dataset.team; selected = null; draw(); }));
    $("#tName").addEventListener("change", e => { team().name = e.target.value.trim() || team().name; changed(); });
    $("#tNote").addEventListener("change", e => { team().note = e.target.value; changed(); });
    $("#clearTeam").addEventListener("click", e => { const b = e.target;
      if (!b.dataset.armed) { b.dataset.armed = 1; b.textContent = "Click again"; setTimeout(() => { delete b.dataset.armed; b.textContent = "Clear team"; }, 2500); return; }
      team().slots = team().slots.map(() => null); changed(); });
    $("#newMem").addEventListener("click", () => {
      const m = { id: uid(), name: "New member", cls: fCls !== "All" ? fCls : "Warrior", role: fRole !== "All" ? fRole : "DPS", rank: rankNames().slice(-2)[0] || "", level: 60, note: "" };
      W.members.push(m); inspect = m.id; selected = m.id; changed();
      setTimeout(() => { const n = $('[data-mf="name"]'); n && (n.focus(), n.select()); }, 30); });
    $$("#pool .chip-m").forEach(c => {
      c.addEventListener("click", () => { selected = selected === c.dataset.mid ? null : c.dataset.mid; inspect = c.dataset.mid; draw(); });
      c.addEventListener("dragstart", e => e.dataTransfer.setData("text/plain", JSON.stringify({ src: "pool", id: c.dataset.mid })));
    });
    const pl = $("#pool");
    pl.addEventListener("dragover", e => { e.preventDefault(); pl.classList.add("over"); });
    pl.addEventListener("dragleave", () => pl.classList.remove("over"));
    pl.addEventListener("drop", e => { e.preventDefault(); pl.classList.remove("over");
      const d = JSON.parse(e.dataTransfer.getData("text/plain") || "{}");
      if (d.src === "slot") { team().slots[d.idx] = null; changed(); } });
    $$(".groups.edit .slot", r).forEach(s => {
      const idx = +s.dataset.idx;
      s.addEventListener("click", e => {
        if (e.target.closest(".x")) { team().slots[+e.target.closest(".x").dataset.rm] = null; changed(); return; }
        if (selected) { const id = selected; selected = null; place(id, idx); return; }
        if (s.dataset.mid) { inspect = s.dataset.mid; draw(); }
      });
      if (s.dataset.mid) s.addEventListener("dragstart", e => e.dataTransfer.setData("text/plain", JSON.stringify({ src: "slot", idx, id: s.dataset.mid })));
      s.addEventListener("dragover", e => { e.preventDefault(); s.classList.add("over"); });
      s.addEventListener("dragleave", () => s.classList.remove("over"));
      s.addEventListener("drop", e => { e.preventDefault(); s.classList.remove("over");
        const d = JSON.parse(e.dataTransfer.getData("text/plain") || "{}");
        if (d.src === "pool") place(d.id, idx);
        if (d.src === "slot" && d.idx !== idx) { const t = team(); [t.slots[d.idx], t.slots[idx]] = [t.slots[idx], t.slots[d.idx]]; changed(); }
      });
    });
    bindMemberForm(r);
  }

  /* ---------------- guild members ---------------- */
  function drawMembers() {
    const ro = {}; rankNames().forEach((n, i) => (ro[n] = i));
    const list = W.members.slice().sort((a, b) => ((ro[a.rank] ?? 99) - (ro[b.rank] ?? 99)) || a.name.localeCompare(b.name));
    $("#rview").innerHTML = `
      <div class="panelbox"><h2>Add members</h2><p class="help">One per line: <b>Name, Class, Role, Rank</b> — only the name is required. e.g. <i>Frostyfingers, Mage, DPS, Raider</i></p>
        <label class="field"><textarea class="inp" id="bulk" rows="3" placeholder="Shieldwallsy, Warrior, Tank, Officer&#10;Holyheals, Priest, Healer"></textarea></label>
        <div style="display:flex;justify-content:flex-end"><button class="btn" id="bulkAdd">+ Add to roster</button></div></div>
      <div class="panelbox"><h2>Guild members (${W.members.length})</h2>
      <table class="tbl gm-table"><thead><tr><th></th><th>Name</th><th>Class</th><th>Role</th><th>Rank</th><th>Lvl</th><th>Note</th><th></th></tr></thead><tbody>
      ${list.map(m => `<tr data-mid="${esc(m.id)}"><td>${SP.emblem(m.cls, 24)}</td>
        <td><input class="inp" data-mf="name" maxlength="24" value="${esc(m.name)}" style="color:${SP.classColor(m.cls)};font-family:Cinzel,serif;font-weight:700;font-size:13.5px"></td>
        <td><select class="inp" data-mf="cls">${opt(SP.CLASSES, m.cls)}</select></td>
        <td><select class="inp" data-mf="role">${opt(SP.ROLES, m.role)}</select></td>
        <td><select class="inp" data-mf="rank">${opt(rankNames(), m.rank)}</select></td>
        <td><input class="inp" data-mf="level" type="number" min="1" max="60" value="${esc(m.level || "")}" style="width:64px"></td>
        <td><input class="inp" data-mf="note" maxlength="80" value="${esc(m.note || "")}"></td>
        <td><button class="btn sm danger" data-del>✕</button></td></tr>`).join("") || `<tr><td colspan="8" class="empty-note">No members yet.</td></tr>`}
      </tbody></table></div>`;
    $$("tr[data-mid]", page).forEach(tr => {
      const m = byId(tr.dataset.mid);
      $$("[data-mf]", tr).forEach(el => el.addEventListener("change", () => { m[el.dataset.mf] = el.type === "number" ? (+el.value || null) : el.value; changed(); }));
      const d = $("[data-del]", tr);
      d.addEventListener("click", () => { if (!d.dataset.armed) { d.dataset.armed = 1; d.textContent = "Sure?"; setTimeout(() => { delete d.dataset.armed; d.textContent = "✕"; }, 2500); return; } removeMember(m.id); });
    });
    $("#bulkAdd").addEventListener("click", () => {
      const lc = s => (s || "").trim().toLowerCase();
      const findIn = (arr, v) => arr.find(x => lc(x) === lc(v));
      let n = 0;
      $("#bulk").value.split("\n").map(l => l.split(",").map(x => x.trim())).filter(p => p[0]).forEach(([name, cls, role, rank]) => {
        W.members.push({ id: uid(), name: name.slice(0, 24), cls: findIn(SP.CLASSES, cls) || "Warrior", role: findIn(SP.ROLES, role) || (lc(role) === "heal" ? "Healer" : "DPS"),
          rank: findIn(rankNames(), rank) || rankNames().slice(-2)[0] || "", level: 60, note: "" }); n++; });
      if (!n) return toast("Type at least one name");
      toast(`${n} member${n > 1 ? "s" : ""} added — press Save to apply`); changed();
    });
  }

  /* ---------------- guild ranks & teams ---------------- */
  function drawSetup() {
    const fields = [
      { key: "heading", label: "Tab heading", type: "text", w: 3 }, { key: "subtitle", label: "Subtitle", type: "text", w: 3 },
      { key: "guildRanks", label: "In-game guild ranks (top = highest)", type: "list", itemLabel: "rank", fields: [{ key: "name", label: "Rank name", type: "text" }] },
      { key: "teams", label: "Raid teams & rosters", type: "list", itemLabel: "team",
        fields: [{ key: "name", label: "Name", type: "text", w: 2 }, { key: "size", label: "Size", type: "select", w: 1, options: [["5", "5"], ["10", "10"], ["20", "20"], ["25", "25"], ["40", "40"]] },
                 { key: "note", label: "Note", type: "text", w: 3 }] },
    ];
    $("#rview").innerHTML = `<div class="panelbox"><p class="help">These guild ranks are the in-game titles shown on the roster — separate from website login ranks.</p><div class="fgrid" id="rsForm"></div></div>`;
    const form = $("#rsForm");
    form._render = () => { form.innerHTML = fields.map(f => fieldHTML(f, W[f.key], f.key)).join(""); };
    form._render(); bindForm(form, fields, () => {});
    form.addEventListener("click", e => { if (e.target.closest("button[data-act]")) normalize(); });
    form.addEventListener("change", () => normalize());
  }

  saveHandler = async () => {
    normalize();
    W.teams.forEach(t => (t.size = +t.size));
    try { await S.saveContent("roster", W); C.roster = clone(W); setDirty(false); toast("Roster saved — live on the website"); draw(); }
    catch (e) { toast("Save failed: " + e.message, 5000); }
  };
  draw();
}

async function pgStream() {
  await freshContent();
  W = clone(C.stream);
  const B = (k, l, h) => ({ key: k, label: l, type: "bool", help: h, w: 2 });
  const fields = [
    { key: "enabled", label: "Show the stream on the Welcome page", type: "bool", w: 3 },
    { key: "channelUrl", label: "Twitch channel — paste the URL", type: "url", placeholder: "https://www.twitch.tv/yourchannel", w: 6 },
    { key: "streamerName", label: "Streamer name shown above the player", type: "text", w: 3 },
    { key: "title", label: "Stream title / tagline", type: "text", w: 3 },
    { key: "heading", label: "Section heading", type: "text", w: 3 },
    { key: "subtitle", label: "Section subtitle", type: "text", w: 3 },
    B("showChat", "Show Twitch chat"), B("chatDark", "Dark chat theme"), B("showFollow", "“Follow on Twitch” button"),
    B("autoplay", "Autoplay"), B("startMuted", "Start muted (needed for autoplay)"),
    { key: "featuredVideo", label: "Featured VOD instead of live (optional)", type: "url", placeholder: "https://www.twitch.tv/videos/123456789", w: 3 },
    { key: "youtubeUrl", label: "YouTube channel link (optional)", type: "url", placeholder: "https://youtube.com/@…", w: 3 },
    { key: "extraDomains", label: "Website addresses allowed to show the player", type: "text", w: 6,
      help: "Twitch only plays on the addresses listed here (the current address is always added). Separate with commas." },
  ];
  $("#page").innerHTML = `
    <div class="panelbox"><h2>Twitch Stream</h2><p class="help">Paste your channel URL and save — the player, chat and Follow button are set up automatically.</p>
      <div class="fgrid" id="form"></div><div id="chCheck" class="ch-check"></div></div>
    <div class="panelbox"><h2>What gets embedded</h2><p class="help">Generated from the settings above. You don't need to copy this anywhere — it's for reference.</p>
      <div class="code" id="embedCode"></div></div>
    <div class="panelbox"><h2>Good to know</h2><p class="help" style="margin:0">
      • When the channel is offline, Twitch's player shows your offline banner and recent videos automatically.<br>
      • The player won't load in previews or on addresses not listed above — that's a Twitch rule, not a bug.<br>
      • Leave the channel empty to show the screenshot preview instead.</p></div>
    <div class="savebar"><button class="btn primary" id="save2">Save changes</button></div>`;
  const form = $("#form");
  form._render = () => { form.innerHTML = fields.map(f => fieldHTML(f, W[f.key], f.key)).join(""); };
  const refresh = () => {
    const ch = SP.parseTwitchChannel(W.channelUrl), vid = SP.parseVideoId(W.featuredVideo);
    const el = $("#chCheck");
    if (!W.channelUrl) { el.className = "ch-check"; el.textContent = "No channel connected — the site shows the preview screenshot."; }
    else if (ch) { el.className = "ch-check good"; el.textContent = `✓ Channel detected: ${ch}${vid ? ` · featuring video ${vid}` : ""}`; }
    else { el.className = "ch-check bad"; el.textContent = "✕ That doesn't look like a Twitch channel URL (expected twitch.tv/name)."; }
    const parents = [...new Set(["<this site>", ...String(W.extraDomains || "").split(/[\s,]+/)].filter(Boolean))].map(p => "parent=" + p).join("&");
    $("#embedCode").textContent = ch ? `Player: https://player.twitch.tv/?${vid ? "video=v" + vid : "channel=" + ch}&${parents}&autoplay=${!!W.autoplay}&muted=${!!W.startMuted}\n` +
      (W.showChat ? `Chat:   https://www.twitch.tv/embed/${ch}/chat?${parents}${W.chatDark ? "&darkpopout" : ""}\n` : "Chat:   hidden\n") +
      `Link:   https://www.twitch.tv/${ch}` : "Nothing embedded yet.";
  };
  form._render(); bindForm(form, fields, refresh); refresh();
  saveHandler = async () => {
    if (W.channelUrl && !SP.parseTwitchChannel(W.channelUrl)) return toast("Fix the Twitch channel URL first", 4000);
    try { await S.saveContent("stream", W); C.stream = clone(W); setDirty(false); toast("Stream settings saved — live on the website"); }
    catch (e) { toast("Save failed: " + e.message, 5000); }
  };
  $("#save2").addEventListener("click", saveHandler);
}

async function pgApps() {
  const apps = await S.listApplications();
  newApps = apps.filter(a => a.status === "new").length; buildNav();
  let filter = "all";
  const page = $("#page");
  const draw = () => {
    const list = apps.filter(a => filter === "all" || a.status === filter);
    const counts = s => apps.filter(a => s === "all" || a.status === s).length;
    page.innerHTML = `<div class="tabs-mini">${["all", "new", "contacted", "accepted", "declined"].map(s => `<button data-f="${s}" class="${filter === s ? "on" : ""}">${s} (${counts(s)})</button>`).join("")}</div>
      ${list.length ? list.map(a => `
      <div class="app" data-id="${a.id}">
        <div class="app-top"><h3>${esc(a.name)}</h3><span class="app-meta">${esc(a.cls || "—")} · Level ${esc(a.level || "—")} · Discord: ${esc(a.discord || "—")}</span>
          <span class="st ${esc(a.status)}" style="margin-left:auto">${esc(a.status)}</span></div>
        <div class="app-meta">${fmtDate(a.created_at)}</div>
        <p>${esc(a.about || "No message.")}</p>
        <div class="fgrid">
          <label class="field w2"><span>Status</span><select data-st>${["new", "contacted", "accepted", "declined"].map(s => `<option ${a.status === s ? "selected" : ""}>${s}</option>`).join("")}</select></label>
          <label class="field" style="grid-column:span 4"><span>Officer notes</span><input class="inp" data-notes value="${esc(a.notes || "")}" placeholder="Visible to officers only"></label>
        </div>
        <div style="display:flex;gap:8px;justify-content:flex-end"><button class="btn sm" data-savenotes>Save notes</button><button class="btn sm danger" data-del>Delete</button></div>
      </div>`).join("") : `<p class="empty-note">No applications here.</p>`}`;
    $$(".tabs-mini button", page).forEach(b => b.addEventListener("click", () => { filter = b.dataset.f; draw(); }));
    $$(".app", page).forEach(card => {
      const id = +card.dataset.id, a = apps.find(x => x.id === id);
      $("[data-st]", card).addEventListener("change", async e => {
        try { await S.updateApplication(id, { status: e.target.value }); a.status = e.target.value; newApps = apps.filter(x => x.status === "new").length; buildNav(); draw(); toast("Status updated"); }
        catch (err) { toast(err.message, 4000); } });
      $("[data-savenotes]", card).addEventListener("click", async () => {
        const v = $("[data-notes]", card).value;
        try { await S.updateApplication(id, { notes: v || null }); a.notes = v; toast("Notes saved"); } catch (err) { toast(err.message, 4000); } });
      const del = $("[data-del]", card);
      del.addEventListener("click", async () => {
        if (!del.dataset.armed) { del.dataset.armed = 1; del.textContent = "Click again to delete"; setTimeout(() => { delete del.dataset.armed; del.textContent = "Delete"; }, 3000); return; }
        try { await S.deleteApplication(id); apps.splice(apps.indexOf(a), 1); draw(); toast("Application deleted"); } catch (err) { toast(err.message, 4000); } });
    });
  };
  draw();
}

async function pgAccounts() {
  const [users, roles] = await Promise.all([S.listUsers(), S.listRoles()]);
  const page = $("#page");
  const signup = location.origin + location.pathname.replace(/[^/]*$/, "") + "admin.html";
  const draw = () => {
    page.innerHTML = `
      <div class="panelbox"><h2>Adding people</h2><p class="help" style="margin:0">Members can join with one click using <b>Discord</b>, <b>Twitch</b>, <b>Google</b> or <b>Apple</b> on ${esc(signup)} (whichever are switched on in Settings).
        Officers and admins need an <b>email account</b> with a password (or to add a password under My Account) — officer and admin ranks require one.
        New accounts start as <b>${esc((roles.find(r => r.is_default) || {}).name || "the default rank")}</b>; give them a rank here.
        ${C && C.auth && !C.auth.allowSignup ? "<br><b>Note:</b> sign-ups are currently turned off in Settings." : ""}</p></div>
      <div class="panelbox"><h2>Accounts (${users.length})</h2>
      <table class="tbl"><thead><tr><th>Account</th><th>Login</th><th>Rank</th><th>Active</th><th>Joined</th><th>Last seen</th></tr></thead><tbody>
      ${users.map(u => {
        const r = roles.find(x => x.id === u.role_id); const lockSuper = r && r.is_super && !ACC.is_super;
        return `<tr data-id="${esc(u.id)}">
          <td class="who-cell"><b>${avatar(u.picture_url || u.avatar_url || u.twitch_avatar_url, u.display_name)}${esc(u.display_name || "—")}</b>${u.id === ACC.id ? '<span class="you">YOU</span>' : ""}<small>${u.username ? "@" + esc(u.username) + " · " : ""}${esc(u.email || "")}</small>${u.main_char
            ? `<small class="main-char">${SP.emblem(u.main_char.class, 15)} <span style="color:${SP.classColor(u.main_char.class)}">${esc(u.main_char.name || "")}</span> · ${esc(u.main_char.level || "?")} ${esc(u.main_char.class || "")}</small>` : ""}</td>
          <td>${u.has_password ? '<span class="prov email">Email + password</span> ' : ""}${u.provider === "discord" || u.discord_name || u.discord_id
              ? `<span class="prov discord" title="${esc(u.discord_name || "")}">Discord${u.discord_name ? ": " + esc(u.discord_name) : ""}</span> ` : ""}${u.twitch_login
              ? `<a class="prov twitch" href="https://www.twitch.tv/${esc(u.twitch_login)}" target="_blank" rel="noopener" title="Open Twitch channel">Twitch: ${esc(u.twitch_name || u.twitch_login)}</a> ` : ""}${(u.providers || []).includes("google") ? '<span class="prov google">Google</span> ' : ""}${(u.providers || []).includes("apple") ? '<span class="prov apple">Apple</span>' : ""}
              ${u.has_password ? "" : '<small class="muted" style="display:block;font-size:13px">Member ranks only</small>'}</td>
          <td><select class="inp" data-role ${lockSuper ? "disabled" : ""}>
            <option value="">— No rank —</option>
            ${roles.map(x => { const elevated = x.is_super || (x.permissions || []).length;
              const off = (x.is_super && !ACC.is_super) || (elevated && !u.has_password);
              return `<option value="${esc(x.id)}" ${x.id === u.role_id ? "selected" : ""} ${off ? "disabled" : ""}>${esc(x.name)}${elevated && !u.has_password ? " (needs email account)" : ""}</option>`; }).join("")}</select></td>
          <td><label class="switch"><input type="checkbox" data-active ${u.active ? "checked" : ""} ${lockSuper ? "disabled" : ""}></label></td>
          <td>${fmtDate(u.created_at).split(",").slice(0, 2).join(",")}</td>
          <td>${u.last_seen_at ? fmtDate(u.last_seen_at) : "—"}</td></tr>`; }).join("")}
      </tbody></table></div>`;
    $$("tr[data-id]", page).forEach(tr => {
      const u = users.find(x => x.id === tr.dataset.id);
      $("[data-role]", tr).addEventListener("change", async e => {
        const v = e.target.value || null;
        try { await S.updateUser(u.id, { role_id: v }); u.role_id = v; toast(`${u.display_name || u.email}: rank updated`);
          if (u.id === ACC.id) { ACC = await S.access(); buildNav(); } }
        catch (err) { toast(err.message, 5000); e.target.value = u.role_id || ""; } });
      $("[data-active]", tr).addEventListener("change", async e => {
        try { await S.updateUser(u.id, { active: e.target.checked }); u.active = e.target.checked; toast(`${u.display_name || u.email} ${u.active ? "enabled" : "disabled"}`); }
        catch (err) { toast(err.message, 5000); e.target.checked = u.active; } });
    });
  };
  draw();
}

async function pgRanks() {
  let roles = await S.listRoles();
  const page = $("#page");
  const groups = [...new Set(SP.PERMS.map(p => p.group))];
  const permBoxes = (r, locked) => groups.map(g => `<div class="perm-grp">${esc(g)}</div>` + SP.PERMS.filter(p => p.group === g).map(p =>
    `<label class="chk"><input type="checkbox" data-perm="${p.id}" ${r.is_super || (r.permissions || []).includes(p.id) ? "checked" : ""} ${locked ? "disabled" : ""}>${esc(p.label)}</label>`).join("")).join("");
  const draw = () => {
    page.innerHTML = `
      <div class="panelbox"><h2>Create a rank</h2><p class="help">Ranks are titles with a set of permissions. Higher numbers sort first.</p>
        <div class="fgrid"><label class="field w3"><span>Rank title</span><input class="inp" id="newName" maxlength="40" placeholder="e.g. Class Lead"></label>
        <label class="field w1"><span>Order</span><input class="inp" id="newRank" type="number" value="35"></label>
        <div class="field w2"><span>&nbsp;</span><button class="btn primary" id="createRole">+ Create rank</button></div></div></div>
      ${roles.map(r => {
        const locked = r.is_super;
        return `<div class="role-card ${r.is_super ? "super" : ""}" data-id="${esc(r.id)}">
          <div class="role-head">
            <input class="inp" data-name value="${esc(r.name)}" maxlength="40" ${r.is_super && !ACC.is_super ? "disabled" : ""}>
            <input class="inp rankno" data-rank type="number" value="${esc(r.rank)}" title="Sort order" ${r.is_super && !ACC.is_super ? "disabled" : ""}>
            ${r.is_super ? '<span class="rank-pill super">All permissions · can\'t be removed</span>' : ""}
            ${r.is_default ? '<span class="count-pill">Default for new accounts</span>' : (r.is_super ? "" : '<button class="btn sm ghost" data-default>Make default for new accounts</button>')}
            <span style="flex:1"></span>
            <button class="btn sm" data-save>Save rank</button>
            ${r.is_super || r.is_default ? "" : '<button class="btn sm danger" data-del>Delete</button>'}
          </div>
          <div class="role-body">${permBoxes(r, locked)}</div></div>`; }).join("")}`;
    $("#createRole").addEventListener("click", async () => {
      const name = $("#newName").value.trim(); if (!name) return toast("Give the rank a title");
      try { await S.createRole({ name, rank: +$("#newRank").value || 10, permissions: [] }); roles = await S.listRoles(); draw(); toast(`Rank “${name}” created — tick its permissions and save`); }
      catch (e) { toast(e.message, 5000); } });
    $$(".role-card", page).forEach(card => {
      const r = roles.find(x => x.id === card.dataset.id);
      const save = $("[data-save]", card);
      save.addEventListener("click", async () => {
        const patch = { name: $("[data-name]", card).value.trim(), rank: +$("[data-rank]", card).value || 0 };
        if (!r.is_super) patch.permissions = $$("[data-perm]", card).filter(c => c.checked).map(c => c.dataset.perm);
        if (!patch.name) return toast("Rank title can't be empty");
        try { await S.updateRole(r.id, patch); Object.assign(r, patch); toast(`Rank “${patch.name}” saved`); ACC = await S.access(); buildNav(); }
        catch (e) { toast(e.message, 5000); } });
      const def = $("[data-default]", card);
      def && def.addEventListener("click", async () => {
        try { await S.updateRole(r.id, { is_default: true }); roles = await S.listRoles(); draw(); toast(`New accounts now start as “${r.name}”`); } catch (e) { toast(e.message, 5000); } });
      const del = $("[data-del]", card);
      del && del.addEventListener("click", async () => {
        if (!del.dataset.armed) { del.dataset.armed = 1; del.textContent = "Click again — accounts with this rank lose it"; setTimeout(() => { delete del.dataset.armed; del.textContent = "Delete"; }, 3500); return; }
        try { await S.deleteRole(r.id); roles = await S.listRoles(); draw(); toast("Rank deleted"); } catch (e) { toast(e.message, 5000); } });
    });
  };
  draw();
}

async function pgSettings() {
  await freshContent();
  W = clone(C.auth);
  let hook = "";
  try { hook = (await S.getPrivate("discord_webhook")) || ""; } catch (e) {}
  const fields = [
    { key: "allowSignup", label: "Allow new account sign-ups", type: "bool", w: 3 },
    { key: "discordLogin", label: "Show “Sign in with Discord”", type: "bool", w: 3 },
    { key: "twitchLogin", label: "Show “Sign in with Twitch”", type: "bool", w: 3 },
    { key: "googleLogin", label: "Show “Sign in with Google”", type: "bool", w: 3 },
    { key: "appleLogin", label: "Show “Sign in with Apple”", type: "bool", w: 3 },
    { key: "signupNote", label: "Note shown on the sign-up form", type: "text" },
  ];
  const wowFields = [
    { key: "wowRegion", label: "WoW Forever region", type: "select", w: 2, options: [["us", "Americas & Oceania (US)"], ["eu", "Europe (EU)"], ["kr", "Korea (KR)"], ["tw", "Taiwan (TW)"]] },
    { key: "wowGuild", label: "Guild name characters must be in", type: "text", w: 2 },
    { key: "wowRequireGuild", label: "Only allow characters in that guild", type: "bool", w: 2 },
  ];
  let bz = null; try { bz = await S.blizzardStatus(); } catch (e) {}
  let wl = null; try { wl = await S.wclStatus(); } catch (e) {}
  const wlGuild = wl ? (wl.guild_id ? `${wl.site_url}/guild/id/${wl.guild_id}` : wl.guild_name ? `${wl.site_url}/guild/${wl.guild_region}/${wl.guild_server}/${wl.guild_name}` : "") : "";
  $("#page").innerHTML = `
    <div class="panelbox"><h2>Sign-in options</h2><p class="help">Controls how people sign in. Discord, Twitch, Google and Apple sign-in each also need their provider switched on in Supabase (Authentication → Providers) — only tick the ones you've set up.</p>
      <div class="fgrid" id="form"></div>
      <div class="savebar" style="position:static;padding:0"><button class="btn primary" id="save2">Save sign-in options</button></div></div>
    <div class="panelbox"><h2>Live raid map</h2><p class="help">The live map (<a href="live.html" target="_blank" rel="noopener">live.html</a>) shows raiders and bosses sent by a paired Raid Logger, plus the night's loot. Members only unless you make it public.</p>
      <div class="fgrid" id="liveForm"></div>
      <div class="savebar" style="position:static;padding:0"><button class="btn primary" id="saveLive">Save live map options</button></div></div>
    <div class="panelbox"><h2>WoW Forever characters</h2><p class="help">Members link their characters under My Account; level, class, guild and portrait come from Blizzard's WoW Forever armory.
      Requiring the guild stops people claiming characters that aren't in the guild. Each character can only be linked to one site account.</p>
      <div class="fgrid" id="wowForm"></div>
      <div class="savebar" style="position:static;padding:0"><button class="btn primary" id="saveWow">Save character options</button></div>
      <h3 style="font-size:15px;margin:18px 0 6px">Blizzard API keys</h3>
      <p class="help">${bz && bz.configured ? `<span class="mfa-on">✓ CONNECTED</span> Client ${esc(bz.client_id_hint || "")}${bz.last_error ? ` — <b>last error:</b> ${esc(bz.last_error)}` : ""}`
        : `Not set up yet${bz && bz.demo ? " (demo mode)" : ""}. Create a free API client at <a href="https://develop.battle.net/access/clients" target="_blank" rel="noopener">develop.battle.net</a> (sign in with Battle.net → Create Client; any name; redirect URL <code>https://somebodypulled.gg</code>; tick "I do not have a service URL"), then paste its Client ID and Client Secret here.`}
        The secret is stored where no browser can read it. Only a Super Admin can change it.</p>
      <div class="fgrid"><label class="field w3"><span>Client ID</span><input class="inp" id="bzId" autocomplete="off" spellcheck="false"></label>
        <label class="field w3"><span>Client Secret</span><input class="inp" id="bzSecret" type="password" autocomplete="new-password" spellcheck="false"></label></div>
      <div style="display:flex;justify-content:flex-end;gap:8px">${bz && bz.configured ? '<button class="btn danger" id="bzClear">Remove keys</button>' : ""}<button class="btn" id="bzSave"${ACC.is_super ? "" : " disabled title=\"Super Admin only\""}>Save API keys</button></div></div>
    <div class="panelbox"><h2>Parses (Warcraft Logs)</h2><p class="help">The members-only <a href="parses.html" target="_blank" rel="noopener">Parses page</a> lists the guild's Warcraft Logs reports with damage, healing, deaths and parse percentiles, and shows each member's gear against the BiS lists.
        Reports are fetched by the database and cached, so members never need their own Warcraft Logs account.</p>
      <div class="fgrid"><label class="field w4"><span>Guild page on Warcraft Logs</span><input class="inp" id="wlGuild" value="${esc(wlGuild)}" placeholder="https://forever.warcraftlogs.com/guild/id/12345" spellcheck="false"></label>
        <label class="field w2"><span>Warcraft Logs site</span><input class="inp" id="wlSite" value="${esc((wl && wl.site_url) || "https://forever.warcraftlogs.com")}" spellcheck="false"></label></div>
      <div style="display:flex;justify-content:flex-end;gap:8px"><button class="btn" id="wlGuildSave">Save guild</button></div>
      <h3 style="font-size:15px;margin:18px 0 6px">Warcraft Logs API keys</h3>
      <p class="help">${wl && wl.configured ? `<span class="mfa-on">✓ CONNECTED</span> Client ${esc(wl.client_id_hint || "")}${wl.last_error ? ` — <b>last error:</b> ${esc(wl.last_error)}` : ""}`
        : `Not set up yet${S.mode === "demo" ? " (demo mode)" : ""}. Sign in at <a href="https://www.warcraftlogs.com/api/clients/" target="_blank" rel="noopener">warcraftlogs.com/api/clients</a> → Create Client (any name; redirect URL <code>https://somebodypulled.gg</code>; leave "Public client" unticked), then paste its Client ID and Client Secret here.`}
        The secret is stored where no browser can read it. Only a Super Admin can change it.</p>
      <div class="fgrid"><label class="field w3"><span>Client ID</span><input class="inp" id="wlId" autocomplete="off" spellcheck="false"></label>
        <label class="field w3"><span>Client Secret</span><input class="inp" id="wlSecret" type="password" autocomplete="new-password" spellcheck="false"></label></div>
      <div style="display:flex;justify-content:flex-end;gap:8px">${wl && wl.configured ? '<button class="btn danger" id="wlClear">Remove keys</button>' : ""}<button class="btn" id="wlSave"${ACC.is_super ? "" : " disabled title=\"Super Admin only\""}>Save API keys</button></div></div>
    <div class="panelbox"><h2>Applications → Discord</h2><p class="help">Paste a Discord webhook URL and every new application is posted to that channel. In Discord: channel settings → Integrations → Webhooks → New Webhook → Copy URL. Kept private — only people with Settings access can see it.</p>
      <label class="field"><span>Discord webhook URL</span><input class="inp" id="hook" type="url" value="${esc(hook)}" placeholder="https://discord.com/api/webhooks/…"></label>
      <div style="display:flex;justify-content:flex-end;gap:8px"><button class="btn" id="saveHook">Save webhook</button></div></div>
    <div class="panelbox"><h2>Backend</h2><p class="help" style="margin:0">${S.mode === "demo"
      ? "Demo mode — not connected to a database. Add your Supabase URL and anon key to <b>js/config.js</b> to go live."
      : "Connected to Supabase. Accounts, ranks, content and applications are stored in your Supabase project."}</p></div>`;
  const form = $("#form");
  form._render = () => { form.innerHTML = fields.map(f => fieldHTML(f, W[f.key], f.key)).join(""); };
  form._render(); bindForm(form, fields);
  saveHandler = async () => { try { await S.saveContent("auth", W); C.auth = clone(W); setDirty(false); toast("Sign-in options saved"); } catch (e) { toast("Save failed: " + e.message, 5000); } };
  $("#save2").addEventListener("click", saveHandler);
  const liveFields = [
    { key: "liveMapPublic", label: "Anyone can watch the live map (not just members)", type: "bool", w: 3 },
    { key: "liveMapHideNames", label: "Hide raider names from non-members", type: "bool", w: 3 },
  ];
  const lf = $("#liveForm");
  lf._render = () => { lf.innerHTML = liveFields.map(f => fieldHTML(f, W[f.key], f.key)).join(""); };
  lf._render(); bindForm(lf, liveFields);
  $("#saveLive").addEventListener("click", saveHandler);
  const wf = $("#wowForm");
  wf._render = () => { wf.innerHTML = wowFields.map(f => fieldHTML(f, W[f.key], f.key)).join(""); };
  wf._render(); bindForm(wf, wowFields);
  $("#saveWow").addEventListener("click", saveHandler);
  $("#bzSave").addEventListener("click", async () => {
    const id = $("#bzId").value.trim(), sec = $("#bzSecret").value.trim();
    if (!id || !sec) return toast("Paste both the Client ID and the Client Secret", 4000);
    try { await S.setBlizzardKeys(id, sec); $("#bzSecret").value = ""; toast("Blizzard API keys saved"); pgSettings(); } catch (e) { toast(e.message, 5000); } });
  const bc = $("#bzClear");
  bc && bc.addEventListener("click", async () => {
    if (!bc.dataset.armed) { bc.dataset.armed = 1; bc.textContent = "Click again to remove"; return; }
    try { await S.setBlizzardKeys("", ""); toast("Keys removed — character lookups are off"); pgSettings(); } catch (e) { toast(e.message, 5000); } });
  $("#wlGuildSave").addEventListener("click", async () => {
    try { await S.setWclGuild($("#wlGuild").value.trim(), $("#wlSite").value.trim()); toast("Warcraft Logs guild saved"); pgSettings(); } catch (e) { toast(e.message, 5000); } });
  $("#wlSave").addEventListener("click", async () => {
    const id = $("#wlId").value.trim(), sec = $("#wlSecret").value.trim();
    if (!id || !sec) return toast("Paste both the Client ID and the Client Secret", 4000);
    try { await S.setWclKeys(id, sec); $("#wlSecret").value = ""; toast("Warcraft Logs keys saved"); pgSettings(); } catch (e) { toast(e.message, 5000); } });
  const wc = $("#wlClear");
  wc && wc.addEventListener("click", async () => {
    if (!wc.dataset.armed) { wc.dataset.armed = 1; wc.textContent = "Click again to remove"; return; }
    try { await S.setWclKeys("", ""); toast("Keys removed — parses are off"); pgSettings(); } catch (e) { toast(e.message, 5000); } });
  $("#saveHook").addEventListener("click", async () => {
    const v = $("#hook").value.trim();
    if (v && !/^https:\/\/(discord|discordapp)\.com\/api\/webhooks\//.test(v)) return toast("That isn't a Discord webhook URL", 4000);
    try { await S.setPrivate("discord_webhook", v || null); toast(v ? "Webhook saved — new applications will post to Discord" : "Webhook removed"); } catch (e) { toast(e.message, 5000); } });
}

/* ======================= RAID NIGHTS ======================= */
async function pgRaids() {
  const officer = can("users.manage") || can("content.raids");
  const page = $("#page");
  const fmt = d => d ? new Date(d).toLocaleString([], { weekday: "short", month: "short", day: "numeric", hour: "numeric", minute: "2-digit" }) : "—";
  page.innerHTML = `
    <div class="panelbox"><h2>Live raid map</h2><p class="help">During a raid, one raider runs the Raid Logger on their gaming PC and everyone else watches the live map: raiders, bosses and the loot that drops.</p>
      <div style="display:flex;gap:8px;flex-wrap:wrap"><a class="btn primary" href="live.html" target="_blank" rel="noopener">Open live map ↗</a></div></div>
    <div class="panelbox"><h2>Raid Logger app</h2><p class="help">For the raider who sends the raid: install the Raid Logger on your <b>gaming PC</b> in <b>Chrome or Edge</b> (Windows). It installs straight from the browser as an app with its own window and desktop icon, and updates itself; there's no .exe to download or unblock.</p>
      <div style="display:flex;gap:8px;flex-wrap:wrap;align-items:center"><a class="btn primary" href="logger.html#install" target="_blank" rel="noopener">⬇ Download Raid Logger</a><a class="btn" href="logger.html" target="_blank" rel="noopener">Open in browser instead</a></div>
      <ol class="help" style="margin:10px 0 0 18px;padding:0">
        <li>Click <b>Download Raid Logger</b>, then <b>Install Raid Logger</b> on the page that opens.</li>
        <li>Open <b>Raid Logger</b> from your desktop or taskbar and choose your WoW Forever <b>Logs</b> folder.</li>
        <li>Pair it below with the logger ID and code it shows.</li>
        <li>In game: tick <b>System → Network → Advanced Combat Logging</b>, then type <code>/combatlog</code> and <code>/chatlog</code>.</li></ol></div>
    <div class="panelbox"><h2>Add a logger</h2><p class="help">On the gaming PC, open the Raid Logger (Chrome or Edge). It shows a <b>Logger ID</b> and a <b>code</b> that changes every few minutes. Enter both here to pair it with your account for 12 hours.</p>
      <form id="pairForm" class="fgrid"><label class="field w2"><span>Logger ID</span><input class="inp" id="pairId" placeholder="LG-XXXXXX" autocomplete="off" spellcheck="false" autocapitalize="characters"></label>
        <label class="field w2"><span>Code</span><input class="inp" id="pairCode" placeholder="6 letters / numbers" maxlength="6" autocomplete="off" spellcheck="false" autocapitalize="characters"></label>
        <div class="field w2"><span>&nbsp;</span><button class="btn primary" type="submit">Pair logger</button></div></form></div>
    <div class="panelbox"><h2>${officer ? "Paired loggers" : "Your paired loggers"}</h2><div id="lgList"><p class="muted">Loading…</p></div></div>
    <div class="panelbox"><h2>Raid nights</h2><p class="help">Raid data is deleted after 30 days.${officer ? " Save a night to the archive to keep it." : " Officers can save nights to the archive."}</p><div id="rsList"><p class="muted">Loading…</p></div></div>`;
  $("#pairForm").addEventListener("submit", async e => {
    e.preventDefault(); const b = e.target.querySelector("button"); b.disabled = true;
    try { await S.pairLogger($("#pairId").value, $("#pairCode").value); toast("Logger paired — it can start sending"); $("#pairCode").value = ""; drawLoggers(); }
    catch (err) { toast(err.message, 6000); }
    b.disabled = false;
  });
  const drawLoggers = async () => {
    const box = $("#lgList");
    try {
      const ls = await S.listLoggers();
      box.innerHTML = ls.length ? `<table class="tbl"><thead><tr><th>Logger</th><th>Paired to</th><th>Until</th><th>Last sent</th><th></th></tr></thead><tbody>${ls.map(l => `<tr>
          <td><code>${esc(l.id)}</code></td><td>${esc(l.paired_name || "—")}${l.mine ? ' <span class="you">YOU</span>' : ""}</td><td>${fmt(l.paired_until)}</td><td>${fmt(l.last_push)}</td>
          <td><button class="btn sm danger" data-unpair="${esc(l.id)}">Revoke</button></td></tr>`).join("")}</tbody></table>`
        : `<p class="muted" style="margin:0">${S.raidSupported ? "No loggers paired right now." : "Available once the site is connected to the database (not in demo mode)."}</p>`;
      $$("[data-unpair]", box).forEach(b => b.addEventListener("click", async () => {
        if (!b.dataset.armed) { b.dataset.armed = 1; b.textContent = "Click again"; return; }
        try { await S.unpairLogger(b.dataset.unpair); toast("Logger revoked"); drawLoggers(); } catch (e) { toast(e.message, 5000); } }));
    } catch (e) { box.innerHTML = `<div class="msg err">${esc(e.message)}</div>`; }
  };
  const drawSessions = async () => {
    const box = $("#rsList");
    try {
      const rs = await S.raidSessions();
      const n = (r, k) => (r[k] && r[k][0] && r[k][0].count) || 0;
      box.innerHTML = rs.length ? `<table class="tbl"><thead><tr><th>Night</th><th>Where</th><th>Pulls</th><th>Drops</th><th>Kept</th>${officer ? "<th></th>" : ""}</tr></thead><tbody>${rs.map(r => {
          const left = Math.max(0, 30 - Math.floor((Date.now() - new Date(r.last_at)) / 864e5));
          return `<tr data-id="${esc(r.id)}"><td>${fmt(r.started_at)}${r.archive_name ? `<small style="display:block;color:var(--gold-hi)">${esc(r.archive_name)}</small>` : ""}</td><td>${esc(r.zone || "—")}</td><td>${n(r, "raid_pulls")}</td><td>${n(r, "raid_loot")}</td>
            <td>${r.archived ? '<span class="mfa-on">ARCHIVED</span>' : `${left} day${left === 1 ? "" : "s"} left`}</td>
            ${officer ? `<td style="white-space:nowrap">${r.archived ? '<button class="btn sm" data-unarch>Unarchive</button>' : '<button class="btn sm" data-arch>Save to archive</button>'} <button class="btn sm danger" data-del>Delete</button></td>` : ""}</tr>`; }).join("")}</tbody></table>`
        : `<p class="muted" style="margin:0">No raid nights recorded yet.</p>`;
      $$("tr[data-id]", box).forEach(tr => {
        const id = tr.dataset.id, a = $("[data-arch]", tr), u = $("[data-unarch]", tr), d = $("[data-del]", tr);
        a && a.addEventListener("click", async () => {
          const name = prompt("Name this raid night for the archive (e.g. First Onyxia kill):"); if (name === null) return;
          try { await S.archiveRaid(id, name.trim() || "Archived raid"); toast("Saved to the archive"); drawSessions(); } catch (e) { toast(e.message, 5000); } });
        u && u.addEventListener("click", async () => { try { await S.archiveRaid(id, null); toast("Removed from the archive — deleted after 30 days"); drawSessions(); } catch (e) { toast(e.message, 5000); } });
        d && d.addEventListener("click", async () => {
          if (!d.dataset.armed) { d.dataset.armed = 1; d.textContent = "Click again"; return; }
          try { await S.deleteRaid(id); toast("Raid night deleted"); drawSessions(); } catch (e) { toast(e.message, 5000); } });
      });
    } catch (e) { box.innerHTML = `<div class="msg err">${esc(e.message)}</div>`; }
  };
  drawLoggers(); drawSessions();
}

async function pgMe() {
  $("#page").innerHTML = `
    <div class="panelbox"><h2>Profile</h2>
      <div class="fgrid"><label class="field w3"><span>Display name</span><input class="inp" id="myName" maxlength="40" value="${esc(ACC.display_name || "")}"></label>
      <label class="field w3"><span>Email</span><input class="inp" value="${esc(ACC.email || "")}" disabled></label>
      <label class="field w3"><span>Username (sign in with this or your email)</span><input class="inp" id="myUser" maxlength="20" autocapitalize="none" spellcheck="false" value="${esc(ACC.username || "")}" placeholder="pick a username"></label>
      <div class="field w3"><span>&nbsp;</span><button class="btn" id="saveUser" style="justify-self:start">Save username</button></div></div>
      <p class="help">Rank: <span class="rank-pill ${ACC.is_super ? "super" : ""}">${esc(ACC.role || "No rank")}</span></p>
      <div style="display:flex;justify-content:flex-end"><button class="btn" id="saveName">Save name</button></div></div>
    <div class="panelbox"><h2>WoW Forever characters</h2><p class="help">Link your characters in &lt;${esc((C && C.auth && C.auth.wowGuild) || "the guild")}&gt;. Level, class, guild and portrait come from Blizzard's WoW Forever armory; a character shows up there once it's level 10 and has logged out.</p>
      <form id="wowLinkForm" class="wow-link"><input class="inp" id="wowName" maxlength="50" placeholder="First name and surname, e.g. Thrall Doomhammer" autocomplete="off" spellcheck="false"><button class="btn primary" type="submit">Link character</button></form>
      <div id="wowList"><p class="muted">Loading…</p></div></div>
    <div class="panelbox"><h2>Profile picture</h2><p class="help">Pick the picture shown next to your name on the site.</p><div id="picBox"><p class="muted">Loading…</p></div></div>
    <div class="panelbox"><h2>${ACC.has_password === false ? "Set a password" : "Change password"}</h2>
      ${ACC.has_password === false ? `<p class="help">Your account signs in with ${esc(((ACC.providers || []).filter(x => x !== "email").map(x => x[0].toUpperCase() + x.slice(1)).join(" / ")) || "a linked account")}. Adding a password lets you also sign in with your email or username — and it's required before you can be given an officer or admin rank.</p>` : ""}
      <div class="fgrid"><label class="field w3"><span>New password</span><input class="inp" id="pw1" type="password" minlength="8" autocomplete="new-password"></label>
      <label class="field w3"><span>Repeat</span><input class="inp" id="pw2" type="password" minlength="8" autocomplete="new-password"></label></div>
      <div style="display:flex;justify-content:flex-end"><button class="btn" id="savePw">Update password</button></div></div>
    <div class="panelbox"><h2>This computer</h2><div id="rememberBox"></div></div>
    <div class="panelbox"><h2>Linked accounts</h2><p class="help">Link Discord, Twitch, Google or Apple to sign in with one click. Your Discord name and Twitch channel show on your member profile.</p><div id="connBox"></div></div>
    <div class="panelbox"><h2>Two-factor login</h2><p class="help">Adds a 6-digit code from your phone at sign-in, so a stolen password alone can't get in.</p><div id="mfaBox"></div></div>`;
  const rbox = $("#rememberBox");
  const until = window.SPRemember.until();
  rbox.innerHTML = window.SPRemember.active()
    ? `<p style="margin:0 0 10px"><span class="mfa-on">✓ REMEMBERED</span> — you'll stay signed in on this computer until <b>${fmtDate(until)}</b>, then you'll need your password${ACC.has_mfa ? " and two-factor code" : ""} again.</p>
       <button class="btn sm danger" id="forgetPc">Forget this computer & sign out</button>`
    : `<p style="margin:0" class="muted">Not remembered — you stay signed in across tabs until you fully close the browser. Leave “Keep me signed in on this computer for 60 days” ticked next time you sign in to stay signed in.</p>`;
  const fp = $("#forgetPc");
  fp && fp.addEventListener("click", async () => { window.SPRemember.set(false); forgetLastLogin(); await S.signOut(); ACC = null; showAuth(); toast("This computer has been forgotten"); });
  const PROV = { discord: "Discord", twitch: "Twitch", google: "Google", apple: "Apple" };
  const cbox = $("#connBox");
  const drawConn = async () => {
    if (!S.socialSupported) { cbox.innerHTML = `<p class="muted" style="margin:0">Available once the site is connected to the database (not in demo mode).</p>`; return; }
    const ids = await S.identities().catch(() => []);
    const has = pv => ids.some(i => i.provider === pv);
    const rows = Object.keys(PROV).filter(pv => has(pv) || (C && C.auth && C.auth[pv + "Login"]));
    if (!rows.length) { cbox.innerHTML = `<p class="muted" style="margin:0">No sign-in services are switched on yet. A Super Admin can turn them on in Settings once each one is connected.</p>`; return; }
    cbox.innerHTML = rows.map(pv => {
      const linked = has(pv);
      let detail = "";
      if (linked && pv === "discord") detail = esc(ACC.discord_name || "Linked");
      else if (linked && pv === "twitch") detail = esc(ACC.twitch_name || ACC.twitch_login || "Linked") + (ACC.twitch_login ? ` · <a href="https://www.twitch.tv/${esc(ACC.twitch_login)}" target="_blank" rel="noopener">twitch.tv/${esc(ACC.twitch_login)}</a>` : "");
      else if (linked) { const idn = ids.find(i => i.provider === pv); detail = esc((idn && idn.identity_data && idn.identity_data.email) || "Linked"); }
      const pic = linked && pv === "discord" ? avatar(ACC.avatar_url, "", 30) : linked && pv === "twitch" ? avatar(ACC.twitch_avatar_url, "", 30) : "";
      const action = linked
        ? (ids.length > 1 ? `<button class="btn sm danger" data-unlink="${pv}">Unlink</button>` : `<small class="muted">Only sign-in method</small>`)
        : `<button class="btn sm ${pv}" data-link="${pv}">Link ${PROV[pv]}</button>`;
      return `<div class="conn-row">${pic}<span class="prov ${pv}">${PROV[pv]}</span><div class="who">${linked ? detail : '<span class="muted">Not linked</span>'}</div>${action}</div>`;
    }).join("");
    $$("[data-link]", cbox).forEach(b => b.addEventListener("click", async () => { try { await S.link(b.dataset.link); } catch (e) { toast(e.message, 5000); } }));
    $$("[data-unlink]", cbox).forEach(b => b.addEventListener("click", async () => {
      if (!b.dataset.armed) { b.dataset.armed = 1; b.textContent = "Click again"; return; }
      try { await S.unlink(b.dataset.unlink); ACC = await S.access(); buildNav(); toast(PROV[b.dataset.unlink] + " unlinked"); drawConn(); } catch (e) { toast(e.message, 5000); } }));
  };
  drawConn().catch(e => (cbox.innerHTML = `<div class="msg err">${esc(e.message)}</div>`));

  /* ---- WoW Forever characters + profile picture ---- */
  const region = ((C && C.auth && C.auth.wowRegion) || "us").toLowerCase();
  const armory = w => `https://worldofwarcraft.blizzard.com/${w.region === "eu" ? "en-gb" : w.region === "kr" ? "ko-kr" : w.region === "tw" ? "zh-tw" : "en-us"}/forever/${esc(w.region || region)}/armory/character/${encodeURIComponent(w.slug)}`;
  const ago = d => { if (!d) return "never"; const m = Math.round((Date.now() - new Date(d)) / 6e4); return m < 2 ? "just now" : m < 60 ? m + " min ago" : m < 1440 ? Math.round(m / 60) + " h ago" : Math.round(m / 1440) + " days ago"; };
  const portrait = (w, size) => PIC_OK.test(w.avatar_url || "")
    ? `<img src="${esc(w.avatar_url)}" alt="" width="${size}" height="${size}" style="border-radius:8px;border:2px solid ${SP.classColor(w.class)}">` : SP.emblem(w.class, size);
  let chars = [];
  const drawPics = () => {
    const opts = [];
    chars.filter(w => PIC_OK.test(w.avatar_url || "")).forEach(w => opts.push({ src: "character:" + w.id, url: w.avatar_url, label: w.name }));
    if (PIC_OK.test(ACC.avatar_url || "")) opts.push({ src: "discord", url: ACC.avatar_url, label: "Discord" });
    if (PIC_OK.test(ACC.twitch_avatar_url || "")) opts.push({ src: "twitch", url: ACC.twitch_avatar_url, label: "Twitch" });
    opts.push({ src: "none", url: null, label: "No picture" });
    $("#picBox").innerHTML = (opts.length === 1 ? `<p class="muted" style="margin:0 0 10px">Link a character (once its portrait is ready), Discord or Twitch to choose a picture.</p>` : "")
      + `<div class="pic-grid">${opts.map(o => `<button class="pic-opt${(o.url || null) === (ACC.picture_url || null) ? " on" : ""}" data-src="${esc(o.src)}" type="button">
          ${o.url ? `<img src="${esc(o.url)}" alt="">` : `<span class="pic-none">—</span>`}<small>${esc(o.label)}</small></button>`).join("")}</div>`;
    $$(".pic-opt", $("#picBox")).forEach(b => b.addEventListener("click", async () => {
      try { await S.setPicture(b.dataset.src); ACC = await S.access(); toast("Profile picture updated"); drawPics(); } catch (e) { toast(e.message, 5000); } }));
  };
  const drawChars = () => {
    const box = $("#wowList");
    box.innerHTML = chars.length ? chars.map(w => `<div class="wchar" data-id="${esc(w.id)}" style="--cc:${SP.classColor(w.class)}">
        <div class="wpic">${portrait(w, 56)}</div>
        <div class="winfo"><b>${esc(w.name || w.slug)}</b>${w.is_main ? ' <span class="prov main">MAIN</span>' : ""}
          <small>Level ${esc(w.level ?? "?")} ${esc(w.race || "")} <span style="color:var(--cc)">${esc(w.class || "")}</span>${w.faction ? " · " + esc(w.faction) : ""}${w.ruleset ? " · " + esc(w.ruleset) : ""}</small>
          <small>${w.guild ? "&lt;" + esc(w.guild) + "&gt;" : "No guild"}${w.item_level ? " · item level " + esc(w.item_level) : ""} · updated ${ago(w.fetched_at)}${!w.avatar_url && S.mode !== "demo" ? " · portrait not ready yet" : ""}</small></div>
        <div class="wact"><a class="btn sm" href="${armory(w)}" target="_blank" rel="noopener">Armory ↗</a>
          <button class="btn sm" data-act="refresh">Refresh</button>
          ${w.is_main ? "" : '<button class="btn sm" data-act="main">Make main</button>'}
          <button class="btn sm danger" data-act="unlink">Unlink</button></div></div>`).join("")
      : `<p class="muted" style="margin:0">No characters linked yet.</p>`;
    $$(".wchar", box).forEach(el => {
      const id = el.dataset.id;
      $$("[data-act]", el).forEach(b => b.addEventListener("click", async () => {
        const act = b.dataset.act;
        if (act === "unlink" && !b.dataset.armed) { b.dataset.armed = 1; b.textContent = "Click again"; return; }
        b.disabled = true;
        try {
          if (act === "refresh") { await S.wowRefresh(id); toast("Character updated from the armory"); }
          if (act === "main") { await S.wowSetMain(id); toast("Main character set"); }
          if (act === "unlink") { await S.wowUnlink(id); toast("Character unlinked"); ACC = await S.access(); }
          await loadChars();
        } catch (e) { toast(e.message, 6000); b.disabled = false; }
      }));
    });
  };
  const loadChars = async () => { chars = await S.wowList(); drawChars(); drawPics(); };
  loadChars().then(async () => {
    /* quietly refresh characters not updated in the last day (one at a time) */
    for (const w of chars.filter(x => !x.fetched_at || Date.now() - new Date(x.fetched_at) > 864e5)) { try { await S.wowRefresh(w.id); } catch (e) { break; } }
    if (chars.some(x => !x.fetched_at || Date.now() - new Date(x.fetched_at) > 864e5)) loadChars().catch(() => {});
  }).catch(e => ($("#wowList").innerHTML = `<div class="msg err">${esc(e.message)}</div>`));
  $("#wowLinkForm").addEventListener("submit", async e => {
    e.preventDefault(); const inp = $("#wowName"), btn = e.target.querySelector("button");
    if (!inp.value.trim()) return;
    btn.disabled = true; btn.textContent = "Looking up…";
    try { const w = await S.wowLink(inp.value); inp.value = ""; toast(`${(w && w.name) || "Character"} linked`); await loadChars(); }
    catch (err) { toast(err.message, 7000); }
    btn.disabled = false; btn.textContent = "Link character";
  });
  const box = $("#mfaBox");
  const drawMfa = async () => {
    if (!S.mfaSupported) { box.innerHTML = `<p class="muted" style="margin:0">Available once the site is connected to the database (not in demo mode).</p>`; return; }
    const fs = await S.mfaFactors();
    const lockLast = ACC.is_super && fs.length <= 1;
    box.innerHTML = `${fs.length ? `<p style="margin:0 0 10px"><span class="mfa-on">✓ ON</span> — ${fs.length} authenticator${fs.length > 1 ? "s" : ""} connected.
        ${fs.length < 2 ? "Add a backup so a lost phone can't lock you out." : ""}</p>
      <table class="tbl" style="margin-bottom:12px"><thead><tr><th>Authenticator</th><th>Added</th><th></th></tr></thead><tbody>
      ${fs.map(f => `<tr><td><b>${esc(f.friendly_name || "Authenticator")}</b></td><td>${fmtDate(f.created_at)}</td>
        <td style="text-align:right">${lockLast ? `<span class="muted" style="font-size:14px">Required for Super Admin</span>` : `<button class="btn sm danger" data-rmf="${esc(f.id)}">Remove</button>`}</td></tr>`).join("")}
      </tbody></table>` : `<p style="margin:0 0 10px"><span class="mfa-off">OFF</span></p>`}
      <div class="fgrid" id="addRow"><label class="field w3"><span>${fs.length ? "Backup authenticator name" : "Authenticator name"}</span>
        <input class="inp" id="mfaName" maxlength="40" value="${fs.length ? "Backup" : "Phone"}" placeholder="e.g. Phone, 1Password, Tablet"></label>
        <div class="field w3"><span>&nbsp;</span><button class="btn ${fs.length ? "" : "primary"}" id="mfaAdd" style="justify-self:start">${fs.length ? "+ Add backup authenticator" : "Turn on two-factor"}</button></div></div>
      <div id="mfaEnroll" style="max-width:380px"></div>
      ${ACC.is_super ? `<p class="help" style="margin:10px 0 0">Super Admins must keep at least one. Lost every device? Remove the factors in Supabase → Authentication → Users.</p>` : ""}`;
    $$("[data-rmf]", box).forEach(b => b.addEventListener("click", async () => {
      if (!b.dataset.armed) { b.dataset.armed = 1; b.textContent = "Click again"; setTimeout(() => { delete b.dataset.armed; b.textContent = "Remove"; }, 3000); return; }
      try { await S.mfaRemove(b.dataset.rmf); toast("Authenticator removed"); ACC = await S.access(); drawMfa(); } catch (e) { toast(e.message, 5000); } }));
    $("#mfaAdd").addEventListener("click", () => {
      const nm = $("#mfaName").value.trim() || (fs.length ? "Backup" : "Phone");
      $("#addRow").remove();
      enrollWidget($("#mfaEnroll"), async () => { toast(fs.length ? "Backup authenticator added" : "Two-factor is on"); ACC = await S.access(); drawMfa(); }, nm);
    });
  };
  drawMfa().catch(e => (box.innerHTML = `<div class="msg err">${esc(e.message)}</div>`));
  $("#saveUser").addEventListener("click", async () => {
    const u = $("#myUser").value.trim();
    if (u && !/^[A-Za-z0-9_.-]{3,20}$/.test(u)) return toast("Usernames are 3–20 letters, numbers, _ . or -", 4000);
    try { await S.updateMyUsername(u); ACC.username = u || null; toast(u ? `Username set — you can sign in as “${u}”` : "Username removed"); }
    catch (e) { toast(/duplicate|taken|unique/i.test(e.message) ? "That username is already taken" : e.message, 4000); } });
  $("#saveName").addEventListener("click", async () => {
    const n = $("#myName").value.trim(); if (!n) return toast("Name can't be empty");
    try { await S.updateMyName(n); ACC.display_name = n; buildNav(); toast("Name saved"); } catch (e) { toast(e.message, 4000); } });
  $("#savePw").addEventListener("click", async () => {
    const a = $("#pw1").value, b = $("#pw2").value;
    if (a.length < 8) return toast("Use at least 8 characters"); if (a !== b) return toast("Passwords don't match");
    try { await S.updatePassword(a); $("#pw1").value = $("#pw2").value = ""; toast(ACC.has_password === false ? "Password set — you can now sign in with email or username too" : "Password updated"); ACC = await S.access(); } catch (e) { toast(e.message, 4000); } });
}

/* ======================= BOOT ======================= */
(async function boot() {
  const timeout = ms => new Promise((_, rej) => setTimeout(() => rej(new Error("timeout")), ms));
  try { C = await Promise.race([S.loadContent(), timeout(6000)]); } catch (e) { C = SP.merge(SP.DEFAULTS, {}); }
  $("#signupNote").textContent = C.auth.signupNote || "";
  $("#demoBox").classList.toggle("hide", S.mode !== "demo");
  if (RECOVERY) { showAuth("reset"); return; }
  const offline = () => {
    showAuth(); msg($("#authMsg"), "err", "You're offline. Your sign-in is still saved on this computer — this page will reload automatically when you're back online.");
    window.addEventListener("online", () => location.reload(), { once: true });
  };
  const isNetErr = e => !navigator.onLine || /fetch|network|timeout|load failed/i.test((e && e.message) || "");
  const sess = await S.session().catch(e => (isNetErr(e) ? "offline" : null));
  if (sess === "offline" || (!sess && !navigator.onLine)) offline();
  else if (sess) await enter().catch(e => { if (isNetErr(e)) return offline(); showAuth(); msg($("#authMsg"), "err", e.message); });
  else showAuth(location.hash === "#signup" ? "signup" : "login");
  /* a failed Discord/Twitch sign-in comes back with ?error_description=… or #error_description=… */
  const oauthErr = new URLSearchParams(location.search).get("error_description") || new URLSearchParams(location.hash.slice(1)).get("error_description");
  if (oauthErr && !sess) { msg($("#authMsg"), "err", authErr(oauthErr)); history.replaceState(null, "", location.pathname); }
  S.onAuth(s => { if (!s && ACC) { ACC = null; showAuth(); } });
})();
})();
