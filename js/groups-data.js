/* Somebody Pulled — fixed data for the Group Finder page: what a Group can be formed to do,
   and each spec's default Role. Needs js/parses-data.js (class → specs → role) loaded first. */
(function (g) {
  "use strict";
  const P = g.SP_PARSES;

  // parses-data roles (melee/caster/hunter/tank/healer) → the site's three Roles
  const defaultRole = (cls, spec) => {
    const r = P.ROLE[String(cls).toLowerCase() + ":" + spec];
    return r === "tank" ? "Tank" : r === "healer" ? "Healer" : "DPS";
  };

  /* Every dungeon in the in-game Group Finder, each wing on its own. Keys are stored in the
     database, so never rename one. Levels: Blizzard's for the nine Forever dungeons (new: true),
     wowforeverguides.com's for the rest; shown for information only.
     shortcut: hand-copied from guide sites (Dec 2026); add new dungeons when a patch brings them. */
  const d = (key, name, levels, isNew) => ({ key, name, levels, isNew: !!isNew });
  const DUNGEONS = [
    d("rfc", "Ragefire Chasm", "13–18"), d("thanes", "Hall of Thanes", "13–18", 1), d("lordaeron", "Ruins of Lordaeron", "15–20", 1),
    d("wc", "Wailing Caverns", "15–24"), d("dm", "The Deadmines", "17–26"), d("sfk", "Shadowfang Keep", "20–30"),
    d("bfd", "Blackfathom Deeps", "24–32"), d("stocks", "The Stockade", "24–32"), d("excavation", "Excavation Site: Wetlands", "26–31", 1),
    d("dalaran", "City of Dalaran", "28–33", 1), d("gnomer", "Gnomeregan", "29–38"), d("rfk", "Razorfen Kraul", "29–38"),
    d("sm-graveyard", "Scarlet Monastery: Graveyard", "30–38"), d("sm-library", "Scarlet Monastery: Library", "33–41"),
    d("drowned", "The Drowned City", "35–40", 1), d("sm-armory", "Scarlet Monastery: Armory", "36–44"),
    d("rfd", "Razorfen Downs", "37–46"), d("sm-cathedral", "Scarlet Monastery: Cathedral", "38–46"),
    d("kroldok", "Krol'dok Stronghold", "40–45", 1), d("ulda", "Uldaman", "41–51"), d("zf", "Zul'Farrak", "44–54"),
    d("mara", "Maraudon", "46–55"), d("alcaz", "Alcaz Prison", "48–53", 1), d("st", "Sunken Temple", "50–60"),
    d("brd", "Blackrock Depths", "52–60"), d("dm-east", "Dire Maul: East", "54–60"), d("lbrs", "Blackrock Spire: Lower", "55–60"),
    d("blackmaw", "Blackmaw Hold", "55–60", 1), d("dm-west", "Dire Maul: West", "56–60"), d("dm-north", "Dire Maul: North", "56–60"),
    d("scholo", "Scholomance", "58–60"), d("shapers", "The Shaper's Terrace", "58–60", 1), d("strat-main", "Stratholme: Main Gate", "58–60"),
    d("strat-service", "Stratholme: Service Gate", "58–60"), d("ubrs", "Blackrock Spire: Upper", "59–60"),
  ];
  const OTHER = [
    { key: "reals", name: "Tarnished Undermine Reals farm", hint: "Daily boss kills for Reals" },
    { key: "in-demand", name: "In Demand weekly", hint: "Say which version is up this week in the note" },
    { key: "gold", name: "Gold farming" },
    { key: "questing", name: "Questing" },
    { key: "other", name: "Other", hint: "Type what the group is for" },
  ];
  const BY_KEY = new Map([...DUNGEONS, ...OTHER].map(a => [a.key, a]));
  const activity = key => BY_KEY.get(key) || null;
  // "Other" shows the Leader's own title; an unknown (retired) key still shows the key
  const activityLabel = (key, title) => key === "other" ? (title || "Other") : (BY_KEY.get(key) || { name: key }).name;

  g.SP_GROUPS = { DUNGEONS, OTHER, activity, activityLabel, defaultRole };
})(window);
