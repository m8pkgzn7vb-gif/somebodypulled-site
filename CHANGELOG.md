# Changelog

Every change to [somebodypulled.gg](https://somebodypulled.gg), newest first. Times are Central (CST).

**Keep this up to date:** every commit or merged pull request that changes the site adds a line at the top of
today's section: time · area · what changed · commit. Database changes also say whether `supabase/schema.sql`
needs to be re-run in Supabase.

## 2026-12-18

| Time | Area | Change | Commit |
| --- | --- | --- | --- |
| 5:00 PM | All pages | One site header on every page (home, Parses, Group Finder, Live raid, Raid Logger, Privacy, Site Rules, Member Login / My Account), so the guild tabs no longer disappear on the members' pages. Members also get a **Members Only** menu (Group Finder, Raid reports, Gear & upgrades, Raid Logs, Live raid map, Raid Logger); Visitors don't see it. Signed in, the account button is a **My Account** menu with Sign out. The bar remembers who you are, so the menu is there straight away instead of popping in, and it folds into ☰ once a screen is too narrow for it. Parses' "Raid Logger" tab is now **Raid Logs**; the live map's status and Names switch moved onto the map. No database change. | — |
| 4:43 PM | All pages | Link previews: pasting a site link into Discord, Facebook, X and similar now shows a large banner (crest, guild name, tagline) with each page's own title and description, and a red stripe on Discord embeds. Adds images/og-banner.jpg. No database change. | — |
| 3:45 PM | Home | New bordered shout-out at the top of the homepage: "Congrats to everyone on the first Mount Hyjal clear Thursday 12/17/2026!" with the raid team's screenshot (click to open it full size). No database change. | — |
| 3:30 PM | Parses | Upgrade comparisons now measure the equipped item and the upgrade from the same item data, so spell damage is no longer counted twice and hit/crit percentages like "1.0%" are read correctly. No database change. | — |
| 3:24 PM | Parses, Raid Logger | Item details and icons now load. Blizzard's API has no WoW Forever item data yet (every item lookup answered "not found"), so the gear window's upgrade items showed only minus numbers and no icons, and loot looked up by ID had no details. Items now fall back to Wowhead's public tooltip data (name, quality, item level, stats, Equip lines, weapon damage, icon). **Re-run `supabase/schema.sql` in Supabase.** | — |

## 2026-12-17

| Time | Area | Change | Commit |
| --- | --- | --- | --- |
| 7:27 PM | Group Finder | New members-only **Group Finder** page (groups.html, plus a "Group Finder" tab in the top menu and My Account menu for approved members): a board for finding a group of up to five. Members save characters (name, class, spec, role; Linked Characters fill in with one click), post a group for any of the 35 dungeons in the in-game list (each wing on its own, level ranges shown) or for a Reals farm, the In Demand weekly, gold farming, questing or "Other", either at a set time or as an open invitation. Others join instantly; the leader can edit, remove players or close it, and leadership passes on when the leader leaves. One group per member at a time. A group closes itself after an hour with no changes while its leader is away from the site (real clicks and keys count, an idle open tab doesn't). Updates live, and the page also works in demo mode with made-up guildmates. Words used are defined in the new GLOSSARY.md. Build stamps are now the same on Windows and Mac. **Re-run `supabase/schema.sql` in Supabase.** | — |

## 2026-12-13

| Time | Area | Change | Commit |
| --- | --- | --- | --- |
| 2:51 PM | Parses | New members-only **Parses** page (parses.html, plus a "Parses" tab in the top menu that only shows for approved members). Raid reports from Warcraft Logs with damage, healing, deaths and parse percentiles per boss; an in-game style character window for every linked character, with WoW tooltips on hover, an upgrade path per slot (next upgrade → BiS, with + / − stat differences), enchant checks, Wowhead links and an upgrade checklist; and the Raid Logger's pulls and loot. BiS lists for 26 specs (from Wowhead's WoW Forever guides) are seeded and raid officers can edit them on the page. Admin → Settings gets a Warcraft Logs section (guild page + API keys). **Re-run `supabase/schema.sql` in Supabase.** | — |

## 2026-12-09

| Time | Area | Change | Commit |
| --- | --- | --- | --- |
| 12:27 AM | Raids | Live raid map works inside dungeons and raids: WoW Forever logs map 0 there, which the Raid Logger was throwing away. Positions inside an instance now go on a map keyed by the instance (e.g. Blackrock Spire = 900229), and the live map names it after the zone. Found with a real LBRS log. No database re-run needed. | — |

## 2026-12-08

| Time | Area | Change | Commit |
| --- | --- | --- | --- |
| 11:31 PM | Raids | Raid Logger works when WoW is installed in Program Files: a copy-and-paste PowerShell script (tools/wow-log-mirror.ps1, nothing to download or install) mirrors new combat and chat log lines into "SP Raid Logs" in the user folder, which Chrome allows. Replaces the folder-link tip, which Chrome sees through. No database re-run needed. | 7ec3baf |
| 11:00 PM | Raids | Raid Logger explains Chrome's "contains system files" block (WoW installed under Program Files) with two fixes: a folder link in Documents, or moving WoW out of Program Files. No database re-run needed. | 110a9ed |
| 10:55 PM | Raids | **Download Raid Logger** button on Raid nights: the logger installs from Chrome or Edge as an app (own window, desktop/taskbar icon, updates itself; no .exe). Setup steps listed on the page. No database re-run needed. | 4f365bb |
| 10:48 PM | Fix | Open pages now notice when a newer version of the site is live (checked every 5 minutes and when you come back to the tab) and show a Reload button, so members don't keep running an old version after updates. No database re-run needed. | b99657f |
| 10:43 PM | Raids | Live raid map, first version: **Raid Logger** page (logger.html) reads the WoW combat + chat logs in Chrome/Edge and sends raiders, bosses and loot; any raider pairs it to their account with a logger ID + rotating code under **Raid nights → Add a logger** (12-hour, push-only, revocable; several loggers back each other up). **Live map** (live.html) shows raiders in class colours and bosses with health on a yard grid, the current pull, and a loot board with the top drop (item level, quality, vendor value from Blizzard's API). Members-only, with Settings switches to make it public and hide names. Raid nights are deleted after 30 days unless an officer archives them. A "Live raid" pill appears on the home page during raids. Calibrated map backgrounds come next (js/raidmaps.js). **Database re-run needed** (done). | 572831e |
| 10:06 PM | Members | WoW Forever characters: members link characters by first name and surname under My Account; level, race, class, guild, ruleset, item level and portrait come from Blizzard's WoW Forever API (looked up by the database, refreshed daily or on demand). Only characters in the guild can be linked (switchable in Settings), and each character belongs to one account. Members can set a main character and use its portrait as their site picture; main characters show on the Accounts page. Super Admin adds the Blizzard API keys in Settings. **Database re-run needed** (done). | fc68211 |
| 9:54 PM | Login | Faster re-login: Discord skips its Authorize screen for members who already approved the site; the login page remembers how this browser last signed in (fills in the username or email and marks the "Last used" button, never the password); "Forget this computer" clears it. Added a Site Rules page and Privacy/Rules links on the login box; privacy page explains the Supabase sign-in address. No database re-run needed. | a531c4e |
| 9:27 PM | Docs | Added this changelog; added CLAUDE.md with the build and changelog rules | — |
| 9:18 PM | Security | Merged PR #1 with follow-ups: Google and Apple sign-ups obey the switches, IP hashes use a server-only secret, one username is capped at 30 wrong tries an hour across all IPs. **Database re-run done.** | a5040c5 |
| 8:59 PM | Security | PR #1 by vyrulow: 3 applications per IP an hour, per-IP sign-in lockouts, sign-up switches enforced by the database, raid teams capped at 40 slots, Super Admin email kept on re-runs | 9466042 |
| 8:57 PM | Login | Google, Apple and Twitch row under the login box; one Linked accounts panel in My Account; sign-in badges on the Accounts page. **Database re-run done.** | 8c86f49 |
| 8:51 PM | Design | Animated crest (entrance, float, mouse tilt, firelight, gold light sweep) with turning rays, drifting smoke and rising embers; off for reduced-motion devices | 95d6947 |
| 8:42 PM | Login | Sign in or join with Twitch; link it from My Account; Twitch channel shown on member profiles. **Database re-run done.** | b062345 |
| 8:32 PM | Login | Sign-in saved in the browser and shared across tabs; kept 60 days by default; offline notice; privacy page updated | 1d085e5 |
| 8:06 PM | Admin | Settings wording | 43b6ce0 |
| 7:46 PM | Login | Join with Discord makes a Member account; officer and admin ranks need an email account with a password. **Database re-run done.** | 8cf22f7 |
| 7:40 PM | Fix | CSS and JS links carry a version stamp so browsers never mix old and new files | 0a48dea |
| 7:39 PM | Login | Remember this computer for 60 days | 6202edf |
| 7:36 PM | Wording | Member Login wording on the roster link and stream note | 245367c |
| 7:35 PM | Wording | Officer Login renamed Member Login | 380b91c |
| 7:31 PM | Login | Sign in with Discord; link or unlink it in My Account; Discord name and avatar shown | bcf91d1 |
| 7:27 PM | Login | Sign in with a username; backup authenticator apps for two-factor | 8b5d2d9 |
| 7:12 PM | Security | Secure-only loading restored once HTTPS was enforced | 070d169 |
| 6:56 PM | Fix | Site loaded white and unstyled before the HTTPS certificate existed; secure-only loading paused | 5946d46 |
| 6:55 PM | Stream | Twitch channel realwtfrichard connected to the stream embed | 3115271 |
| 6:54 PM | Security | Hardening: content security policy, self-hosted Supabase library, two-factor login, application spam limits, anti-framing, privacy page | 8889ede |
| 6:10 PM | Roster | Roster tab: guild roster, raid teams (4 × 10, 20 and 40) and a drag-and-drop raid builder with class colours | 6303468 |
| 5:59 PM | Content | Discord button hidden until an invite link is set | a46b0a9 |
| 5:58 PM | Backend | Connected to Supabase; database access rules added | 76b5394 |
| 5:52 PM | Admin | Officer console: logins, ranks and permissions, every content box editable, Twitch settings | 07f2dd6 |
| 3:28 PM | Launch | Site launched: Welcome, Raid Information, How to Join, Who We Are and Our Accomplishments tabs | 58e0e69 |
