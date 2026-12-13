/* Somebody Pulled — fixed data for the Parses page: specs, roles, character-window slots,
   stat names, and a small made-up data set so the page can be tried in demo mode. */
(function (g) {
  "use strict";

  // class → specs (first = default). Keys match the BiS lists in the database.
  const SPECS = {
    Warrior: [["fury", "Fury"], ["arms", "Arms"], ["protection", "Protection"]],
    Paladin: [["retribution", "Retribution"], ["holy", "Holy"], ["protection", "Protection"]],
    Hunter: [["marksmanship", "Marksmanship"], ["beast-mastery", "Beast Mastery"], ["survival", "Survival"]],
    Rogue: [["combat", "Combat"], ["assassination", "Assassination"], ["subtlety", "Subtlety"]],
    Priest: [["holy", "Holy"], ["shadow", "Shadow"], ["discipline", "Discipline"]],
    Shaman: [["restoration", "Restoration"], ["elemental", "Elemental"], ["enhancement", "Enhancement"]],
    Mage: [["arcane", "Arcane"], ["fire", "Fire"], ["frost", "Frost"]],
    Warlock: [["destruction", "Destruction"], ["affliction", "Affliction"], ["demonology", "Demonology"]],
    Druid: [["restoration", "Restoration"], ["balance", "Balance"], ["feral", "Feral"]],
  };
  const ROLE = {
    "warrior:fury": "melee", "warrior:arms": "melee", "warrior:protection": "tank",
    "paladin:retribution": "melee", "paladin:holy": "healer", "paladin:protection": "tank",
    "hunter:marksmanship": "hunter", "hunter:beast-mastery": "hunter", "hunter:survival": "hunter",
    "rogue:combat": "melee", "rogue:assassination": "melee", "rogue:subtlety": "melee",
    "priest:holy": "healer", "priest:discipline": "healer", "priest:shadow": "caster",
    "shaman:restoration": "healer", "shaman:elemental": "caster", "shaman:enhancement": "melee",
    "mage:arcane": "caster", "mage:fire": "caster", "mage:frost": "caster",
    "warlock:destruction": "caster", "warlock:affliction": "caster", "warlock:demonology": "caster",
    "druid:restoration": "healer", "druid:balance": "caster", "druid:feral": "melee",
  };
  // WCL spec icon names ("Mage-Arcane") → our spec key
  const RELIC_CLASSES = ["Paladin", "Shaman", "Druid"];

  // character window: Blizzard slot type → [label, BiS slot, side]
  const SLOTS = [
    ["HEAD", "Head", "Head", "L"], ["NECK", "Neck", "Neck", "L"], ["SHOULDER", "Shoulders", "Shoulders", "L"],
    ["BACK", "Back", "Back", "L"], ["CHEST", "Chest", "Chest", "L"], ["SHIRT", "Shirt", null, "L"],
    ["TABARD", "Tabard", null, "L"], ["WRIST", "Wrist", "Wrist", "L"],
    ["HANDS", "Hands", "Hands", "R"], ["WAIST", "Waist", "Waist", "R"], ["LEGS", "Legs", "Legs", "R"],
    ["FEET", "Feet", "Feet", "R"], ["FINGER_1", "Finger", "Ring", "R"], ["FINGER_2", "Finger", "Ring", "R"],
    ["TRINKET_1", "Trinket", "Trinket", "R"], ["TRINKET_2", "Trinket", "Trinket", "R"],
    ["MAIN_HAND", "Main Hand", "Main Hand", "B"], ["OFF_HAND", "Off Hand", "Off Hand", "B"], ["RANGED", "Ranged", "Ranged", "B"],
  ];
  // slots that usually take a permanent enchant at 60
  const ENCHANTABLE = ["Head", "Back", "Chest", "Wrist", "Hands", "Legs", "Feet", "Main Hand", "Off Hand", "Two-Hand", "Ranged", "Shoulders"];

  const STAT = {
    STRENGTH: "Strength", AGILITY: "Agility", STAMINA: "Stamina", INTELLECT: "Intellect", SPIRIT: "Spirit",
    ARMOR: "Armor", DPS: "Weapon DPS", SPELL_POWER: "Spell Damage", HEALING: "Healing", SPELL_CRIT: "Spell Crit %",
    SPELL_HIT: "Spell Hit %", CRIT: "Crit %", HIT: "Hit %", ATTACK_POWER: "Attack Power", RANGED_ATTACK_POWER: "Ranged AP",
    MP5: "Mana per 5", HP5: "Health per 5", DEFENSE: "Defense", DODGE: "Dodge %", PARRY: "Parry %", BLOCK: "Block %",
    BLOCK_VALUE: "Block Value", SPELL_PEN: "Spell Penetration", FIRE_RESISTANCE: "Fire Resist", FROST_RESISTANCE: "Frost Resist",
    SHADOW_RESISTANCE: "Shadow Resist", NATURE_RESISTANCE: "Nature Resist", ARCANE_RESISTANCE: "Arcane Resist",
    FIRE_DAMAGE: "Fire Damage", FROST_DAMAGE: "Frost Damage", SHADOW_DAMAGE: "Shadow Damage", ARCANE_DAMAGE: "Arcane Damage",
    NATURE_DAMAGE: "Nature Damage", HOLY_DAMAGE: "Holy Damage", ITEM_LEVEL: "Item Level",
  };
  // which stats matter most, by role (shown first and bolded in comparisons)
  const KEY_STATS = {
    caster: ["SPELL_POWER", "SPELL_HIT", "SPELL_CRIT", "INTELLECT", "FIRE_DAMAGE", "FROST_DAMAGE", "SHADOW_DAMAGE", "ARCANE_DAMAGE", "NATURE_DAMAGE", "STAMINA"],
    healer: ["HEALING", "MP5", "INTELLECT", "SPELL_CRIT", "SPIRIT", "STAMINA"],
    melee: ["ATTACK_POWER", "HIT", "CRIT", "STRENGTH", "AGILITY", "DPS", "STAMINA"],
    hunter: ["AGILITY", "RANGED_ATTACK_POWER", "ATTACK_POWER", "HIT", "CRIT", "DPS", "INTELLECT", "STAMINA"],
    tank: ["STAMINA", "DEFENSE", "ARMOR", "DODGE", "PARRY", "BLOCK", "BLOCK_VALUE", "STRENGTH", "AGILITY", "HIT"],
  };

  const QCOLOR = { POOR: "#9d9d9d", COMMON: "#ffffff", UNCOMMON: "#1eff00", RARE: "#0070dd", EPIC: "#a335ee", LEGENDARY: "#ff8000", ARTIFACT: "#e6cc80", HEIRLOOM: "#00ccff" };
  const WCL_QUALITY = { 0: "POOR", 1: "COMMON", 2: "UNCOMMON", 3: "RARE", 4: "EPIC", 5: "LEGENDARY" };
  const parseColor = p => p == null ? "#888" : p >= 100 ? "#e5cc80" : p >= 99 ? "#e268a8" : p >= 95 ? "#ff8000" : p >= 75 ? "#a335ee" : p >= 50 ? "#0070ff" : p >= 25 ? "#1eff00" : "#9d9d9d";

  /* ---------- demo data (only used when the site has no database) ---------- */
  const it = (id, name, quality, level, slot, kind, stats, extra) => Object.assign({ id, name, quality, level, slot, kind,
    bind: "Binds when picked up", req: 60, stats: stats.map(([t, v]) => ({ t, v, d: (v > 0 ? "+" : "") + v + " " + (STAT[t] || t) })) }, extra || {});
  const eq = s => ({ spells: ["Equip: Increases damage and healing done by magical spells and effects by up to " + s + "."] });
  const DEMO_ITEMS = [
    it(22267, "Spellweaver's Turban", "RARE", 63, "Head", "Cloth", [["INTELLECT", 9], ["STAMINA", 9]], Object.assign({ armor: 66 }, eq(36))),
    it(278457, "Starsong Circlet", "EPIC", 70, "Head", "Cloth", [["INTELLECT", 18], ["STAMINA", 14], ["SPIRIT", 8]], Object.assign({ armor: 78 }, eq(32), { spells: ["Equip: Increases damage and healing done by magical spells and effects by up to 32.", "Equip: Improves your chance to hit with spells by 1%."] })),
    it(226773, "Feralheart Cowl", "RARE", 62, "Head", "Leather", [["INTELLECT", 18], ["STAMINA", 10], ["SPIRIT", 10]], eq(12)),
    it(22403, "Nacreous Shell Necklace", "RARE", 62, "Neck", "Miscellaneous", [["STAMINA", 4]], eq(21)),
    it(278495, "King's Covenant", "EPIC", 70, "Neck", "Miscellaneous", [["INTELLECT", 10], ["STAMINA", 9]], eq(23)),
    it(19426, "Orb of the Darkmoon", "EPIC", 65, "Neck", "Miscellaneous", [["INTELLECT", 8], ["STAMINA", 10]], eq(22)),
    it(13937, "Headmaster's Charge", "RARE", 62, "Two-Hand", "Staff", [["INTELLECT", 20], ["STAMINA", 10], ["SPIRIT", 10]], { weapon: { damage: "81 - 123 Damage", speed: "Speed 3.30", dps: "(30.9 damage per second)" }, spells: ["Use: Gives 20 additional intellect to party members within 30 yards. Lasts 15 min. (15 Min Cooldown)"] }),
    it(228166, "Key to the Kingdom", "EPIC", 74, "Two-Hand", "Staff", [["INTELLECT", 26], ["STAMINA", 18]], Object.assign({ weapon: { damage: "96 - 170 Damage", speed: "Speed 3.20", dps: "(41.6 damage per second)" } }, eq(57))),
    it(18405, "Belt of the Archmage", "EPIC", 62, "Waist", "Cloth", [["INTELLECT", 25], ["STAMINA", 10], ["SPIRIT", 10]], Object.assign({ armor: 70 }, { spells: ["Equip: Improves your chance to get a critical strike with spells by 1%."] })),
    it(11662, "Ban'thok Sash", "RARE", 59, "Waist", "Cloth", [["STAMINA", 10], ["INTELLECT", 6]], eq(13)),
    it(278304, "Prism of Duality", "EPIC", 70, "Trinket", "Miscellaneous", [], eq(28)),
    it(272438, "Weakness Analyzer", "EPIC", 65, "Trinket", "Miscellaneous", [], { spells: ["Use: Increases spell damage by up to 70 for 20 sec. (2 Min Cooldown)"] }),
    it(12930, "Briarwood Reed", "RARE", 63, "Trinket", "Miscellaneous", [], eq(29)),
    it(13968, "Eye of the Beast", "RARE", 63, "Trinket", "Miscellaneous", [], { spells: ["Equip: Improves your chance to get a critical strike with spells by 2%."] }),
  ];
  const DEMO_BIS = [
    ["P1", "Head", 1, 278457, "Starsong Circlet", "Lady Starsong (Hyjal Summit)"], ["PRE", "Head", 1, 22267, "Spellweaver's Turban", "General Drakkisath (Blackrock Spire)"],
    ["PRE", "Head", 2, 226773, "Feralheart Cowl", "Tier 0.5 quest"],
    ["P1", "Neck", 1, 278495, "King's Covenant", "Raid"], ["PRE", "Neck", 1, 19426, "Orb of the Darkmoon", "Darkmoon Faire 1200 tickets"], ["PRE", "Neck", 2, 22403, "Nacreous Shell Necklace", "Cannon Master Willey (Stratholme)"],
    ["P1", "Two-Hand", 1, 228166, "Key to the Kingdom", "Onyxia"], ["PRE", "Two-Hand", 1, 13937, "Headmaster's Charge", "Darkmaster Gandling (Scholomance)"],
    ["PRE", "Waist", 1, 18405, "Belt of the Archmage", "Tailoring"], ["PRE", "Waist", 2, 11662, "Ban'thok Sash", "Ok'thor the Breaker (Blackrock Depths)"],
    ["P1", "Trinket", 1, 278304, "Prism of Duality", "Anara Chillwind (Hyjal Summit)"], ["PRE", "Trinket", 1, 272438, "Weakness Analyzer", "Pix Xizzix (Stranglethorn Vale)"],
    ["PRE", "Trinket", 2, 12930, "Briarwood Reed", "Jed Runewatcher (Blackrock Spire)"], ["PRE", "Trinket", 3, 13968, "Eye of the Beast", "Blackrock Spire quest"],
  ].map(([tier, slot, rank, item_id, name, source], i) => ({ id: i + 1, class: "mage", spec: "arcane", tier, slot, rank, item_id, name, source }));
  const byId = Object.fromEntries(DEMO_ITEMS.map(x => [x.id, x]));
  const wear = (at, id, enchant) => Object.assign({ at }, byId[id], enchant ? { enchants: [{ d: "Enchanted: " + enchant, slot: "PERMANENT" }] } : {});
  const DEMO = {
    roster: [
      { id: "demo-c1", name: "Vyrulow Emberhand", class: "Mage", level: 60, race: "Undead", item_level: 63, is_main: true, member: "Guild Master", mine: true },
      { id: "demo-c2", name: "Holyheals Lightward", class: "Priest", level: 60, race: "Troll", item_level: 61, is_main: true, member: "Holyheals", mine: false },
    ],
    gear: {
      "demo-c1": { id: "demo-c1", name: "Vyrulow Emberhand", level: 60, class: "Mage", race: "Undead", faction: "Horde", guild: "Somebody Pulled", item_level: 63,
        items: [wear("HEAD", 226773, "+8 Spell Damage and Healing"), wear("NECK", 22403), wear("WAIST", 11662), wear("TRINKET_1", 12930), wear("TRINKET_2", 278304), wear("MAIN_HAND", 13937)],
        items_at: new Date().toISOString(), icons: {} },
      "demo-c2": { id: "demo-c2", name: "Holyheals Lightward", level: 60, class: "Priest", race: "Troll", faction: "Horde", items: [], icons: {} },
    },
    items: byId,
    bis: DEMO_BIS,
    enchants: [
      { role: "caster", slot: "Head", name: "Arcanum of Focus", effect: "+8 Spell Damage and Healing", match: "8 (healing and )?spell|spell damage.*8", source: "Dire Maul libram" },
      { role: "caster", slot: "Two-Hand", name: "Enchant Weapon - Spell Power", effect: "+30 Spell Damage", match: "spell (damage|power)", source: "Enchanting" },
    ],
    reports: [{ code: "DEMOrpt0000000001", title: "Hyjal Summit — Tuesday", startTime: Date.now() - 864e5 * 2, endTime: Date.now() - 864e5 * 2 + 9e6, zone: { name: "Hyjal Summit" }, owner: { name: "Guild Master" } }],
    report: { code: "DEMOrpt0000000001", title: "Hyjal Summit — Tuesday", startTime: Date.now() - 864e5 * 2, endTime: Date.now() - 864e5 * 2 + 9e6, zone: { name: "Hyjal Summit" },
      fights: [{ id: 2, name: "Lady Starsong", kill: true, startTime: 600000, endTime: 802000 }, { id: 5, name: "Anara Chillwind", kill: false, startTime: 1500000, endTime: 1640000, fightPercentage: 2340 },
               { id: 6, name: "Anara Chillwind", kill: true, startTime: 1900000, endTime: 2140000 }] },
    fight: (fid) => {
      const t = fid === 5 ? 140000 : fid === 6 ? 240000 : fid === 2 ? 202000 : 582000;
      const P = [["Vyrulow", "Mage", "Mage-Arcane", 0.98], ["Grimtusk", "Warrior", "Warrior-Fury", 0.91], ["Shadowpaw", "Rogue", "Rogue-Combat", 0.86], ["Zul'jin", "Hunter", "Hunter-Marksmanship", 0.8],
                 ["Felbrand", "Warlock", "Warlock-Destruction", 0.77], ["Stormcall", "Shaman", "Shaman-Elemental", 0.6]];
      const H = [["Holyheals", "Priest", "Priest-Holy", 0.9], ["Mossroot", "Druid", "Druid-Restoration", 0.74], ["Tidewater", "Shaman", "Shaman-Restoration", 0.66]];
      const mk = (a, base) => a.map(([name, type, icon, k], i) => ({ id: i + 1, name, type, icon, total: Math.round(base * k * t / 1000), activeTime: t * (0.9 + k / 10) }));
      return { fight: fid, dmg: { totalTime: t, entries: mk(P, 760) }, heal: { totalTime: t, entries: mk(H, 520) },
        deaths: { entries: fid === 5 ? [{ name: "Grimtusk", type: "Warrior", timestamp: 1630000, killingBlow: "Frozen Core", ability: "Frozen Core" }] : [] },
        dps: fid ? [{ roles: { dps: { characters: P.map(([n, , , k]) => ({ name: n, rankPercent: Math.round(k * 100 - 2) })) } } }] : null,
        hps: fid ? [{ roles: { healers: { characters: H.map(([n, , , k]) => ({ name: n, rankPercent: Math.round(k * 100) })) } } }] : null };
    },
  };

  g.SP_PARSES = { SPECS, ROLE, RELIC_CLASSES, SLOTS, ENCHANTABLE, STAT, KEY_STATS, QCOLOR, WCL_QUALITY, parseColor, DEMO };
})(window);
