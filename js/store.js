/* =========================================================
   Data layer. Talks to Supabase when js/config.js is filled in,
   otherwise runs a DEMO backend stored in this browser only.
   Both expose the same async API: window.SPStore
   ========================================================= */
(function (g) {
  "use strict";
  const SP = g.SP;
  const cfg = g.SP_CONFIG || {};
  const LIVE = !!(cfg.supabaseUrl && cfg.supabaseAnonKey);
  const ALL_PERMS = SP.PERMS.map(p => p.id);

  /* ---------- Staying signed in ----------
     The sign-in is always saved in this browser (localStorage), so every tab and window shares it
     and it survives reloads, closed tabs and being offline.
     Remembered (default): it stays until the date below (60 days after signing in).
     Not remembered: a browser-session cookie marks it, and it is wiped on the first visit after
     the browser has been fully closed. */
  const REMEMBER_DAYS = 60, REM_KEY = "sp:remember_until", SESS_COOKIE = "sp_browser_session";
  const safe = st => { try { const t = "__sp"; st.setItem(t, "1"); st.removeItem(t); return st; } catch (e) { return null; } };
  const LS = safe(g.localStorage), SS = safe(g.sessionStorage);
  const memStore = {}; const MEM = { getItem: k => (k in memStore ? memStore[k] : null), setItem: (k, v) => (memStore[k] = String(v)), removeItem: k => delete memStore[k] };
  const hasSessCookie = () => new RegExp("(?:^|;\\s*)" + SESS_COOKIE + "=1").test(document.cookie);
  const setSessCookie = () => { try { document.cookie = SESS_COOKIE + "=1; path=/; SameSite=Lax" + (location.protocol === "https:" ? "; Secure" : ""); } catch (e) {} };
  const Remember = {
    until() { const v = LS && +LS.getItem(REM_KEY); return v || 0; },
    active() { return this.until() > Date.now(); },
    set(on) {
      setSessCookie();
      if (!LS) return;
      if (on) LS.setItem(REM_KEY, String(Date.now() + REMEMBER_DAYS * 864e5)); else LS.removeItem(REM_KEY);
    },
    storage() { return LS || SS || MEM; },
    enforce(isAuthKey) {
      if (!LS) return;
      // move sign-ins saved by the older per-tab version into shared storage
      if (SS) {
        const old = Object.keys(SS).filter(isAuthKey);
        if (old.length) { old.forEach(k => { if (LS.getItem(k) == null) LS.setItem(k, SS.getItem(k)); SS.removeItem(k); }); setSessCookie(); }
      }
      const u = this.until();
      const expired = u && u <= Date.now();
      const browserWasClosed = !this.active() && !hasSessCookie();
      if (expired || browserWasClosed) Object.keys(LS).filter(isAuthKey).forEach(k => LS.removeItem(k));
      if (expired) LS.removeItem(REM_KEY);
      setSessCookie();
    },
    adapter() { return { getItem: k => this.storage().getItem(k), setItem: (k, v) => this.storage().setItem(k, v), removeItem: k => { [LS, SS, MEM].forEach(st => st && st.removeItem(k)); } }; },
  };
  g.SPRemember = { days: REMEMBER_DAYS, until: () => Remember.until(), active: () => Remember.active(), set: on => Remember.set(on) };

  const OAUTH_SCOPES = { discord: "identify email", twitch: "user:read:email" };
  /* Discord shows its "Authorize" screen on every sign-in unless told not to; "none" skips it
     for people who already approved the site (first-timers still see it once). */
  const OAUTH_PARAMS = { discord: { prompt: "none" } };

  function loadScript(src) {
    return new Promise((res, rej) => {
      const s = document.createElement("script");
      s.src = src; s.onload = res; s.onerror = () => rej(new Error("Could not load " + src));
      document.head.appendChild(s);
    });
  }
  const clone = o => JSON.parse(JSON.stringify(o));
  function mergeAll(rows) {
    const out = {};
    for (const k of Object.keys(SP.DEFAULTS)) out[k] = SP.merge(SP.DEFAULTS[k], rows[k]);
    return out;
  }

  /* =================== SUPABASE =================== */
  function supabaseStore() {
    let client = null;
    async function sb() {
      if (client) return client;
      Remember.enforce(k => /^sb-.*-auth-token/.test(k));
      if (!g.supabase) await loadScript("js/vendor/supabase-2.120.0.min.js");
      client = g.supabase.createClient(cfg.supabaseUrl, cfg.supabaseAnonKey, {
        auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true, storage: Remember.adapter() },
      });
      return client;
    }
    const ok = ({ data, error }) => { if (error) throw new Error(error.message); return data; };

    /* A Leader's Group stays up while they use the site (see close_stale_groups in schema.sql), so real
       input marks the account seen: at most every 4 minutes, shared by all tabs. An idle open tab doesn't count. */
    const SEEN_KEY = "sp:seen_at", SEEN_EVERY = 4 * 60000;
    function seen() {
      const st = Remember.storage();
      if (Date.now() - (+st.getItem(SEEN_KEY) || 0) < SEEN_EVERY) return;
      st.setItem(SEEN_KEY, String(Date.now()));
      sb().then(async c => {
        const s = (await c.auth.getSession()).data.session;
        if (s) await c.from("profiles").update({ last_seen_at: new Date().toISOString() }).eq("id", s.user.id);
      }).catch(() => {});
    }
    ["pointerdown", "keydown", "wheel", "touchstart"].forEach(e => g.addEventListener(e, seen, { passive: true, capture: true }));

    return {
      mode: "live",
      async loadContent() {
        const c = await sb();
        const rows = ok(await c.from("site_content").select("key,value"));
        const map = {}; rows.forEach(r => (map[r.key] = r.value));
        return mergeAll(map);
      },
      async contentMeta() {
        const c = await sb();
        return ok(await c.from("site_content").select("key,updated_at,updated_by"));
      },
      async saveContent(key, value) {
        const c = await sb();
        ok(await c.from("site_content").upsert({ key, value }, { onConflict: "key" }));
      },
      /* ---- auth ---- */
      async session() { const c = await sb(); return (await c.auth.getSession()).data.session; },
      onAuth(cb) { sb().then(c => c.auth.onAuthStateChange((_e, s) => cb(s))); },
      async signIn(identifier, password, captchaToken) {
        const c = await sb();
        let email = String(identifier).trim();
        if (!email.includes("@")) {          // username → look up the e-mail (only works with the right password)
          const em = ok(await c.rpc("email_for_login", { u: email, pw: password }));
          if (!em) throw new Error("Invalid username or password");
          email = em;
        }
        ok(await c.auth.signInWithPassword({ email, password, options: captchaToken ? { captchaToken } : undefined }));
      },
      async usernameAvailable(u) { const c = await sb(); return !!ok(await c.rpc("username_available", { u })); },
      async updateMyUsername(u) {
        const c = await sb(); const s = await this.session();
        ok(await c.from("profiles").update({ username: u || null }).eq("id", s.user.id));
      },
      async signUp(email, password, displayName, captchaToken, username) {
        const c = await sb();
        if (username && !ok(await c.rpc("username_available", { u: username }))) throw new Error("That username is taken or not allowed");
        const data = ok(await c.auth.signUp({ email, password, options: {
          data: { display_name: displayName, username: username || null }, captchaToken,
          emailRedirectTo: location.origin + location.pathname } }));
        return { needsConfirm: !data.session };
      },
      /* Social sign-in: "discord" or "twitch" */
      async signInWith(provider) {
        const c = await sb();
        ok(await c.auth.signInWithOAuth({ provider, options: { redirectTo: location.origin + location.pathname, scopes: OAUTH_SCOPES[provider], queryParams: OAUTH_PARAMS[provider] } }));
      },
      async signInDiscord() { return this.signInWith("discord"); },
      socialSupported: true, discordSupported: true,
      async identities() { const c = await sb(); const r = await c.auth.getUserIdentities(); return (r.data && r.data.identities) || []; },
      async link(provider) {
        const c = await sb();
        ok(await c.auth.linkIdentity({ provider, options: { redirectTo: location.origin + location.pathname, scopes: OAUTH_SCOPES[provider] } }));
      },
      async unlink(provider) {
        const c = await sb();
        const ids = await this.identities();
        const nice = { twitch: "Twitch", google: "Google", apple: "Apple" }[provider] || "Discord";
        if (ids.length < 2) throw new Error(nice + " is this account's only way to sign in, so it can't be unlinked. Add a password or link another account first.");
        const d = ids.find(i => i.provider === provider); if (!d) return;
        ok(await c.auth.unlinkIdentity(d));
      },
      async linkDiscord() { return this.link("discord"); },
      async unlinkDiscord() { return this.unlink("discord"); },
      async resetPassword(email, captchaToken) {
        const c = await sb();
        ok(await c.auth.resetPasswordForEmail(email, { redirectTo: location.origin + location.pathname, captchaToken }));
      },
      async updatePassword(pw) { const c = await sb(); ok(await c.auth.updateUser({ password: pw })); },
      async signOut() { const c = await sb(); await c.auth.signOut(); },
      /* ---- two-factor (authenticator app) ---- */
      mfaSupported: true,
      async aal() { const c = await sb(); return ok(await c.auth.mfa.getAuthenticatorAssuranceLevel()); },
      async mfaFactors() { const c = await sb(); const d = ok(await c.auth.mfa.listFactors()); return (d.totp || []).filter(f => f.status === "verified"); },
      async mfaEnroll(name) {
        const c = await sb();
        const all = ok(await c.auth.mfa.listFactors()).all || [];
        for (const f of all.filter(f => f.status !== "verified")) await c.auth.mfa.unenroll({ factorId: f.id });
        const taken = new Set(all.filter(f => f.status === "verified").map(f => (f.friendly_name || "").toLowerCase()));
        let nm = (name || "Authenticator").trim().slice(0, 40) || "Authenticator", base = nm, n = 2;
        while (taken.has(nm.toLowerCase())) nm = `${base} ${n++}`;
        const d = ok(await c.auth.mfa.enroll({ factorType: "totp", friendlyName: nm }));
        return { factorId: d.id, qr: d.totp.qr_code, secret: d.totp.secret };
      },
      async mfaVerify(factorId, code) { const c = await sb(); ok(await c.auth.mfa.challengeAndVerify({ factorId, code: String(code).replace(/\s/g, "") })); },
      async mfaRemove(factorId) { const c = await sb(); ok(await c.auth.mfa.unenroll({ factorId })); },
      async access() {
        const c = await sb();
        const a = ok(await c.rpc("my_access"));
        if (a) await c.from("profiles").update({ last_seen_at: new Date().toISOString() }).eq("id", a.id);
        return a;
      },
      async client() { return sb(); },
      /* ---- live raid map ---- */
      raidSupported: true,
      async pairLogger(id, code) { const c = await sb(); return ok(await c.rpc("pair_logger", { lid: id, lcode: code })); },
      async listLoggers() { const c = await sb(); return ok(await c.rpc("list_loggers")) || []; },
      async unpairLogger(id) { const c = await sb(); ok(await c.rpc("unpair_logger", { lid: id })); },
      async raidSessions() { const c = await sb(); return ok(await c.from("raid_sessions").select("*, raid_pulls(count), raid_loot(count)").order("last_at", { ascending: false }).limit(60)) || []; },
      async archiveRaid(id, name) { const c = await sb(); ok(await c.rpc("archive_raid", { sid: id, aname: name })); },
      async deleteRaid(id) { const c = await sb(); ok(await c.rpc("delete_raid", { sid: id })); },
      /* ---- WoW Forever characters (looked up by the database through Blizzard's API) ---- */
      wowSupported: true,
      async wowList() { const c = await sb(); const s = await this.session(); if (!s) return [];
        return ok(await c.from("wow_characters").select("*").eq("user_id", s.user.id).order("is_main", { ascending: false }).order("created_at")); },
      async wowLink(name) { const c = await sb(); return ok(await c.rpc("link_wow_character", { full_name: name })); },
      async wowRefresh(id) { const c = await sb(); return ok(await c.rpc("refresh_wow_character", { cid: id })); },
      async wowUnlink(id) { const c = await sb(); ok(await c.rpc("unlink_wow_character", { cid: id })); },
      async wowSetMain(id) { const c = await sb(); ok(await c.rpc("set_main_wow_character", { cid: id })); },
      async setPicture(src) { const c = await sb(); return ok(await c.rpc("set_profile_picture", { src })); },
      async blizzardStatus() { const c = await sb(); return ok(await c.rpc("blizzard_status")); },
      async setBlizzardKeys(id, secret) { const c = await sb(); ok(await c.rpc("set_blizzard_keys", { cid: id, csecret: secret })); },
      async wclStatus() { const c = await sb(); return ok(await c.rpc("wcl_status")); },
      async setWclKeys(id, secret) { const c = await sb(); ok(await c.rpc("set_wcl_keys", { cid: id, csecret: secret })); },
      async setWclGuild(guild, site) { const c = await sb(); return ok(await c.rpc("set_wcl_guild", { guild, site })); },
      async updateMyName(name) {
        const c = await sb(); const s = await this.session();
        ok(await c.from("profiles").update({ display_name: name }).eq("id", s.user.id));
      },
      /* ---- applications ---- */
      async submitApplication(app) {
        const c = await sb();
        ok(await c.from("applications").insert(app));
      },
      async listApplications() {
        const c = await sb();
        return ok(await c.from("applications").select("*").order("created_at", { ascending: false }));
      },
      async updateApplication(id, patch) { const c = await sb(); ok(await c.from("applications").update(patch).eq("id", id)); },
      async deleteApplication(id) { const c = await sb(); ok(await c.from("applications").delete().eq("id", id)); },
      /* ---- accounts & ranks ---- */
      async listUsers() {
        const c = await sb();
        const users = ok(await c.from("profiles").select("*").order("created_at"));
        const flags = ok(await c.rpc("account_flags")) || [];
        const m = Object.fromEntries(flags.map(f => [f.id, f]));
        users.forEach(u => { const f = m[u.id] || {}; u.has_password = !!f.has_password; u.providers = f.providers || []; });
        try {
          const mains = ok(await c.from("wow_characters").select("user_id,name,level,class,avatar_url").eq("is_main", true)) || [];
          const mm = Object.fromEntries(mains.map(x => [x.user_id, x]));
          users.forEach(u => (u.main_char = mm[u.id] || null));
        } catch (e) {}
        return users;
      },
      async updateUser(id, patch) { const c = await sb(); ok(await c.from("profiles").update(patch).eq("id", id)); },
      async listRoles() { const c = await sb(); return ok(await c.from("roles").select("*").order("rank", { ascending: false })); },
      async createRole(r) { const c = await sb(); ok(await c.from("roles").insert(r)); },
      async updateRole(id, patch) { const c = await sb(); ok(await c.from("roles").update(patch).eq("id", id)); },
      async deleteRole(id) { const c = await sb(); ok(await c.from("roles").delete().eq("id", id)); },
      /* ---- private settings ---- */
      async getPrivate(key) {
        const c = await sb();
        const r = ok(await c.from("private_settings").select("value").eq("key", key).maybeSingle());
        return r ? r.value : null;
      },
      async setPrivate(key, value) { const c = await sb(); ok(await c.from("private_settings").upsert({ key, value })); },
    };
  }

  /* =================== DEMO (this browser only) =================== */
  function demoStore() {
    const K = "spdemo5:";
    const get = (k, d) => { try { const v = localStorage.getItem(K + k); return v ? JSON.parse(v) : d; } catch (e) { return d; } };
    const set = (k, v) => { try { localStorage.setItem(K + k, JSON.stringify(v)); } catch (e) {} };
    const uid = () => Math.random().toString(36).slice(2, 10);
    const wait = (ms = 120) => new Promise(r => setTimeout(r, ms));
    let mem = {};  // fallback when storage is blocked
    const sget = (k, d) => { const v = get(k, undefined); return v === undefined ? (k in mem ? mem[k] : d) : v; };
    const sset = (k, v) => { mem[k] = v; set(k, v); };

    function demoRoster() {
      const raw = [
        ["Pulledbyme", "Mage", "DPS", "Guild Master"], ["Shieldwallsy", "Warrior", "Tank", "Officer"], ["Holyheals", "Priest", "Healer", "Officer"],
        ["Raidleaderbob", "Shaman", "Healer", "Officer"], ["Frostyfingers", "Mage", "DPS", "Raider"], ["Backstabbath", "Rogue", "DPS", "Raider"],
        ["Dotsalot", "Warlock", "DPS", "Raider"], ["Barkskinbarb", "Druid", "Tank", "Raider"], ["Totemtom", "Shaman", "Healer", "Raider"],
        ["Aimedshotz", "Hunter", "DPS", "Raider"], ["Tauntaun", "Warrior", "Tank", "Raider"], ["Felfrank", "Warlock", "DPS", "Raider"],
        ["Shadowmend", "Priest", "Healer", "Raider"], ["Stabbysue", "Rogue", "DPS", "Member"], ["Moonfiend", "Druid", "Healer", "Member"],
        ["Petpuller", "Hunter", "DPS", "Member"], ["Arcanagrams", "Mage", "DPS", "Member"], ["Windfurydan", "Shaman", "DPS", "Member"],
        ["Cleavecleave", "Warrior", "DPS", "Member"], ["Soulshardy", "Warlock", "DPS", "Initiate"], ["Renewal", "Priest", "Healer", "Initiate"],
        ["Pullsalot", "Hunter", "DPS", "Initiate"], ["Blinkblink", "Mage", "DPS", "Alt"], ["Sapperstan", "Rogue", "DPS", "Alt"],
      ];
      const members = raw.map((r, i) => ({ id: "m" + (i + 1), name: r[0], cls: r[1], role: r[2], rank: r[3], level: 60, note: "" }));
      const ids = n => members.slice(0, n).map(m => m.id);
      const roster = clone(SP.DEFAULTS.roster);
      roster.members = members;
      const T = roster.teams;
      T[0].slots = ["m2", "m8", "m3", "m4", "m5", "m6", "m7", "m10", "m1", "m9"]; T[0].note = "Tuesday 7:30 PM";
      T[1].slots = ["m11", "m13", "m15", "m12", "m14", "m16", "m17", "m18", null, null]; T[1].note = "Thursday 7:30 PM";
      T[4].slots = ids(20);
      T[5].slots = ids(24);
      return roster;
    }
    function seed() {
      if (sget("seeded")) return;
      const roles = SP.DEFAULT_ROLES.map(r => Object.assign({ id: uid() }, clone(r)));
      const superR = roles.find(r => r.is_super), off = roles.find(r => r.name === "Officer"),
            rl = roles.find(r => r.name === "Raid Leader"), mem0 = roles.find(r => r.is_default);
      const now = Date.now();
      sset("roles", roles);
      sset("users", [
        { id: "demo-super", email: "admin@demo.gg", username: "guildmaster", password: "demo", display_name: "Guild Master", provider: "email", role_id: superR.id, active: true, created_at: new Date(now - 864e5 * 30).toISOString() },
        { id: uid(), email: "officer@demo.gg", username: "raidleaderbob", password: "demo", display_name: "Raidleaderbob", discord_name: "Bob the Raid Leader", twitch_name: "BobRaids", twitch_login: "bobraids", provider: "discord", role_id: rl.id, active: true, created_at: new Date(now - 864e5 * 12).toISOString() },
        { id: uid(), email: "healer@demo.gg", username: "holyheals", password: "demo", display_name: "Holyheals", provider: "email", role_id: off.id, active: true, created_at: new Date(now - 864e5 * 6).toISOString() },
        { id: uid(), email: "discordfan@demo.gg", username: "discordfan", password: null, display_name: "Discordfan", discord_name: "Discord Fan", provider: "discord", role_id: mem0.id, active: true, created_at: new Date(now - 36e5).toISOString() },
        { id: uid(), email: "newbie@demo.gg", username: "pullsalot", password: "demo", display_name: "Pullsalot", provider: "email", role_id: mem0.id, active: true, created_at: new Date(now - 864e5).toISOString() },
      ]);
      sset("apps", [
        { id: 2, created_at: new Date(now - 36e5 * 3).toISOString(), name: "Frostyfingers", cls: "Mage", level: 58, discord: "frosty#0420", about: "Arcane mage, BRD farm veteran, can raid Tue/Thu.", status: "new", notes: null },
        { id: 1, created_at: new Date(now - 864e5 * 2).toISOString(), name: "Shieldwallsy", cls: "Warrior", level: 60, discord: "shieldy", about: "Prot warrior, Ony attuned. Looking for a chill raid team.", status: "contacted", notes: "Talked on Discord, trial Tuesday" },
      ]);
      sset("content", { roster: demoRoster() });
      sset("private", { discord_webhook: "" });
      sset("seeded", true);
    }
    seed();
    let listeners = [];
    Remember.enforce(k => k === K + "session");
    const getSess = () => { const v = Remember.storage().getItem(K + "session"); return v ? JSON.parse(v) : null; };
    const setSess = id => { [LS, SS].forEach(st => st && st.removeItem(K + "session")); if (id) Remember.storage().setItem(K + "session", JSON.stringify(id)); };
    const me = () => { const id = getSess(); return id ? sget("users", []).find(u => u.id === id) : null; };
    const sessionObj = () => { const u = me(); return u ? { user: { id: u.id, email: u.email, user_metadata: { display_name: u.display_name } } } : null; };
    const roleOf = u => sget("roles", []).find(r => r.id === u.role_id) || null;
    const can = p => { const u = me(); if (!u || !u.active) return false; const r = roleOf(u); return !!r && (r.is_super || r.permissions.includes(p)); };
    const isSuper = () => { const u = me(); const r = u && roleOf(u); return !!(r && r.is_super && u.active); };
    const deny = msg => { throw new Error(msg || "You don't have permission to do that."); };
    const fire = () => listeners.forEach(cb => cb(sessionObj()));

    return {
      mode: "demo",
      async loadContent() { await wait(40); return mergeAll(sget("content", {})); },
      async contentMeta() { return Object.entries(sget("contentMeta", {})).map(([key, m]) => Object.assign({ key }, m)); },
      async saveContent(key, value) {
        await wait(); if (!can(SP.permForKey(key))) deny();
        const c = sget("content", {}); c[key] = value; sset("content", c);
        const m = sget("contentMeta", {}); m[key] = { updated_at: new Date().toISOString(), updated_by: me().id }; sset("contentMeta", m);
      },
      async session() { return sessionObj(); },
      onAuth(cb) { listeners.push(cb); },
      async signIn(email, password) {
        await wait(300);
        const id = String(email).toLowerCase().trim();
        const u = sget("users", []).find(x => x.email.toLowerCase() === id || (x.username || "").toLowerCase() === id);
        if (!u || u.password !== password) deny(id.includes("@") ? "Invalid login credentials" : "Invalid username or password");
        if (!u.active) deny("This account has been disabled");
        setSess(u.id); fire();
      },
      async signUp(email, password, displayName, _captcha, username) {
        await wait(300);
        const users = sget("users", []);
        if (users.some(x => x.email.toLowerCase() === email.toLowerCase())) deny("An account with that email already exists");
        if (username && !(await this.usernameAvailable(username))) deny("That username is taken or not allowed");
        const def = sget("roles", []).find(r => r.is_default);
        const u = { id: uid(), email, username: username || null, password, display_name: displayName || email.split("@")[0], provider: "email", role_id: def && def.id, active: true, created_at: new Date().toISOString() };
        users.push(u); sset("users", users); setSess(u.id); fire();
        return { needsConfirm: false };
      },
      async signInWith(p) { deny(({ twitch: "Twitch", google: "Google", apple: "Apple" }[p] || "Discord") + " login works once the site is connected to Supabase."); },
      async signInDiscord() { return this.signInWith("discord"); },
      socialSupported: false, discordSupported: false,
      async identities() { return []; },
      async link(p) { deny(({ twitch: "Twitch", google: "Google", apple: "Apple" }[p] || "Discord") + " linking works once the site is connected to Supabase."); },
      async unlink(p) { return this.link(p); },
      async linkDiscord() { return this.link("discord"); },
      async unlinkDiscord() { return this.link("discord"); },
      mfaSupported: false,
      async aal() { return { currentLevel: "aal1", nextLevel: "aal1" }; },
      async mfaFactors() { return []; },
      async mfaEnroll() { deny("Two-factor login works once the site is connected to Supabase."); },
      async mfaVerify() { deny("Two-factor login works once the site is connected to Supabase."); },
      async mfaRemove() { deny("Two-factor login works once the site is connected to Supabase."); },
      async resetPassword() { await wait(); },
      async updatePassword(pw) { const users = sget("users", []); const u = users.find(x => x.id === getSess()); u.password = pw; sset("users", users); },
      async signOut() { setSess(null); fire(); },
      async access() {
        const u = me(); if (!u) return null; const r = roleOf(u);
        return { id: u.id, email: u.email, username: u.username || null, display_name: u.display_name, active: u.active,
                 discord_name: u.discord_name || null, avatar_url: null, discord_linked: !!u.discord_name,
                 twitch_name: u.twitch_name || null, twitch_login: u.twitch_login || null, twitch_avatar_url: null, twitch_linked: !!u.twitch_login, has_password: !!u.password, role: r ? r.name : null, role_id: u.role_id,
                 is_super: !!(r && r.is_super), permissions: r ? (r.is_super ? ALL_PERMS : r.permissions) : [] };
      },
      async client() { return null; },
      raidSupported: false,
      async pairLogger() { deny("Pairing a Raid Logger works once the site is connected to Supabase."); },
      async listLoggers() { return []; },
      async unpairLogger() {},
      async raidSessions() { return []; },
      async archiveRaid() { deny("Works once the site is connected to Supabase."); },
      async deleteRaid() { deny("Works once the site is connected to Supabase."); },
      /* ---- WoW Forever characters: demo makes up character details so the screens can be tried ---- */
      wowSupported: true,
      async wowList() { const id = getSess(); return sget("wow", []).filter(w => w.user_id === id).sort((a, b) => (b.is_main - a.is_main) || a.created_at.localeCompare(b.created_at)); },
      async wowLink(name) {
        await wait(); const id = getSess(); if (!id) deny("Sign in first.");
        const slug = (name || "").trim().toLowerCase().replace(/\s+/g, "-");
        if (!/^[a-z\u00c0-\u024f]{2,24}-[a-z\u00c0-\u024f]{2,24}$/.test(slug)) deny('Enter your character\'s first name and surname, like "Thrall Doomhammer".');
        const all = sget("wow", []); const ex = all.find(w => w.slug === slug);
        if (ex && ex.user_id !== id) deny("That character is already linked to another member. Ask an officer if it's yours.");
        if (ex) return ex;
        const mine = all.filter(w => w.user_id === id); if (mine.length >= 5) deny("You can link up to 5 characters. Unlink one first.");
        const h = [...slug].reduce((a, ch) => (a * 31 + ch.charCodeAt(0)) >>> 0, 7);
        const cls = SP.CLASSES[h % SP.CLASSES.length], races = ["Orc", "Troll", "Tauren", "Undead"];
        const nice = slug.split("-").map(x => x[0].toUpperCase() + x.slice(1)).join(" ");
        const w = { id: uid(), user_id: id, region: "us", slug, name: nice, level: 40 + (h % 21), class: cls, race: races[h % 4], faction: "Horde",
          guild: "Somebody Pulled", ruleset: "PvP", item_level: 50 + (h % 25), last_login: new Date(Date.now() - (h % 72) * 36e5).toISOString(),
          avatar_url: null, inset_url: null, main_url: null, is_main: mine.length === 0, fetched_at: new Date().toISOString(), created_at: new Date().toISOString() };
        all.push(w); sset("wow", all); return w;
      },
      async wowRefresh(id) { await wait(); const all = sget("wow", []); const w = all.find(x => x.id === id); if (w) { w.fetched_at = new Date().toISOString(); sset("wow", all); } return w; },
      async wowUnlink(id) { await wait(); let all = sget("wow", []); const w = all.find(x => x.id === id); all = all.filter(x => x.id !== id);
        if (w && w.is_main) { const n = all.find(x => x.user_id === w.user_id); if (n) n.is_main = true; } sset("wow", all); },
      async wowSetMain(id) { const me_ = getSess(); const all = sget("wow", []); all.forEach(x => { if (x.user_id === me_) x.is_main = x.id === id; }); sset("wow", all); },
      async setPicture() { deny("Character portraits come from Blizzard, so picking one works once the site is connected to Supabase."); },
      async blizzardStatus() { return { configured: false, demo: true }; },
      async setBlizzardKeys() { deny("Blizzard API keys can only be saved once the site is connected to Supabase."); },
      async wclStatus() { return null; },
      async setWclKeys() { deny("Warcraft Logs keys can only be saved once the site is connected to Supabase."); },
      async setWclGuild() { deny("Works once the site is connected to Supabase."); },
      async updateMyName(name) { const users = sget("users", []); users.find(x => x.id === getSess()).display_name = name; sset("users", users); },
      async usernameAvailable(u) {
        return /^[A-Za-z0-9_.-]{3,20}$/.test(u || "") && !sget("users", []).some(x => (x.username || "").toLowerCase() === u.toLowerCase());
      },
      async updateMyUsername(u) {
        const users = sget("users", []); const me0 = users.find(x => x.id === getSess());
        if (u && (me0.username || "").toLowerCase() !== u.toLowerCase() && !(await this.usernameAvailable(u))) deny("That username is taken or not allowed");
        me0.username = u || null; sset("users", users);
      },
      async submitApplication(app) {
        await wait(300);
        const apps = sget("apps", []); const id = apps.reduce((m, a) => Math.max(m, a.id), 0) + 1;
        apps.unshift(Object.assign({ id, created_at: new Date().toISOString(), status: "new", notes: null }, app)); sset("apps", apps);
      },
      async listApplications() { if (!can("applications.view")) deny(); return clone(sget("apps", [])); },
      async updateApplication(id, patch) { if (!can("applications.view")) deny(); const a = sget("apps", []); Object.assign(a.find(x => x.id === id), patch); sset("apps", a); },
      async deleteApplication(id) { if (!can("applications.view")) deny(); sset("apps", sget("apps", []).filter(x => x.id !== id)); },
      async listUsers() {
        const strip = u => Object.assign({}, u, { password: undefined, has_password: !!u.password,
          providers: [u.password && "email", u.discord_name && "discord", u.twitch_login && "twitch", ...(u.providers || [])].filter(Boolean),
          main_char: sget("wow", []).find(w => w.user_id === u.id && w.is_main) || null });
        if (!can("users.manage")) return [strip(me())];
        return sget("users", []).map(strip);
      },
      async updateUser(id, patch) {
        await wait();
        const users = sget("users", []); const u = users.find(x => x.id === id);
        const roles = sget("roles", []);
        if (("role_id" in patch && patch.role_id !== u.role_id) || ("active" in patch && patch.active !== u.active)) {
          if (!can("users.manage")) deny("You do not have permission to change ranks or account status");
          const oldS = (roles.find(r => r.id === u.role_id) || {}).is_super, newS = (roles.find(r => r.id === (patch.role_id || u.role_id)) || {}).is_super;
          const nr = roles.find(r => r.id === patch.role_id);
          if ("role_id" in patch && nr && (nr.is_super || nr.permissions.length) && !u.password)
            deny("Officer and admin ranks need a verified email account with a password. Ask them to set a password in My Account first.");
          if ((oldS || newS) && !isSuper()) deny("Only a Super Admin can grant or change Super Admin accounts");
          const willActive = "active" in patch ? patch.active : u.active;
          if (oldS && (!newS || !willActive) && !users.some(x => x.id !== u.id && x.active && (roles.find(r => r.id === x.role_id) || {}).is_super))
            deny("There must always be at least one active Super Admin");
        }
        Object.assign(u, patch); sset("users", users);
      },
      async listRoles() { return clone(sget("roles", [])).sort((a, b) => b.rank - a.rank); },
      async createRole(r) {
        if (!can("roles.manage")) deny();
        const roles = sget("roles", []);
        if (roles.some(x => x.name.toLowerCase() === r.name.toLowerCase())) deny("A rank with that name already exists");
        if (r.is_default) roles.forEach(x => (x.is_default = false));
        roles.push(Object.assign({ id: uid(), is_super: false, is_default: false, permissions: [] }, r)); sset("roles", roles);
      },
      async updateRole(id, patch) {
        if (!can("roles.manage")) deny();
        const roles = sget("roles", []); const r = roles.find(x => x.id === id);
        if (r.is_super && !isSuper()) deny("Only a Super Admin can change the Super Admin rank");
        if (patch.name && roles.some(x => x.id !== id && x.name.toLowerCase() === patch.name.toLowerCase())) deny("A rank with that name already exists");
        if (patch.is_default) roles.forEach(x => (x.is_default = false));
        Object.assign(r, patch); sset("roles", roles);
      },
      async deleteRole(id) {
        if (!can("roles.manage")) deny();
        const roles = sget("roles", []); const r = roles.find(x => x.id === id);
        if (r.is_super) deny("The Super Admin rank cannot be deleted");
        if (r.is_default) deny("The default rank for new accounts cannot be deleted");
        sset("roles", roles.filter(x => x.id !== id));
        const users = sget("users", []); users.forEach(u => { if (u.role_id === id) u.role_id = null; }); sset("users", users);
      },
      async getPrivate(key) { if (!can("settings.manage")) deny(); return (sget("private", {}))[key] || null; },
      async setPrivate(key, value) { if (!can("settings.manage")) deny(); const p = sget("private", {}); p[key] = value; sset("private", p); },
      resetDemo() { Object.keys(localStorage).filter(k => k.startsWith(K)).forEach(k => localStorage.removeItem(k)); mem = {}; seed(); },
    };
  }

  g.SPStore = LIVE ? supabaseStore() : demoStore();
})(window);
