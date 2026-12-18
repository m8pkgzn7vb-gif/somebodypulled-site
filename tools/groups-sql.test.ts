// Runs the Group Finder section of supabase/schema.sql in PGlite (Postgres in WebAssembly) with stub
// Supabase pieces (auth.uid, profiles, roles, is_member). Keeps the site itself free of npm:
//   copy this file to an empty folder, run `bun add @electric-sql/pglite` there, then
//   SCHEMA=<repo>/supabase/schema.sql bun test groups-sql.test.ts
import { PGlite } from "@electric-sql/pglite";
import { test, expect, beforeAll } from "bun:test";
import { readFileSync } from "node:fs";

const schemaPath = process.env.SCHEMA!;
const sql = readFileSync(schemaPath, "utf8").replace(/\r\n/g, "\n");
const section = sql.slice(sql.indexOf("-- Group Finder (members only)"), sql.indexOf("-- >>> BIS SEED"));

const db = new PGlite();
const U = (n: number) => `00000000-0000-0000-0000-00000000000${n}`;
const as = (n: number) => db.exec(`select set_config('app.uid', '${U(n)}', false)`);
const q = async (s: string, p: any[] = []) => (await db.query<any>(s, p)).rows;
const err = async (s: string, p: any[] = []) => { try { await db.query(s, p); return ""; } catch (e: any) { return e.message as string; } };
const cid: Record<number, string> = {};

beforeAll(async () => {
  await db.exec(`
    create role anon; create role authenticated;
    create schema auth;
    create table auth.users (id uuid primary key);
    create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('app.uid', true), '')::uuid $$;
    create publication supabase_realtime;
    create table roles (id uuid primary key default gen_random_uuid());
    create table profiles (id uuid primary key, role_id uuid, active boolean default true, last_seen_at timestamptz);
    create function is_member() returns boolean language sql stable as $$
      select exists (select 1 from profiles where id = auth.uid() and active and role_id is not null) $$;
    create function need_member() returns void language plpgsql stable as $$
      begin if not is_member() then raise exception 'This page is for guild members.'; end if; end $$;
    insert into roles default values;`);
  for (let n = 1; n <= 7; n++) await db.exec(`insert into auth.users values ('${U(n)}'); insert into profiles (id, role_id, last_seen_at) values ('${U(n)}', (select id from roles), now());`);
  await db.exec(`update profiles set role_id = null where id = '${U(7)}'`);   // 7 = signed in, no rank
  await db.exec(section);
  for (let n = 1; n <= 6; n++) {
    await as(n);
    cid[n] = (await q(`insert into saved_characters (name, class, spec, role) values ($1, 'Mage', 'frost', 'DPS') returning id`, ["Char" + n]))[0].id;
  }
});

const board = async () => (await q(`select group_board() b`))[0].b as any[];

test("a group fills at five, then refuses a sixth", async () => {
  await as(1);
  const gid = (await q(`select group_create('scholo', null, 'need heals', null, $1) id`, [cid[1]]))[0].id;
  for (const n of [2, 3, 4, 5]) { await as(n); await q(`select group_join($1, $2)`, [gid, cid[n]]); }
  await as(6);
  expect(await err(`select group_join($1, $2)`, [gid, cid[6]])).toContain("full");
  await as(1);
  const b = await board();
  expect(b).toHaveLength(1);
  expect(b[0].players.map((p: any) => p.name)).toEqual(["Char1", "Char2", "Char3", "Char4", "Char5"]);
});

test("joining another group leaves the first one", async () => {
  await as(6);
  const g2 = (await q(`select group_create('reals', null, null, null, $1) id`, [cid[6]]))[0].id;
  await as(2);
  await q(`select group_join($1, $2)`, [g2, cid[2]]);
  const b = await board();
  expect(b.find((g: any) => g.id === g2).players).toHaveLength(2);
  expect(b.find((g: any) => g.id !== g2).players).toHaveLength(4);
});

test("only the leader kicks; when the leader leaves the earliest joiner leads", async () => {
  await as(3);
  const g1 = (await board()).find((g: any) => g.activity === "scholo");
  expect(await err(`select group_remove($1, $2)`, [g1.id, U(4)])).toContain("leader");
  await as(1);
  await q(`select group_remove($1, $2)`, [g1.id, U(4)]);
  await q(`select group_leave()`);
  const after = (await board()).find((g: any) => g.id === g1.id);
  expect(after.leader).toBe(U(3));
  expect(after.players.map((p: any) => p.name)).toEqual(["Char3", "Char5"]);
});

test("the last player leaving closes the group", async () => {
  await as(6);
  const g2 = (await board()).find((g: any) => g.activity === "reals");
  await q(`select group_leave()`);
  await as(2); await q(`select group_leave()`);
  expect((await board()).find((g: any) => g.id === g2.id)).toBeUndefined();
});

test("a Stale Group closes; one with a later start time or an active leader stays", async () => {
  await as(4);
  const stale = (await q(`select group_create('gold', null, null, null, $1) id`, [cid[4]]))[0].id;
  await as(6);
  const later = (await q(`select group_create('brd', null, null, now() + interval '3 days', $1) id`, [cid[6]]))[0].id;
  await db.exec(`update groups set changed_at = now() - interval '2 hours';
                 update member_activity set at = now() - interval '2 hours';`);
  await as(3); await q(`select site_active()`);   // leader of the scholo group clicks around the site
  await as(5);
  const ids = (await board()).map((g: any) => g.id);
  expect(ids).not.toContain(stale);
  expect(ids).toContain(later);
  expect(ids).toHaveLength(2);
});

test("guards: other people's characters, non-members, Other needs a title, start time limits", async () => {
  await as(5);
  expect(await err(`select group_create('scholo', null, null, null, $1)`, [cid[1]])).toContain("characters");
  expect(await err(`select group_create('other', '  ', null, null, $1)`, [cid[5]])).toContain("what the group is for");
  expect(await err(`select group_create('scholo', null, null, now() + interval '30 days', $1)`, [cid[5]])).toContain("two weeks");
  await as(7);
  expect(await err(`select group_board()`)).toContain("guild members");
});

test("the leader can still edit the note after the start time has passed", async () => {
  await as(3);
  const g1 = (await board()).find((g: any) => g.activity === "scholo");
  await q(`select group_update($1, 'a note', now() + interval '1 day')`, [g1.id]);
  await db.exec(`update groups set starts_at = now() - interval '2 hours' where id = '${g1.id}'`);
  const started = (await q(`select starts_at from groups where id = $1`, [g1.id]))[0].starts_at;
  await q(`select group_update($1, 'new note', $2)`, [g1.id, started]);
  expect((await q(`select note from groups where id = $1`, [g1.id]))[0].note).toBe("new note");
  expect(await err(`select group_update($1, 'x', now() - interval '3 hours')`, [g1.id])).toContain("two weeks");
});

test("a member's activity time comes from the database clock, not the browser", async () => {
  await as(5);
  let msg = "";
  try { await db.exec(`set role authenticated; insert into member_activity values ('${U(5)}', now() + interval '1 year')`); }
  catch (e: any) { msg = e.message; } finally { await db.exec("reset role"); }
  expect(msg).toContain("permission denied");
});
