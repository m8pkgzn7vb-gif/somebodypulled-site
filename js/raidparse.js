/* Somebody Pulled — combat log + chat log reader for the live raid map.
   Turns WoW log lines into: raider/boss positions, boss pulls, deaths and loot.
   Pure functions, no network: used by the Raid Logger page and testable on its own.

   Combat log line:  "12/8/2026 22:05:32.3491  SPELL_DAMAGE,srcGUID,"Name",0x512,0x0,dstGUID,"Name",0x10a48,0x0,spellId,"Spell",0x4,<advanced>,..."
   With Advanced Combat Logging, <advanced> describes one unit: infoGUID, ownerGUID, currentHP, maxHP, ..., positionX, positionY, uiMapID, facing, ...
   The exact number of advanced fields differs between game versions, so positions are found by their shape
   (two decimals, then a whole-number map ID, then a facing angle) instead of a fixed column. */
(function (root) {
  "use strict";

  /* split a CSV line, keeping "quoted, text" together */
  function splitCSV(s) {
    const out = []; let cur = "", q = false;
    for (let i = 0; i < s.length; i++) {
      const ch = s[i];
      if (ch === '"') { q = !q; continue; }
      if (ch === "," && !q) { out.push(cur); cur = ""; continue; }
      cur += ch;
    }
    out.push(cur);
    return out;
  }

  const isGUID = v => /^(Player|Creature|Pet|Vehicle|GameObject)-|^0000000000000000$/.test(v || "");
  const isDec = v => /^-?\d+\.\d+$/.test(v || "");
  const isInt = v => /^\d+$/.test(v || "");
  const prefixLen = ev => /^(SPELL_PERIODIC|SPELL_BUILDING|SPELL|RANGE|DAMAGE_SHIELD|DAMAGE_SPLIT)_/.test(ev) ? 3 : /^ENVIRONMENTAL_/.test(ev) ? 1 : 0;

  /* Retail class IDs by specialization (COMBATANT_INFO) — only classes that exist in WoW Forever */
  const SPEC_CLASS = { 62: "Mage", 63: "Mage", 64: "Mage", 65: "Paladin", 66: "Paladin", 70: "Paladin", 71: "Warrior", 72: "Warrior", 73: "Warrior",
    102: "Druid", 103: "Druid", 104: "Druid", 105: "Druid", 253: "Hunter", 254: "Hunter", 255: "Hunter", 256: "Priest", 257: "Priest", 258: "Priest",
    259: "Rogue", 260: "Rogue", 261: "Rogue", 262: "Shaman", 263: "Shaman", 264: "Shaman", 265: "Warlock", 266: "Warlock", 267: "Warlock" };

  /* find the advanced block's position fields; returns {i, hp, maxhp, x, y, m} or null */
  function findAdvanced(f, start) {
    if (!isGUID(f[start])) return null;
    for (let k = start + 6; k <= start + 18 && k + 3 < f.length; k++) {
      if (isDec(f[k]) && isDec(f[k + 1]) && isInt(f[k + 2]) && /^-?\d+(\.\d+)?$/.test(f[k + 3]) && Math.abs(+f[k + 3]) <= 7) {
        const m = +f[k + 2];
        if (m < 0 || m > 100000) continue;
        if (m === 0 && +f[k] === 0 && +f[k + 1] === 0) return null;   // "no position" (0.00, 0.00, map 0)
        return { guid: f[start], hp: +f[start + 2], maxhp: +f[start + 3], x: +f[k], y: +f[k + 1], m };
      }
    }
    return null;
  }

  /* map IDs for instances, which have no uiMapID in the log: 900000 + instance ID */
  const INSTANCE_BASE = 900000;

  function newState() {
    return {
      units: new Map(),        // guid -> {g, n, k, c, x, y, m, hp, d, t, maxhp, dirty}
      creatures: new Map(),    // guid -> {n, maxhp} during the current encounter
      encounter: null,         // {id, name}
      events: [],              // queued for sending
      loot: [],                // queued for sending
      me: null,                // the logging player's name (from the "mine" flag)
      zone: null,
      zoneId: 0,               // instance ID from ZONE_CHANGE (dungeons and raids log map 0)
      check: { lines: 0, positioned: 0, maps: {}, encounters: 0, deaths: 0, combatant: 0, lootLines: 0, lootWithId: 0, version: null, advanced: null },
    };
  }

  function touch(st, guid, name, kind, upd) {
    let u = st.units.get(guid);
    if (!u) { u = { g: guid, n: name, k: kind, c: null, hp: 100, d: false }; st.units.set(guid, u); }
    if (name) u.n = name;
    u.k = kind;
    Object.assign(u, upd); u.t = Date.now(); u.dirty = true;
    return u;
  }

  /* process one combat-log line */
  function combatLine(st, raw) {
    const sp = raw.indexOf("  "); if (sp < 0) return;
    const f = splitCSV(raw.slice(sp + 2).trim());
    const ev = f[0]; st.check.lines++;
    if (ev === "COMBAT_LOG_VERSION") { st.check.version = f[1]; st.check.advanced = f[3] === "1"; return; }
    if (ev === "ZONE_CHANGE") { st.zone = f[2] || st.zone; st.zoneId = +f[1] || 0; return; }
    if (ev === "ENCOUNTER_START") {
      st.encounter = { id: +f[1], name: f[2] }; st.creatures.clear(); st.check.encounters++;
      st.events.push({ t: "encounter_start", id: +f[1], name: f[2] });
      for (const u of st.units.values()) if (u.k === "boss") st.units.delete(u.g);
      return;
    }
    if (ev === "ENCOUNTER_END") {
      st.events.push({ t: "encounter_end", id: +f[1], name: f[2], ok: f[5] === "1" });
      st.encounter = null; st.creatures.clear();
      return;
    }
    if (ev === "COMBATANT_INFO") {
      st.check.combatant++;
      const guid = f[1]; const spec = [24, 25, 23].map(i => +f[i]).find(v => SPEC_CLASS[v]);
      if (guid && spec) { const u = st.units.get(guid); if (u) u.c = SPEC_CLASS[spec]; else st.units.set(guid, { g: guid, n: null, k: "raider", c: SPEC_CLASS[spec], hp: 100, d: false }); }
      return;
    }
    if (f.length < 9 || !isGUID(f[1]) && !isGUID(f[5])) return;
    const srcG = f[1], srcN = f[2], srcF = parseInt(f[3], 16) || 0, dstG = f[5], dstN = f[6], dstF = parseInt(f[7], 16) || 0;
    if (!st.me && srcG.startsWith("Player-") && (srcF & 0x1) && (srcF & 0x400)) st.me = srcN;   // affiliation mine + type player
    if (ev === "UNIT_DIED" || ev === "UNIT_DESTROYED") {
      st.check.deaths++;
      const u = st.units.get(dstG); if (u) { u.d = true; u.hp = 0; u.dirty = true; u.t = Date.now(); }
      if (st.encounter && st.creatures.has(dstG)) touch(st, dstG, dstN, "boss", { d: true, hp: 0 });
      return;
    }
    const adv = findAdvanced(f, 9 + prefixLen(ev));
    if (!adv) return;
    if (adv.m === 0) {                                      // inside a dungeon or raid: WoW Forever logs map 0
      if (!st.zoneId) return;
      adv.m = INSTANCE_BASE + st.zoneId;                    // e.g. Blackrock Spire (229) -> 900229
    }
    st.check.positioned++; st.check.maps[adv.m] = (st.check.maps[adv.m] || 0) + 1;
    const g = adv.guid;
    const name = g === srcG ? srcN : g === dstG ? dstN : null;
    const flags = g === srcG ? srcF : g === dstG ? dstF : 0;
    const hp = adv.maxhp > 0 ? Math.round(100 * adv.hp / adv.maxhp) : 100;
    if (g.startsWith("Player-")) {
      if (!(flags & 0x7) && flags) return;                 // not in my group: ignore other players nearby
      touch(st, g, name, "raider", { x: adv.x, y: adv.y, m: adv.m, hp, d: hp <= 0 });
    } else if (g.startsWith("Creature-") || g.startsWith("Vehicle-")) {
      if (!st.encounter) return;                            // trash is ignored
      st.creatures.set(g, { n: name, maxhp: adv.maxhp });
      let top = 0; for (const c of st.creatures.values()) top = Math.max(top, c.maxhp);
      if (adv.maxhp >= top * 0.5 || (name && st.encounter.name && st.encounter.name.includes(name))) {
        touch(st, g, name, "boss", { x: adv.x, y: adv.y, m: adv.m, hp, d: hp <= 0, maxhp: adv.maxhp });
        for (const u of st.units.values()) if (u.k === "boss" && u.maxhp && u.maxhp < top * 0.5) st.units.delete(u.g);   // demote adds
      }
    }
  }

  /* process one chat-log line; only loot is used */
  function chatLine(st, raw) {
    const m = /^\S+\s+\S+\s+(.*)$/.exec(raw.trim()); const text = m ? m[1] : raw;
    const lm = /^(.+?) receives? loot:\s*(.+?)\.?$/i.exec(text) || /^(You) receive loot:\s*(.+?)\.?$/i.exec(text);
    if (!lm) return;
    st.check.lootLines++;
    const who = /^you$/i.test(lm[1]) ? (st.me || "You") : lm[1].trim();
    const id = /\|Hitem:(\d+)/.exec(lm[2]);
    const nm = /\[([^\]]+)\]/.exec(lm[2]);
    if (id) st.check.lootWithId++;
    const name = nm ? nm[1] : lm[2].replace(/\s*x\d+$/, "").trim();
    if (!name) return;
    st.loot.push({ p: who, id: id ? +id[1] : null, name });
  }

  /* everything that changed since the last call, ready to send */
  function drain(st) {
    const units = [];
    for (const u of st.units.values()) {
      if (!u.dirty) continue; u.dirty = false;
      units.push({ g: u.g, n: u.n, k: u.k, c: u.c, x: u.x, y: u.y, m: u.m, hp: u.hp, d: u.d });
    }
    const out = { zone: st.zone, units, events: st.events.splice(0), loot: st.loot.splice(0) };
    return out;
  }

  /* plain-language verdict for the "log check" panel */
  function report(st) {
    const c = st.check, maps = Object.keys(c.maps);
    return {
      positions: c.positioned > 0, mapIds: maps.map(Number), encounters: c.encounters, lootLines: c.lootLines,
      lootHasIds: c.lootLines ? c.lootWithId > 0 : null, advanced: c.advanced, version: c.version, lines: c.lines, combatant: c.combatant,
    };
  }

  const api = { INSTANCE_BASE, newState, combatLine, chatLine, drain, report, splitCSV, findAdvanced, SPEC_CLASS };
  if (typeof module !== "undefined" && module.exports) module.exports = api; else root.SPRaidParse = api;
})(typeof window !== "undefined" ? window : globalThis);
