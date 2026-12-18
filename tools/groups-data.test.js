// Group Finder data checks: node --test tools/groups-data.test.js
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

// load the browser scripts the page loads, in the same order, into one fake window
const g = {};
for (const f of ["js/parses-data.js", "js/groups-data.js"])
  vm.runInNewContext(fs.readFileSync(path.join(__dirname, "..", f), "utf8"), { window: g, globalThis: g });
const G = g.SP_GROUPS;

test("a spec's default Role is Tank, Healer or DPS", () => {
  assert.equal(G.defaultRole("Warrior", "protection"), "Tank");
  assert.equal(G.defaultRole("Paladin", "holy"), "Healer");
  assert.equal(G.defaultRole("Priest", "shadow"), "DPS");
  assert.equal(G.defaultRole("Hunter", "survival"), "DPS");
  assert.equal(G.defaultRole("Druid", "feral"), "DPS");
});

test("the catalog has all 35 dungeon entries, each wing on its own, with unique keys", () => {
  assert.equal(G.DUNGEONS.length, 35);
  const keys = [...G.DUNGEONS, ...G.OTHER].map(a => a.key);
  assert.equal(new Set(keys).size, keys.length);
  assert.ok(keys.every(k => /^[a-z0-9-]{2,30}$/.test(k)), "keys fit the database's key format");
  assert.equal(G.activityLabel("sm-cathedral"), "Scarlet Monastery: Cathedral");
  assert.equal(G.activityLabel("strat-service"), "Stratholme: Service Gate");
  assert.equal(G.activityLabel("shapers"), "The Shaper's Terrace");
});

test("other activities include the Reals farm and In Demand; Other shows the Leader's title", () => {
  assert.equal(G.activityLabel("reals"), "Tarnished Undermine Reals farm");
  assert.equal(G.activityLabel("in-demand"), "In Demand weekly");
  assert.equal(G.activityLabel("other", "Onyxia attunement"), "Onyxia attunement");
  assert.equal(G.activityLabel("other", ""), "Other");
  assert.equal(G.activityLabel("gone-key"), "gone-key", "an unknown key still shows something");
});
