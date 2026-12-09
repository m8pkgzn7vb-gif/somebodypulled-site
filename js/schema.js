/* =========================================================
   Somebody Pulled — content schema, defaults, permissions.
   Shared by the public site (index.html) and the admin (admin.html).
   Each top-level key is one editable section, stored as one row
   in the `site_content` table.
   ========================================================= */
(function (g) {
  "use strict";

  const DAYS = [
    ["0", "Sunday"], ["1", "Monday"], ["2", "Tuesday"], ["3", "Wednesday"],
    ["4", "Thursday"], ["5", "Friday"], ["6", "Saturday"],
  ];
  const CLASSES = ["Warrior", "Paladin", "Hunter", "Rogue", "Priest", "Shaman", "Mage", "Warlock", "Druid"];

  /* ---------- default content (what the site shows before anything is edited) ---------- */
  const DEFAULTS = {
    general: {
      guildName: "Somebody Pulled",
      faction: "Horde",
      realm: "Ruleset: PvP · Horde",
      focus: "Raiding · Dungeons · Community",
      tagline: "A Horde guild on WoW Forever — we pull first and ask questions later.",
      discordUrl: "",
      footerNote: "Fan site. World of Warcraft is a trademark of Blizzard Entertainment.",
    },
    welcome: {
      heading: "Welcome to the Guild",
      whoTitle: "A guild that shows up",
      whoText: "[Short intro: who the guild is, how long you've been around, the vibe in two sentences.]",
      whatTitle: "Raids, runs and reckless pulls",
      whatText: "[What the guild does week to week: raid nights, dungeon groups, leveling help, attunement runs.]",
      whereTitle: "Find us on Discord",
      whereText: "[Where the community lives: Discord, the stream, in-game channel.]",
      newsHeading: "Latest from the Guild",
      news: [
        { date: "Dec 9", title: "Onyxia's Lair opens", body: "[Post about the guild's plan for Onyxia: attunement status, first raid night, who's coming.]" },
        { date: "[Date]", title: "[News headline]", body: "[Short guild update goes here.]" },
      ],
    },
    raids: {
      heading: "Raid Information",
      subtitle: "Server time · invites go out 15 minutes before pull",
      timezone: "America/Chicago",
      nights: [
        { day: "2", name: "Onyxia's Lair", time: "19:30", length: "2 hrs", note: "[Placeholder: main raid night]" },
        { day: "4", name: "Molten Core", time: "19:30", length: "3 hrs", note: "[Placeholder: progression night]" },
        { day: "0", name: "Alt / Catch-up", time: "18:00", length: "2 hrs", note: "[Placeholder: optional night]" },
      ],
      progress: [
        { raid: "Onyxia's Lair", killed: 0, total: 1 },
        { raid: "Molten Core", killed: 0, total: 10 },
        { raid: "Blackwing Lair", killed: 0, total: 8 },
      ],
      rulesTitle: "Before You Zone In",
      rules: [
        { text: "Attuned and on time — be in Discord voice at invite time." },
        { text: "Bring your own consumables: flasks/elixirs, food buffs, potions." },
        { text: "Repaired, enchanted and know the fights (or say you don't — we'll explain)." },
        { text: "[Loot system: e.g. Loot Council / SR / DKP — to be decided]" },
        { text: "Nobody pulls until the raid leader says so. Somebody always does anyway." },
      ],
    },
    join: {
      heading: "How to Join",
      subtitle: "Three steps from stranger to guildie",
      step1Title: "Join the Discord",
      step1Text: "[Discord invite link and which channel to post in.]",
      step2Title: "Send an Application",
      step2Text: "Fill out the short form below or message an officer in game.",
      step3Title: "Trial Run",
      step3Text: "[Run a dungeon or trial raid with us — what new members can expect.]",
      recruitment: CLASSES.map(c => ({ cls: c, status: "open" })),
      formOpen: true,
      formNote: "An officer will reach out on Discord within a few days.",
    },
    about: {
      heading: "Who We Are",
      subtitle: "The people behind the pulls",
      storyTitle: "How it started",
      story: "[The origin of Somebody Pulled — how the guild got its name, when it was founded, how many members today.]",
      values: [
        { text: "Have fun first — wipes are content." },
        { text: "Help each other level, gear and get attuned." },
        { text: "Respect everyone's time on raid night." },
      ],
      officersHeading: "Officers",
      officers: [
        { name: "[Guild Master]", role: "Guild Master", cls: "Mage" },
        { name: "[Officer]", role: "Raid Leader", cls: "[Class]" },
        { name: "[Officer]", role: "Class Lead", cls: "[Class]" },
      ],
      communityText: "[Twitch / YouTube links: guild streams, raid VODs, clips of the worst pulls.]",
    },
    accomplishments: {
      heading: "Our Accomplishments",
      subtitle: "Kills, firsts and legendary blunders",
      items: [
        { date: "[Date]", title: "Guild founded", cat: "Community", text: "[The day Somebody Pulled was created.]", upcoming: false },
        { date: "Dec 2026", title: "Onyxia attunements underway", cat: "Raids", text: "[Members working through Blood and Thunder → Warlord's Command → UBRS.]", upcoming: false },
        { date: "Coming soon", title: "First Onyxia kill", cat: "Raids", text: "Onyxia's Lair opens December 9. Our first kill goes here.", upcoming: true },
      ],
    },
    stream: {
      enabled: true,
      heading: "Live from the Guild",
      subtitle: "Catch raids, dungeon runs and the occasional catastrophic pull",
      channelUrl: "https://www.twitch.tv/realwtfrichard",
      streamerName: "realwtfrichard",
      title: "Dungeon grind on the road to Onyxia · <Somebody Pulled>",
      showChat: true,
      autoplay: true,
      startMuted: true,
      chatDark: true,
      showFollow: true,
      featuredVideo: "",
      youtubeUrl: "",
      extraDomains: "somebodypulled.gg, www.somebodypulled.gg",
    },
    roster: {
      heading: "Roster",
      subtitle: "Who's who in the guild — and who's in which raid",
      guildRanks: [{ name: "Guild Master" }, { name: "Officer" }, { name: "Raider" }, { name: "Member" }, { name: "Initiate" }, { name: "Alt" }],
      members: [],
      teams: [
        { id: "t1", name: "Team 1", size: 10, note: "", slots: [] },
        { id: "t2", name: "Team 2", size: 10, note: "", slots: [] },
        { id: "t3", name: "Team 3", size: 10, note: "", slots: [] },
        { id: "t4", name: "Team 4", size: 10, note: "", slots: [] },
        { id: "r20", name: "20-Man Roster", size: 20, note: "", slots: [] },
        { id: "r40", name: "40-Man Roster", size: 40, note: "", slots: [] },
      ],
    },
    auth: {
      allowSignup: true,
      discordLogin: false,
      twitchLogin: false,
      googleLogin: false,
      appleLogin: false,
      wowRegion: "us",
      wowGuild: "Somebody Pulled",
      wowRequireGuild: true,
      liveMapPublic: false,
      liveMapHideNames: false,
      signupNote: "Officers & admins: an email account (with a password) is required for officer ranks.",
    },
  };

  /* ---------- editable form schema (drives the admin Edit tabs) ---------- */
  const T = (key, label, extra) => Object.assign({ key, label, type: "text" }, extra || {});
  const TA = (key, label, extra) => Object.assign({ key, label, type: "textarea" }, extra || {});

  const SECTIONS = [
    { id: "general", label: "General", perm: "content.general", icon: "◆",
      help: "Guild name, header chips, tagline and the Discord invite used across the site.",
      fields: [
        T("guildName", "Guild name"), T("faction", "Faction (used in the footer)"), T("realm", "Ruleset chip", { placeholder: "Ruleset: PvP · Horde" }),
        T("focus", "Focus chip"), TA("tagline", "Tagline under the crest"),
        T("discordUrl", "Discord invite link", { type: "url", placeholder: "https://discord.gg/…" }),
        T("footerNote", "Footer note"),
      ] },
    { id: "welcome", label: "Welcome to the Guild", perm: "content.welcome", icon: "⚔",
      fields: [
        T("heading", "Section heading"),
        T("whoTitle", "Card 1 title"), TA("whoText", "Card 1 text"),
        T("whatTitle", "Card 2 title"), TA("whatText", "Card 2 text"),
        T("whereTitle", "Card 3 title"), TA("whereText", "Card 3 text"),
        T("newsHeading", "News heading"),
        { key: "news", label: "News posts", type: "list", itemLabel: "post", addTop: true,
          fields: [T("date", "Date", { w: 1 }), T("title", "Headline", { w: 3 }), TA("body", "Post")] },
      ] },
    { id: "raids", label: "Raid Information", perm: "content.raids", icon: "☠",
      fields: [
        T("heading", "Section heading"), T("subtitle", "Subtitle"),
        T("timezone", "Raid timezone", { type: "select", options: [
          ["America/Chicago", "Central (Chicago)"], ["America/New_York", "Eastern (New York)"],
          ["America/Denver", "Mountain (Denver)"], ["America/Los_Angeles", "Pacific (Los Angeles)"],
          ["Europe/London", "UK (London)"], ["Europe/Paris", "Central Europe (Paris)"], ["UTC", "UTC"]] }),
        { key: "nights", label: "Raid nights (drive the countdown)", type: "list", itemLabel: "raid night",
          fields: [T("day", "Day", { type: "select", options: DAYS, w: 1 }), T("time", "Start time", { type: "time", w: 1 }),
                   T("length", "Length", { w: 1 }), T("name", "Raid", { w: 2 }), T("note", "Note", { w: 3 })] },
        { key: "progress", label: "Progression bars", type: "list", itemLabel: "raid",
          fields: [T("raid", "Raid", { w: 3 }), T("killed", "Bosses killed", { type: "number", w: 1 }), T("total", "Total bosses", { type: "number", w: 1 })] },
        T("rulesTitle", "Expectations card title"),
        { key: "rules", label: "Expectations", type: "list", itemLabel: "rule", fields: [T("text", "Rule")] },
      ] },
    { id: "join", label: "How to Join", perm: "content.join", icon: "✚",
      fields: [
        T("heading", "Section heading"), T("subtitle", "Subtitle"),
        T("step1Title", "Step 1 title"), TA("step1Text", "Step 1 text"),
        T("step2Title", "Step 2 title"), TA("step2Text", "Step 2 text"),
        T("step3Title", "Step 3 title"), TA("step3Text", "Step 3 text"),
        { key: "recruitment", label: "Recruitment by class", type: "list", itemLabel: "class",
          fields: [T("cls", "Class", { w: 2 }), T("status", "Status", { type: "select", w: 1,
            options: [["open", "Open"], ["low", "Low"], ["closed", "Closed"]] })] },
        T("formOpen", "Application form open", { type: "bool" }),
        T("formNote", "Note under the form"),
      ] },
    { id: "about", label: "Who We Are", perm: "content.about", icon: "♜",
      fields: [
        T("heading", "Section heading"), T("subtitle", "Subtitle"),
        T("storyTitle", "Story title"), TA("story", "Our story", { rows: 6 }),
        { key: "values", label: "Guild values", type: "list", itemLabel: "value", fields: [T("text", "Value")] },
        T("officersHeading", "Officers heading"),
        { key: "officers", label: "Officer cards", type: "list", itemLabel: "officer",
          fields: [T("name", "Character", { w: 2 }), T("role", "Title", { w: 2 }), T("cls", "Class", { w: 1 })] },
        TA("communityText", "Community / stream card text"),
      ] },
    { id: "accomplishments", label: "Our Accomplishments", perm: "content.accomplishments", icon: "♛",
      fields: [
        T("heading", "Section heading"), T("subtitle", "Subtitle"),
        { key: "items", label: "Timeline entries", type: "list", itemLabel: "entry", addTop: true,
          fields: [T("date", "Date", { w: 1 }), T("title", "Title", { w: 2 }),
                   T("cat", "Category", { w: 1, placeholder: "Raids / Dungeons / Community" }),
                   T("upcoming", "Upcoming", { type: "bool", w: 1 }), TA("text", "Description")] },
      ] },
  ];

  /* ---------- permissions ---------- */
  const PERMS = [
    { id: "content.general", group: "Edit website", label: "General info (name, chips, tagline, Discord link)" },
    { id: "content.welcome", group: "Edit website", label: "Welcome page & news posts" },
    { id: "content.raids", group: "Edit website", label: "Raid information, schedule & progression" },
    { id: "content.join", group: "Edit website", label: "How to Join & recruitment" },
    { id: "content.about", group: "Edit website", label: "Who We Are & officer cards" },
    { id: "content.accomplishments", group: "Edit website", label: "Accomplishments timeline" },
    { id: "content.roster", group: "Edit website", label: "Guild roster & raid teams" },
    { id: "stream.manage", group: "Stream", label: "Twitch stream settings" },
    { id: "applications.view", group: "Applications", label: "View & manage applications" },
    { id: "users.manage", group: "Administration", label: "Manage accounts (assign ranks, disable)" },
    { id: "roles.manage", group: "Administration", label: "Create & edit ranks and their permissions" },
    { id: "settings.manage", group: "Administration", label: "Site settings (sign-in options, Discord webhook)" },
  ];
  const CONTENT_PERMS = PERMS.filter(p => p.id.startsWith("content.")).map(p => p.id);

  const DEFAULT_ROLES = [
    { name: "Super Admin", rank: 100, is_super: true, is_default: false, permissions: PERMS.map(p => p.id) },
    { name: "Officer", rank: 50, is_super: false, is_default: false,
      permissions: CONTENT_PERMS.concat(["stream.manage", "applications.view"]) },
    { name: "Raid Leader", rank: 40, is_super: false, is_default: false,
      permissions: ["content.raids", "content.accomplishments", "content.roster", "applications.view"] },
    { name: "Recruiter", rank: 30, is_super: false, is_default: false,
      permissions: ["content.join", "applications.view"] },
    { name: "Member", rank: 10, is_super: false, is_default: true, permissions: [] },
  ];

  function permForKey(key) {
    if (key === "stream") return "stream.manage";
    if (key === "auth") return "settings.manage";
    return "content." + key;
  }

  /* deep-merge saved content over defaults so new fields always exist */
  function merge(def, saved) {
    if (Array.isArray(def)) return Array.isArray(saved) ? saved : def;
    if (def && typeof def === "object") {
      const out = {};
      for (const k of Object.keys(def)) out[k] = merge(def[k], saved ? saved[k] : undefined);
      return out;
    }
    return saved === undefined || saved === null ? def : saved;
  }

  /* "https://www.twitch.tv/SomeName/videos" -> "somename" */
  function parseTwitchChannel(input) {
    if (!input) return "";
    let s = String(input).trim();
    const m = s.match(/twitch\.tv\/([A-Za-z0-9_]{3,25})/i);
    if (m) s = m[1];
    s = s.replace(/^@/, "");
    return /^[A-Za-z0-9_]{3,25}$/.test(s) ? s.toLowerCase() : "";
  }
  function parseVideoId(input) {
    if (!input) return "";
    const m = String(input).match(/videos\/(\d+)/) || String(input).match(/^v?(\d{5,})$/);
    return m ? m[1] : "";
  }

  /* ---------- classes: WoW class colors + original emblem glyphs ---------- */
  const CLASS_INFO = {
    Warrior: { color: "#C69B6D", icon: '<path d="M5 5l10 10M19 5L9 15M13.5 17.5l4-4M10.5 17.5l-4-4M16 16l3.5 3.5M8 16l-3.5 3.5" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>' },
    Paladin: { color: "#F48CBA", icon: '<rect x="5" y="3.5" width="14" height="6" rx="1.2" fill="currentColor"/><path d="M12 9.5V21" stroke="currentColor" stroke-width="2.4" stroke-linecap="round"/>' },
    Hunter:  { color: "#AAD372", icon: '<path d="M7 3c9 4 9 14 0 18M7 3v18" fill="none" stroke="currentColor" stroke-width="1.8"/><path d="M3.5 12H20M17 9l3 3-3 3" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/>' },
    Rogue:   { color: "#FFF468", icon: '<path d="M12 2l2.4 11H9.6z" fill="currentColor"/><path d="M7 13.5h10M12 13.5v5" stroke="currentColor" stroke-width="2" stroke-linecap="round"/><circle cx="12" cy="20.3" r="1.6" fill="currentColor"/>' },
    Priest:  { color: "#FFFFFF", icon: '<circle cx="12" cy="12" r="4" fill="currentColor"/><path d="M12 2.5v3M12 18.5v3M2.5 12h3M18.5 12h3M5.3 5.3l2.1 2.1M16.6 16.6l2.1 2.1M5.3 18.7l2.1-2.1M16.6 7.4l2.1-2.1" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/>' },
    Shaman:  { color: "#0070DD", icon: '<path d="M13.5 2L5 13.2h6L9 22l10-12.6h-6.2z" fill="currentColor"/>' },
    Mage:    { color: "#3FC7EB", icon: '<path d="M12 2l2 8 8 2-8 2-2 8-2-8-8-2 8-2z" fill="currentColor"/><circle cx="12" cy="12" r="1.6" fill="#120403"/>' },
    Warlock: { color: "#8788EE", icon: '<path d="M5 3.5c.3 4.2 1.9 6 4.4 6.3M19 3.5c-.3 4.2-1.9 6-4.4 6.3" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/><path d="M6.5 14a5.5 5.5 0 0 1 11 0v2.6h-2.2V20H8.7v-3.4H6.5z" fill="currentColor"/><circle cx="10" cy="14.2" r="1.3" fill="#120403"/><circle cx="14" cy="14.2" r="1.3" fill="#120403"/>' },
    Druid:   { color: "#FF7C0A", icon: '<ellipse cx="12" cy="15.5" rx="4.4" ry="3.8" fill="currentColor"/><circle cx="6.6" cy="10" r="2" fill="currentColor"/><circle cx="10.2" cy="6.6" r="2" fill="currentColor"/><circle cx="13.8" cy="6.6" r="2" fill="currentColor"/><circle cx="17.4" cy="10" r="2" fill="currentColor"/>' },
  };
  const ROLE_INFO = {
    Tank:   { color: "#8fb3d9", icon: '<path d="M12 3l7 3v5c0 5-3.5 8.5-7 10-3.5-1.5-7-5-7-10V6z" fill="currentColor"/>' },
    Healer: { color: "#9fe08f", icon: '<path d="M10 4h4v6h6v4h-6v6h-4v-6H4v-4h6z" fill="currentColor"/>' },
    DPS:    { color: "#f08a7a", icon: '<path d="M20 4L9.5 14.5M6.5 11.5l6 6M7.5 16.5L4 20" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"/>' },
  };
  const ROLES = Object.keys(ROLE_INFO);
  function emblem(cls, size) {
    const c = CLASS_INFO[cls];
    const s = size || 22;
    if (!c) return `<svg class="emb" width="${s}" height="${s}" viewBox="0 0 24 24" aria-hidden="true"><circle cx="12" cy="12" r="11" fill="#2a120d" stroke="#6e4115"/><text x="12" y="16" text-anchor="middle" font-size="11" fill="#b39a7c">?</text></svg>`;
    return `<svg class="emb" width="${s}" height="${s}" viewBox="0 0 24 24" aria-label="${cls}" role="img" style="color:${c.color}"><circle cx="12" cy="12" r="11.5" fill="#140504" stroke="${c.color}" stroke-opacity=".7"/><g transform="translate(3.6 3.6) scale(.7)">${c.icon}</g></svg>`;
  }
  function roleIcon(role, size) {
    const r = ROLE_INFO[role]; if (!r) return "";
    const s = size || 16;
    return `<svg class="role-ic" width="${s}" height="${s}" viewBox="0 0 24 24" aria-label="${role}" role="img" style="color:${r.color}">${r.icon}</svg>`;
  }
  const classColor = cls => (CLASS_INFO[cls] || { color: "#b39a7c" }).color;

  g.SP = { DAYS, CLASSES, CLASS_INFO, ROLE_INFO, ROLES, emblem, roleIcon, classColor, DEFAULTS, SECTIONS, PERMS, DEFAULT_ROLES, permForKey, merge, parseTwitchChannel, parseVideoId };
})(window);
