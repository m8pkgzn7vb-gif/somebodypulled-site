-- =====================================================================
--  Somebody Pulled — Supabase backend
--  Run this whole file once in Supabase → SQL Editor → New query → Run.
--  Safe to re-run: it drops and recreates policies/functions, keeps data.
--
--  BEFORE RUNNING: replace the e-mail on the line marked  >>> SUPER ADMIN
--  The account that signs up with that e-mail becomes the Super Admin.
-- =====================================================================

create extension if not exists pgcrypto;
create extension if not exists pg_net;   -- used to post applications to Discord

-- ---------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------
create table if not exists public.roles (
  id          uuid primary key default gen_random_uuid(),
  name        text not null unique check (char_length(name) between 1 and 40),
  rank        int  not null default 10,
  permissions text[] not null default '{}',
  is_super    boolean not null default false,
  is_default  boolean not null default false,
  created_at  timestamptz not null default now()
);

create table if not exists public.profiles (
  id            uuid primary key references auth.users(id) on delete cascade,
  email         text,
  display_name  text check (char_length(display_name) <= 40),
  provider      text default 'email',
  role_id       uuid references public.roles(id) on delete set null,
  active        boolean not null default true,
  created_at    timestamptz not null default now(),
  last_seen_at  timestamptz
);

create table if not exists public.site_content (
  key         text primary key,
  value       jsonb not null,
  updated_at  timestamptz not null default now(),
  updated_by  uuid references auth.users(id) on delete set null
);

create table if not exists public.applications (
  id          bigint generated always as identity primary key,
  created_at  timestamptz not null default now(),
  name        text not null check (char_length(name) between 1 and 40),
  cls         text check (char_length(cls) <= 30),
  level       int  check (level between 1 and 60),
  discord     text check (char_length(discord) <= 60),
  about       text check (char_length(about) <= 2000),
  status      text not null default 'new' check (status in ('new','contacted','accepted','declined')),
  notes       text check (char_length(notes) <= 2000)
);

-- Private settings: only readable by accounts with settings.manage
create table if not exists public.private_settings (
  key   text primary key,
  value jsonb
);

-- Usernames (optional sign-in name; 3-20 letters, numbers, _ . -)
alter table public.profiles add column if not exists username text;
do $$ begin
  alter table public.profiles add constraint profiles_username_format
    check (username is null or username ~ '^[A-Za-z0-9_.-]{3,20}$');
exception when duplicate_object then null; end $$;
create unique index if not exists profiles_username_unique on public.profiles (lower(username));

-- Linked Discord account (filled in by the server when someone signs in with / links Discord)
alter table public.profiles add column if not exists discord_id   text;
alter table public.profiles add column if not exists discord_name text;
alter table public.profiles add column if not exists avatar_url   text;

-- Linked Twitch account (filled in by the server when someone signs in with / links Twitch)
alter table public.profiles add column if not exists twitch_id         text;
alter table public.profiles add column if not exists twitch_login      text;
alter table public.profiles add column if not exists twitch_name       text;
alter table public.profiles add column if not exists twitch_avatar_url text;
alter table public.profiles add column if not exists picture_url       text;   -- the picture the member chose for the site

-- Rate-limit counters (failed sign-ins, applications) keyed by a hashed IP; kept 1 day.
-- No policies = only server functions can touch it.
create table if not exists public.rate_hits (
  bucket text not null,
  who    text not null,
  at     timestamptz not null default now()
);
create index if not exists rate_hits_lookup on public.rate_hits (bucket, who, at);
drop table if exists public.login_attempts;   -- replaced by rate_hits

-- A random secret mixed into IP hashes, so a stored hash can't be turned back into an IP
-- by trying every address. Created once; no policies = never readable from the browser.
create table if not exists public.server_secret (
  id   int primary key default 1 check (id = 1),
  salt text not null default replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '')
);
insert into public.server_secret (id) values (1) on conflict (id) do nothing;

-- ---------------------------------------------------------------------
-- Seed ranks + super admin e-mail
-- ---------------------------------------------------------------------
do $seed$ begin
  if not exists (select 1 from public.roles) then
  insert into public.roles (name, rank, permissions, is_super, is_default) values
    ('Super Admin', 100, array['content.general','content.welcome','content.raids','content.join','content.about','content.accomplishments','content.roster','stream.manage','applications.view','users.manage','roles.manage','settings.manage'], true, false),
    ('Officer', 50, array['content.general','content.welcome','content.raids','content.join','content.about','content.accomplishments','content.roster','stream.manage','applications.view'], false, false),
    ('Raid Leader', 40, array['content.raids','content.accomplishments','content.roster','applications.view'], false, false),
    ('Recruiter', 30, array['content.join','applications.view'], false, false),
    ('Member', 10, '{}', false, true);
  end if;
end $seed$;

insert into public.private_settings (key, value) values
  ('super_admin_email', to_jsonb(lower('YOUR_EMAIL@example.com')))   -- >>> SUPER ADMIN
on conflict (key) do update set value = excluded.value
  where excluded.value <> to_jsonb('your_email@example.com'::text);   -- re-running with the placeholder keeps the real email

-- ---------------------------------------------------------------------
-- Permission helpers
-- ---------------------------------------------------------------------
-- Two-factor: accounts that turned on an authenticator must use it (aal2);
-- Super Admins must ALWAYS use two-factor before any admin power works.
create or replace function public.mfa_ok(require_always boolean) returns boolean
language sql stable security definer set search_path = public, auth as $$
  select coalesce(auth.jwt()->>'aal', 'aal1') = 'aal2'
      or (not require_always and not exists (
            select 1 from auth.mfa_factors f where f.user_id = auth.uid() and f.status = 'verified'));
$$;

-- Officer/admin powers need an "email account": a confirmed email AND a password.
-- Discord-only accounts are regular members until they add a password.
create or replace function public.has_email_login(uid uuid) returns boolean
language sql stable security definer set search_path = public, auth as $$
  select exists (select 1 from auth.users u
                 where u.id = uid and u.email_confirmed_at is not null
                   and coalesce(u.encrypted_password, '') <> '');
$$;

create or replace function public.has_perm(p text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from profiles pr join roles r on r.id = pr.role_id
    where pr.id = auth.uid() and pr.active and (r.is_super or p = any(r.permissions))
      and mfa_ok(r.is_super) and has_email_login(pr.id)
  );
$$;

create or replace function public.is_super() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from profiles pr join roles r on r.id = pr.role_id
    where pr.id = auth.uid() and pr.active and r.is_super and mfa_ok(true) and has_email_login(pr.id)
  );
$$;

create or replace function public.content_perm(k text) returns text
language sql immutable as $$
  select case k when 'stream' then 'stream.manage' when 'auth' then 'settings.manage' else 'content.' || k end;
$$;

-- What the logged-in user is allowed to do (used by the admin page)
create or replace function public.my_access() returns jsonb
language sql stable security definer set search_path = public, auth as $$
  select jsonb_build_object(
    'id', pr.id, 'email', pr.email, 'username', pr.username, 'display_name', pr.display_name, 'active', pr.active,
    'discord_name', pr.discord_name, 'avatar_url', pr.avatar_url, 'discord_linked', pr.discord_id is not null,
    'twitch_name', pr.twitch_name, 'twitch_login', pr.twitch_login, 'twitch_avatar_url', pr.twitch_avatar_url, 'twitch_linked', pr.twitch_id is not null,
    'role', r.name, 'role_id', r.id, 'is_super', coalesce(r.is_super,false),
    'aal', coalesce(auth.jwt()->>'aal','aal1'),
    'has_mfa', exists (select 1 from auth.mfa_factors f where f.user_id = pr.id and f.status = 'verified'),
    'has_password', has_email_login(pr.id),
    'providers', coalesce((select to_jsonb(array_agg(distinct i.provider)) from auth.identities i where i.user_id = pr.id), '[]'::jsonb),
    'picture_url', pr.picture_url,
    'permissions', case when r.is_super then
        array['content.general','content.welcome','content.raids','content.join','content.about','content.accomplishments','content.roster','stream.manage','applications.view','users.manage','roles.manage','settings.manage']
      else coalesce(r.permissions,'{}') end)
  from profiles pr left join roles r on r.id = pr.role_id
  where pr.id = auth.uid();
$$;

-- ---------------------------------------------------------------------
-- New account → profile (Super Admin e-mail gets the Super Admin rank)
-- ---------------------------------------------------------------------
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  super_email text;
  rid uuid;
  uname text;
  a jsonb;
  prov text := coalesce(new.raw_app_meta_data->>'provider', 'email');
begin
  -- Sign-up switches in Admin → Settings (the Super Admin email can always sign up)
  select value #>> '{}' into super_email from private_settings where key = 'super_admin_email';
  if super_email is null or lower(new.email) is distinct from lower(super_email) then
    select value into a from site_content where key = 'auth';
    if coalesce((a->>'allowSignup')::boolean, true) = false
       or (prov in ('discord', 'twitch', 'google', 'apple')
           and coalesce((a->>(prov || 'Login'))::boolean, false) = false) then
      raise exception 'Sign-ups are closed';
    end if;
  end if;
  uname := nullif(trim(coalesce(new.raw_user_meta_data->>'username',
                                 new.raw_user_meta_data->'custom_claims'->>'global_name',
                                 new.raw_user_meta_data->>'slug',
                                 new.raw_user_meta_data->>'name')), '');
  uname := regexp_replace(coalesce(uname, ''), '[^A-Za-z0-9_.-]', '', 'g');
  uname := nullif(left(uname, 20), '');
  if uname is not null and (uname !~ '^[A-Za-z0-9_.-]{3,20}$'
       or exists (select 1 from profiles where lower(username) = lower(uname))) then
    uname := null;
  end if;
  if super_email is not null and lower(new.email) = lower(super_email) then
    select id into rid from roles where is_super order by rank desc limit 1;
  else
    select id into rid from roles where is_default order by rank limit 1;
  end if;
  insert into profiles (id, email, username, display_name, provider, role_id)
  values (new.id, new.email, uname,
          left(coalesce(new.raw_user_meta_data->>'display_name', new.raw_user_meta_data->'custom_claims'->>'global_name',
                        new.raw_user_meta_data->>'nickname',
                        new.raw_user_meta_data->>'full_name',
                        new.raw_user_meta_data->>'name', split_part(new.email,'@',1)), 40),
          coalesce(new.raw_app_meta_data->>'provider','email'),
          rid)
  on conflict (id) do nothing;
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- ---------------------------------------------------------------------
-- Rate limits (server-only helpers)
-- ---------------------------------------------------------------------
-- Caller's IP from the API request, stored only as a sha256 hash; null outside API requests.
create or replace function public.client_ip() returns text
language plpgsql stable security definer set search_path = public, extensions as $$
declare h json; ip text;
begin
  h := nullif(current_setting('request.headers', true), '')::json;
  ip := trim(coalesce(h->>'cf-connecting-ip', split_part(h->>'x-forwarded-for', ',', 1)));
  if ip is null or ip = '' then return null; end if;
  return encode(digest((select salt from server_secret where id = 1) || '|' || ip, 'sha256'), 'hex');
exception when others then return null;
end $$;

create or replace function public.rate_over(b text, w text, max_hits int, win interval) returns boolean
language sql stable security definer set search_path = public as $$
  select count(*) >= max_hits from rate_hits where bucket = b and who = w and at > now() - win;
$$;

create or replace function public.rate_note(b text, w text) returns void
language sql volatile security definer set search_path = public as $$
  delete from rate_hits where at < now() - interval '1 day';
  insert into rate_hits (bucket, who) values (b, w);
$$;

revoke all on function public.client_ip() from public, anon, authenticated;
revoke all on function public.rate_over(text, text, int, interval) from public, anon, authenticated;
revoke all on function public.rate_note(text, text) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- Username sign-in
-- ---------------------------------------------------------------------
create or replace function public.username_available(u text) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(u ~ '^[A-Za-z0-9_.-]{3,20}$', false)
     and not exists (select 1 from profiles where lower(username) = lower(u));
$$;

-- Returns the account's e-mail ONLY when the username + password are correct,
-- so the browser can then sign in normally. Lockouts: 5 wrong tries for one username from
-- one IP = 15 minutes (so strangers can't lock out the real user), 20 wrong tries from one IP = 1 hour,
-- and 30 wrong tries for one username from anywhere = 1 hour (stops guessing spread over many IPs;
-- email + password sign-in still works during that hour).
create or replace function public.email_for_login(u text, pw text) returns text
language plpgsql volatile security definer set search_path = public, extensions, auth as $$
declare em text; hash text; ip text := client_ip(); who text;
begin
  if u is null or pw is null or length(u) > 40 or length(pw) > 200 then return null; end if;
  who := coalesce(ip, 'unknown');
  if ip is not null and rate_over('login', ip, 20, interval '1 hour') then
    raise exception 'Too many sign-in attempts. Try again later.';
  end if;
  if rate_over('login:' || lower(u), who, 5, interval '15 minutes') then
    raise exception 'Too many sign-in attempts for this username. Try again in 15 minutes.';
  end if;
  if rate_over('login-any:' || lower(u), '*', 30, interval '1 hour') then
    raise exception 'Too many sign-in attempts for this username. Sign in with your email instead, or try again in an hour.';
  end if;
  select au.email, au.encrypted_password into em, hash
    from profiles p join auth.users au on au.id = p.id
   where lower(p.username) = lower(u) and p.active;
  if hash is null or hash = '' then
    perform crypt(pw, gen_salt('bf'));        -- same work either way (no timing hints)
  elsif crypt(pw, hash) = hash then
    return em;
  end if;
  perform rate_note('login:' || lower(u), who);
  perform rate_note('login-any:' || lower(u), '*');
  if ip is not null then perform rate_note('login', ip); end if;
  return null;
end $$;

revoke all on function public.email_for_login(text, text) from public;
grant execute on function public.email_for_login(text, text) to anon, authenticated;
grant execute on function public.username_available(text) to anon, authenticated;

-- Which accounts can hold officer/admin ranks, and how each one signs in (for the Accounts page)
drop function if exists public.account_flags();
create or replace function public.account_flags() returns table (id uuid, has_password boolean, providers text[])
language sql stable security definer set search_path = public, auth as $$
  select p.id, has_email_login(p.id),
         coalesce((select array_agg(distinct i.provider order by i.provider) from auth.identities i where i.user_id = p.id), '{}')
  from profiles p where has_perm('users.manage');
$$;
grant execute on function public.account_flags() to authenticated;

-- ---------------------------------------------------------------------
-- Guard rails on accounts
-- ---------------------------------------------------------------------
create or replace function public.guard_profile() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  old_super boolean; new_super boolean; others int;
begin
  -- these columns are never editable from the browser
  new.id := old.id; new.email := old.email; new.provider := old.provider; new.created_at := old.created_at;
  if auth.uid() is not null then   -- browser request: Discord details only come from Discord itself
    new.discord_id := old.discord_id; new.discord_name := old.discord_name; new.avatar_url := old.avatar_url;
    new.twitch_id := old.twitch_id; new.twitch_login := old.twitch_login; new.twitch_name := old.twitch_name; new.twitch_avatar_url := old.twitch_avatar_url;
    if current_setting('sp.allow_picture', true) is distinct from 'on' then new.picture_url := old.picture_url; end if;
  end if;

  if new.role_id is distinct from old.role_id or new.active is distinct from old.active then
    if not has_perm('users.manage') then
      raise exception 'You do not have permission to change ranks or account status';
    end if;
    select coalesce(is_super,false) into old_super from roles where id = old.role_id;
    select coalesce(is_super,false) into new_super from roles where id = new.role_id;
    if new.role_id is distinct from old.role_id and new.role_id is not null
       and exists (select 1 from roles where id = new.role_id and (is_super or cardinality(permissions) > 0))
       and not has_email_login(new.id) then
      raise exception 'Officer and admin ranks need a verified email account with a password. Ask them to set a password in My Account first.';
    end if;
    if (coalesce(old_super,false) or coalesce(new_super,false)) and not is_super() then
      raise exception 'Only a Super Admin can grant or change Super Admin accounts';
    end if;
    if coalesce(old_super,false) and (not coalesce(new_super,false) or not new.active) then
      select count(*) into others from profiles p join roles r on r.id = p.role_id
        where r.is_super and p.active and p.id <> old.id;
      if others = 0 then
        raise exception 'There must always be at least one active Super Admin';
      end if;
    end if;
  end if;
  return new;
end $$;

drop trigger if exists guard_profile on public.profiles;
create trigger guard_profile before update on public.profiles
  for each row execute function public.guard_profile();

-- Keep the Discord / Twitch details on the profile in sync with the linked identities
create or replace function public.sync_discord_identity() returns trigger
language plpgsql security definer set search_path = public as $$
declare d jsonb; tl text;
begin
  if tg_op = 'DELETE' then
    if old.provider = 'discord' then
      update profiles set discord_id = null, discord_name = null, avatar_url = null where id = old.user_id;
    elsif old.provider = 'twitch' then
      update profiles set twitch_id = null, twitch_login = null, twitch_name = null, twitch_avatar_url = null where id = old.user_id;
    end if;
    return old;
  end if;
  if new.provider = 'twitch' then
    d := new.identity_data;
    tl := lower(coalesce(d->>'slug', d->>'preferred_username', d->>'name', d->>'full_name'));
    update profiles set
      twitch_id         = new.provider_id,
      twitch_login      = case when tl ~ '^[a-z0-9_]{3,25}$' then tl end,
      twitch_name       = left(coalesce(d->>'nickname', d->>'full_name', d->>'name'), 40),
      twitch_avatar_url = case when coalesce(d->>'avatar_url', d->>'picture') ~ '^https://static-cdn\.jtvnw\.net/'
                               then coalesce(d->>'avatar_url', d->>'picture') end
    where id = new.user_id;
  end if;
  if new.provider = 'discord' then
    d := new.identity_data;
    update profiles set
      discord_id   = new.provider_id,
      discord_name = left(coalesce(d->'custom_claims'->>'global_name', d->>'full_name', d->>'name'), 40),
      avatar_url   = case when d->>'avatar_url' ~ '^https://cdn\.discordapp\.com/' then d->>'avatar_url' end
    where id = new.user_id;
  end if;
  return new;
exception when others then
  return coalesce(new, old);   -- never block a sign-in over cosmetics
end $$;

drop trigger if exists sync_discord_identity on auth.identities;
create trigger sync_discord_identity after insert or update or delete on auth.identities
  for each row execute function public.sync_discord_identity();

create or replace function public.guard_role() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'DELETE' then
    if old.is_super then raise exception 'The Super Admin rank cannot be deleted'; end if;
    if old.is_default then raise exception 'The default rank for new accounts cannot be deleted'; end if;
    return old;
  end if;
  if (new.is_super or (tg_op = 'UPDATE' and old.is_super)) and not is_super() then
    raise exception 'Only a Super Admin can change the Super Admin rank';
  end if;
  if tg_op = 'UPDATE' and old.is_super and not new.is_super then
    raise exception 'The Super Admin rank must stay a Super Admin rank';
  end if;
  if tg_op = 'INSERT' and new.is_super then
    raise exception 'Only one Super Admin rank is allowed';
  end if;
  if new.is_default and (tg_op = 'INSERT' or not old.is_default) then
    update roles set is_default = false where is_default and id <> new.id;
  end if;
  return new;
end $$;

drop trigger if exists guard_role on public.roles;
create trigger guard_role before insert or update or delete on public.roles
  for each row execute function public.guard_role();

create or replace function public.stamp_content() returns trigger
language plpgsql as $$
begin
  new.updated_at := now();
  new.updated_by := auth.uid();
  return new;
end $$;

drop trigger if exists stamp_content on public.site_content;
create trigger stamp_content before insert or update on public.site_content
  for each row execute function public.stamp_content();

-- ---------------------------------------------------------------------
-- Applications: spam limits
-- ---------------------------------------------------------------------
create or replace function public.limit_applications() returns trigger
language plpgsql security definer set search_path = public as $$
declare recent int; same int; ip text := client_ip();
begin
  if ip is not null then
    if rate_over('apply', ip, 3, interval '1 hour') then
      raise exception 'You''ve already sent several applications. Please try again later.';
    end if;
    perform rate_note('apply', ip);
  end if;
  select count(*) into recent from applications where created_at > now() - interval '10 minutes';
  if recent >= 30 then
    raise exception 'Too many applications right now — please try again in a few minutes.';
  end if;
  select count(*) into same from applications
    where lower(name) = lower(new.name) and created_at > now() - interval '1 day';
  if same >= 2 then
    raise exception 'We already received an application for this character today.';
  end if;
  new.status := 'new'; new.notes := null; new.created_at := now();
  return new;
end $$;

drop trigger if exists limit_applications on public.applications;
create trigger limit_applications before insert on public.applications
  for each row execute function public.limit_applications();

-- ---------------------------------------------------------------------
-- Applications → Discord webhook (optional; set it in Admin → Settings)
-- ---------------------------------------------------------------------
create or replace function public.notify_discord() returns trigger
language plpgsql security definer set search_path = public as $$
declare hook text;
begin
  select value #>> '{}' into hook from private_settings where key = 'discord_webhook';
  if hook is not null and hook ~ '^https://(discord|discordapp)\.com/api/webhooks/' then
    perform net.http_post(
      url := hook,
      headers := '{"Content-Type":"application/json"}'::jsonb,
      body := jsonb_build_object(
        'username', 'Somebody Pulled Recruitment',
        'allowed_mentions', jsonb_build_object('parse', '[]'::jsonb),
        'embeds', jsonb_build_array(jsonb_build_object(
          'title', 'New application: ' || new.name,
          'color', 14820890,
          'fields', jsonb_build_array(
            jsonb_build_object('name','Class','value', coalesce(nullif(new.cls,''),'—'),'inline',true),
            jsonb_build_object('name','Level','value', coalesce(new.level::text,'—'),'inline',true),
            jsonb_build_object('name','Discord','value', coalesce(nullif(new.discord,''),'—'),'inline',true),
            jsonb_build_object('name','About','value', left(coalesce(nullif(new.about,''),'—'), 1000))
          )
        ))
      )
    );
  end if;
  return new;
exception when others then
  return new;  -- never block an application because Discord is down
end $$;

drop trigger if exists notify_discord on public.applications;
create trigger notify_discord after insert on public.applications
  for each row execute function public.notify_discord();

-- ---------------------------------------------------------------------
-- Row Level Security
-- ---------------------------------------------------------------------
alter table public.roles            enable row level security;
alter table public.profiles         enable row level security;
alter table public.site_content     enable row level security;
alter table public.applications     enable row level security;
alter table public.private_settings enable row level security;
alter table public.rate_hits        enable row level security;
alter table public.server_secret    enable row level security;
revoke all on public.rate_hits, public.server_secret from anon, authenticated;

-- site content: everyone reads, editors write their sections
drop policy if exists content_read   on public.site_content;
drop policy if exists content_insert on public.site_content;
drop policy if exists content_update on public.site_content;
create policy content_read   on public.site_content for select using (true);
create policy content_insert on public.site_content for insert to authenticated with check (has_perm(content_perm(key)));
create policy content_update on public.site_content for update to authenticated
  using (has_perm(content_perm(key))) with check (has_perm(content_perm(key)));

-- ranks
drop policy if exists roles_read   on public.roles;
drop policy if exists roles_write  on public.roles;
drop policy if exists roles_update on public.roles;
drop policy if exists roles_delete on public.roles;
create policy roles_read   on public.roles for select to authenticated using (true);
create policy roles_write  on public.roles for insert to authenticated with check (has_perm('roles.manage'));
create policy roles_update on public.roles for update to authenticated using (has_perm('roles.manage')) with check (has_perm('roles.manage'));
create policy roles_delete on public.roles for delete to authenticated using (has_perm('roles.manage'));

-- accounts
drop policy if exists profiles_read   on public.profiles;
drop policy if exists profiles_update on public.profiles;
create policy profiles_read   on public.profiles for select to authenticated using (id = auth.uid() or has_perm('users.manage'));
create policy profiles_update on public.profiles for update to authenticated
  using (id = auth.uid() or has_perm('users.manage')) with check (id = auth.uid() or has_perm('users.manage'));

-- applications: anyone can apply, officers read/manage
drop policy if exists apps_insert on public.applications;
drop policy if exists apps_read   on public.applications;
drop policy if exists apps_update on public.applications;
drop policy if exists apps_delete on public.applications;
create policy apps_insert on public.applications for insert to anon, authenticated with check (status = 'new' and notes is null);
create policy apps_read   on public.applications for select to authenticated using (has_perm('applications.view'));
create policy apps_update on public.applications for update to authenticated using (has_perm('applications.view')) with check (has_perm('applications.view'));
create policy apps_delete on public.applications for delete to authenticated using (has_perm('applications.view'));

-- private settings
drop policy if exists private_all on public.private_settings;
create policy private_all on public.private_settings for all to authenticated
  using (has_perm('settings.manage') and (key <> 'super_admin_email' or is_super()))
  with check (has_perm('settings.manage') and (key <> 'super_admin_email' or is_super()));

-- ---------------------------------------------------------------------
-- WoW Forever characters (Blizzard Battle.net API, called from the database)
-- ---------------------------------------------------------------------
-- The Blizzard API needs a secret key, so lookups run here instead of in the browser.
-- Uses the "http" extension (pgsql-http). Settings for region and guild live in site_content 'auth'.
do $$ begin
  create extension if not exists http with schema extensions;
exception when others then raise notice 'http extension not available here: %', sqlerrm;
end $$;


-- Blizzard API client (from develop.battle.net). Write-only from the admin page; never readable from the browser.
create table if not exists public.blizzard_api (
  id            int primary key default 1 check (id = 1),
  client_id     text,
  client_secret text,
  token         text,
  token_expires timestamptz,
  last_error    text,
  updated_at    timestamptz default now()
);
insert into public.blizzard_api (id) values (1) on conflict (id) do nothing;

create table if not exists public.wow_characters (
  id           uuid primary key default gen_random_uuid(),
  user_id      uuid not null references auth.users(id) on delete cascade,
  region       text not null default 'us' check (region in ('us','eu','kr','tw')),
  slug         text not null,                   -- "firstname-surname", lowercase
  name         text,
  level        int,
  class        text,
  race         text,
  faction      text,
  guild        text,
  ruleset      text,
  item_level   int,
  last_login   timestamptz,
  avatar_url   text,                            -- small portrait
  inset_url    text,                            -- bust render
  main_url     text,                            -- full render
  is_main      boolean not null default false,
  fetched_at   timestamptz,
  created_at   timestamptz not null default now()
);
create unique index if not exists wow_characters_unique on public.wow_characters (region, slug);   -- one owner per character
create index if not exists wow_characters_user on public.wow_characters (user_id);

-- settings (public, non-secret) for character linking
create or replace function public.wow_setting(k text, fallback text) returns text
language sql stable security definer set search_path = public as $$
  select coalesce((select value->>k from site_content where key = 'auth'), fallback);
$$;

-- Battle.net app token (client credentials), cached until it expires
create or replace function public.bnet_token() returns text
language plpgsql volatile security definer set search_path = public, extensions as $$
declare b blizzard_api; r record; j jsonb;
begin
  select * into b from blizzard_api where id = 1 for update;
  if b.client_id is null or b.client_secret is null then
    raise exception 'Character lookups are not set up yet. A Super Admin needs to add the Blizzard API keys in Settings.';
  end if;
  if b.token is not null and b.token_expires > now() + interval '5 minutes' then return b.token; end if;
  perform set_config('http.timeout_msec', '8000', true);
  select * into r from http((
    'POST', 'https://oauth.battle.net/token',
    array[http_header('Authorization', 'Basic ' || replace(encode(convert_to(b.client_id || ':' || b.client_secret, 'UTF8'), 'base64'), E'\n', ''))],
    'application/x-www-form-urlencoded', 'grant_type=client_credentials')::http_request);
  if r.status <> 200 then
    update blizzard_api set last_error = 'Token request failed (' || r.status || ')', updated_at = now() where id = 1;
    raise exception 'Blizzard rejected the API keys (status %). Check them in Settings.', r.status;
  end if;
  j := r.content::jsonb;
  update blizzard_api set token = j->>'access_token',
         token_expires = now() + make_interval(secs => coalesce((j->>'expires_in')::int, 3600)),
         last_error = null, updated_at = now() where id = 1;
  return j->>'access_token';
end $$;

-- GET a Forever profile endpoint; returns null on 404
create or replace function public.bnet_get(region text, path text) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare r record; tok text := bnet_token();
begin
  perform set_config('http.timeout_msec', '8000', true);
  select * into r from http((
    'GET', 'https://' || region || '.api.blizzard.com' || path
           || case when position('?' in path) > 0 then '&' else '?' end
           || 'namespace=profile-forever-' || region || '&locale=en_US',
    array[http_header('Authorization', 'Bearer ' || tok)], null, null)::http_request);
  if r.status = 404 then return null; end if;
  if r.status = 401 then   -- token expired early: forget it so the next call gets a new one
    update blizzard_api set token = null where id = 1;
    raise exception 'Blizzard login expired, please try again.';
  end if;
  if r.status <> 200 then raise exception 'Blizzard API error (status %). Try again in a minute.', r.status; end if;
  return r.content::jsonb;
end $$;

create or replace function public.wow_img(u text) returns text
language sql immutable as $$
  select case when u ~ '^https://[a-z0-9.-]+\.(worldofwarcraft|blizzard)\.com/' then u end;
$$;

-- Fetch profile + media for one stored character and save it
create or replace function public.wow_fetch(cid uuid) returns wow_characters
language plpgsql volatile security definer set search_path = public, extensions as $$
declare c wow_characters; p jsonb; m jsonb; av text; ins text; mn text; old_av text;
begin
  select * into c from wow_characters where id = cid;
  old_av := c.avatar_url;
  p := bnet_get(c.region, '/profile/wow/character/' || urlencode(c.slug));
  if p is null then
    raise exception 'Character not found on WoW Forever (%). Characters appear on Blizzard''s armory once they reach level 10 and log out.', c.slug;
  end if;
  begin
    m := bnet_get(c.region, '/profile/wow/character/' || urlencode(c.slug) || '/character-media');
  exception when others then m := null;   -- portraits lag behind profiles; never fail the link over them
  end;
  if m is not null then
    select x->>'value' into av  from jsonb_array_elements(coalesce(m->'assets','[]')) x where x->>'key' = 'avatar'   limit 1;
    select x->>'value' into ins from jsonb_array_elements(coalesce(m->'assets','[]')) x where x->>'key' = 'inset'    limit 1;
    select x->>'value' into mn  from jsonb_array_elements(coalesce(m->'assets','[]')) x where x->>'key' in ('main-raw','main') order by x->>'key' desc limit 1;
    av := coalesce(av, m->>'avatar_url'); ins := coalesce(ins, m->>'bust_url'); mn := coalesce(mn, m->>'render_url');
  end if;
  update wow_characters set
    name       = left(trim(coalesce(p->>'name','') || ' ' || coalesce(p->>'surname','')), 60),
    level      = (p->>'level')::int,
    class      = left(coalesce(p->'character_class'->>'name', p->'class'->>'name'), 30),
    race       = left(p->'race'->>'name', 30),
    faction    = left(coalesce(p->'faction'->>'name', p->'faction'->>'type'), 20),
    guild      = left(p->'guild'->>'name', 60),
    ruleset    = left(coalesce(p->'ruleset'->>'name', p->>'ruleset'), 40),
    item_level = coalesce((p->>'equipped_item_level')::int, (p->>'average_item_level')::int),
    last_login = case when p ? 'last_login_timestamp' then to_timestamp((p->>'last_login_timestamp')::bigint / 1000.0) end,
    avatar_url = coalesce(wow_img(av), avatar_url),
    inset_url  = coalesce(wow_img(ins), inset_url),
    main_url   = coalesce(wow_img(mn), main_url),
    fetched_at = now()
  where id = cid returning * into c;
  -- a member using this character's portrait as their site picture gets the fresh one
  if old_av is not null and c.avatar_url is distinct from old_av then
    perform set_config('sp.allow_picture', 'on', true);
    update profiles set picture_url = c.avatar_url where id = c.user_id and picture_url = old_av;
  end if;
  return c;
end $$;

-- Link a character by "Firstname Surname"
create or replace function public.link_wow_character(full_name text) returns wow_characters
language plpgsql volatile security definer set search_path = public, extensions as $$
declare uid uuid := auth.uid(); reg text := lower(wow_setting('wowRegion', 'us'));
        s text; c wow_characters; want_guild text; owner uuid; n int;
begin
  if uid is null then raise exception 'Sign in first.'; end if;
  s := lower(regexp_replace(trim(coalesce(full_name, '')), '\s+', '-', 'g'));
  if s !~ '^[[:alpha:]]{2,24}-[[:alpha:]]{2,24}$' then
    raise exception 'Enter your character''s first name and surname, like "Thrall Doomhammer".';
  end if;
  if reg not in ('us','eu','kr','tw') then reg := 'us'; end if;
  if rate_over('wowlink', uid::text, 20, interval '1 hour') then raise exception 'Too many lookups. Try again in an hour.'; end if;
  perform rate_note('wowlink', uid::text);
  select user_id into owner from wow_characters where region = reg and slug = s;
  if owner is not null and owner <> uid then
    raise exception 'That character is already linked to another member. Ask an officer if it''s yours.';
  end if;
  select count(*) into n from wow_characters where user_id = uid;
  if owner is null and n >= 5 then raise exception 'You can link up to 5 characters. Unlink one first.'; end if;
  insert into wow_characters (user_id, region, slug, is_main) values (uid, reg, s, n = 0)
    on conflict (region, slug) do nothing;
  select * into c from wow_characters where region = reg and slug = s;
  begin
    c := wow_fetch(c.id);
  exception when others then
    if owner is null then delete from wow_characters where id = c.id; end if;   -- don't keep a failed new link
    raise;
  end;
  want_guild := nullif(trim(wow_setting('wowGuild', 'Somebody Pulled')), '');
  if coalesce(wow_setting('wowRequireGuild', 'true'), 'true') <> 'false' and want_guild is not null
     and lower(coalesce(c.guild, '')) <> lower(want_guild) then
    delete from wow_characters where id = c.id;
    raise exception 'Only characters in <%> can be linked. % is %.', want_guild, coalesce(c.name, s),
      case when c.guild is null then 'not in a guild' else 'in <' || c.guild || '>' end;
  end if;
  return c;
end $$;

create or replace function public.refresh_wow_character(cid uuid) returns wow_characters
language plpgsql volatile security definer set search_path = public as $$
declare c wow_characters;
begin
  select * into c from wow_characters where id = cid;
  if c.id is null or (c.user_id <> auth.uid() and not has_perm('users.manage')) then raise exception 'Not your character.'; end if;
  if c.fetched_at > now() - interval '5 minutes' then return c; end if;   -- recently updated; save API calls
  return wow_fetch(cid);
end $$;

create or replace function public.unlink_wow_character(cid uuid) returns void
language plpgsql volatile security definer set search_path = public as $$
declare c wow_characters;
begin
  select * into c from wow_characters where id = cid;
  if c.id is null then return; end if;
  if c.user_id <> auth.uid() and not has_perm('users.manage') then raise exception 'Not your character.'; end if;
  delete from wow_characters where id = cid;
  perform set_config('sp.allow_picture', 'on', true);
  update profiles set picture_url = null where id = c.user_id and picture_url = c.avatar_url;
  if c.is_main then
    update wow_characters set is_main = true where id = (select id from wow_characters where user_id = c.user_id order by created_at limit 1);
  end if;
end $$;

create or replace function public.set_main_wow_character(cid uuid) returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  if not exists (select 1 from wow_characters where id = cid and user_id = auth.uid()) then raise exception 'Not your character.'; end if;
  update wow_characters set is_main = (id = cid) where user_id = auth.uid();
end $$;

-- Choose the site profile picture: 'character:<id>', 'discord', 'twitch' or 'none'
create or replace function public.set_profile_picture(src text) returns text
language plpgsql volatile security definer set search_path = public as $$
declare uid uuid := auth.uid(); u text;
begin
  if uid is null then raise exception 'Sign in first.'; end if;
  if src like 'character:%' then
    select avatar_url into u from wow_characters where user_id = uid and id::text = substr(src, 11);
    if u is null then raise exception 'That character has no portrait yet. Try Refresh in a few hours.'; end if;
  elsif src = 'discord' then select avatar_url into u from profiles where id = uid;
  elsif src = 'twitch'  then select twitch_avatar_url into u from profiles where id = uid;
  elsif src = 'none' then u := null;
  else raise exception 'Unknown picture choice.';
  end if;
  perform set_config('sp.allow_picture', 'on', true);
  update profiles set picture_url = u where id = uid;
  return u;
end $$;

-- Super Admin: save or clear the Blizzard API keys (never readable back)
create or replace function public.set_blizzard_keys(cid text, csecret text) returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  if not is_super() then raise exception 'Only a Super Admin can change the Blizzard API keys.'; end if;
  update blizzard_api set client_id = nullif(trim(cid), ''), client_secret = nullif(trim(csecret), ''),
         token = null, token_expires = null, last_error = null, updated_at = now() where id = 1;
end $$;

create or replace function public.blizzard_status() returns jsonb
language sql stable security definer set search_path = public as $$
  select case when has_perm('settings.manage') then
    jsonb_build_object('configured', client_id is not null and client_secret is not null,
                       'client_id_hint', case when client_id is not null then left(client_id, 4) || '…' end,
                       'last_error', last_error, 'updated_at', updated_at)
  end from blizzard_api where id = 1;
$$;

alter table public.wow_characters enable row level security;
alter table public.blizzard_api   enable row level security;
revoke all on public.blizzard_api from anon, authenticated;
drop policy if exists wow_read on public.wow_characters;
create policy wow_read on public.wow_characters for select to authenticated
  using (user_id = auth.uid() or has_perm('users.manage'));
revoke insert, update, delete on public.wow_characters from anon, authenticated;
grant select on public.wow_characters to authenticated;

revoke all on function public.bnet_token(), public.bnet_get(text, text), public.wow_fetch(uuid), public.wow_setting(text, text) from public, anon, authenticated;
grant execute on function public.link_wow_character(text), public.refresh_wow_character(uuid), public.unlink_wow_character(uuid),
  public.set_main_wow_character(uuid), public.set_profile_picture(text), public.set_blizzard_keys(text, text),
  public.blizzard_status() to authenticated;

-- ---------------------------------------------------------------------
-- Live raid map: paired loggers, live positions, pulls, loot, archive
-- ---------------------------------------------------------------------
-- A "logger" is the Raid Logger web page on a raider's PC. It holds a secret only it knows,
-- shows an ID + short code, and becomes trusted once a signed-in member enters that ID + code.
create table if not exists public.raid_loggers (
  id            text primary key,                 -- shown to people, e.g. LG-7Q2KXM
  secret_hash   text not null,
  code          text,
  code_expires  timestamptz,
  paired_user   uuid references auth.users(id) on delete set null,
  paired_until  timestamptz,
  label         text,
  last_push     timestamptz,
  created_at    timestamptz not null default now()
);

create table if not exists public.raid_sessions (
  id            uuid primary key default gen_random_uuid(),
  started_at    timestamptz not null default now(),
  last_at       timestamptz not null default now(),
  zone          text,
  map_ids       int[] not null default '{}',
  archived      boolean not null default false,
  archive_name  text check (char_length(archive_name) <= 80),
  archived_by   uuid references auth.users(id) on delete set null
);

create table if not exists public.raid_pulls (
  id            uuid primary key default gen_random_uuid(),
  session_id    uuid not null references public.raid_sessions(id) on delete cascade,
  encounter_id  int,
  name          text,
  started_at    timestamptz not null default now(),
  ended_at      timestamptz,
  success       boolean
);
create index if not exists raid_pulls_session on public.raid_pulls (session_id, started_at);

-- latest known state of each raider / boss (what the live map draws)
create table if not exists public.raid_live (
  unit          text primary key,                 -- the game's unit GUID
  session_id    uuid references public.raid_sessions(id) on delete cascade,
  name          text,
  kind          text not null check (kind in ('raider','boss')),
  class         text,
  x             double precision,
  y             double precision,
  map_id        int,
  hp            int check (hp between 0 and 100),
  dead          boolean not null default false,
  updated_at    timestamptz not null default now()
);

-- position history during boss pulls (for replay); at most ~2 per second per unit
create table if not exists public.raid_samples (
  session_id    uuid not null references public.raid_sessions(id) on delete cascade,
  pull_id       uuid references public.raid_pulls(id) on delete cascade,
  unit          text not null,
  name          text,
  kind          text,
  class         text,
  t             timestamptz not null,
  x             double precision,
  y             double precision,
  map_id        int,
  hp            int,
  dead          boolean
);
create index if not exists raid_samples_pull on public.raid_samples (pull_id, t);

create table if not exists public.raid_loot (
  id            bigint generated always as identity primary key,
  session_id    uuid not null references public.raid_sessions(id) on delete cascade,
  pull_id       uuid references public.raid_pulls(id) on delete set null,
  boss          text,
  player        text,
  item_id       int,
  item_name     text,
  item_level    int,
  quality       text,
  sell_price    int,
  at            timestamptz not null default now()
);
create index if not exists raid_loot_session on public.raid_loot (session_id, at);

create table if not exists public.item_cache (
  key           text primary key,                 -- 'id:12345' or 'name:lowercase name'
  item_id       int,
  name          text,
  item_level    int,
  quality       text,
  sell_price    int,
  fetched_at    timestamptz not null default now()
);

create table if not exists public.raid_housekeeping (id int primary key default 1 check (id = 1), last_cleanup timestamptz);
insert into public.raid_housekeeping (id) values (1) on conflict (id) do nothing;

-- who may watch: any signed-in member, or everyone when the public switch is on
create or replace function public.raid_can_view() returns boolean
language sql stable security definer set search_path = public as $$
  select auth.uid() is not null or coalesce(wow_setting('liveMapPublic', 'false'), 'false') = 'true';
$$;

create or replace function public.raid_code() returns text
language sql volatile as $$
  select string_agg(substr('ABCDEFGHJKLMNPQRSTUVWXYZ23456789', 1 + floor(random() * 32)::int, 1), '')
  from generate_series(1, 6);
$$;

-- Logger page: register (or refresh) itself. Returns id, secret (first time only) and a fresh code.
create or replace function public.logger_hello(lid text, lsecret text) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare l raid_loggers; sec text; ip text := client_ip();
begin
  if lid is not null and lsecret is not null then
    select * into l from raid_loggers where id = lid;
    if l.id is not null and l.secret_hash = encode(digest(lsecret, 'sha256'), 'hex') then
      if l.code is null or l.code_expires < now() then
        update raid_loggers set code = raid_code(), code_expires = now() + interval '3 minutes' where id = lid returning * into l;
      end if;
      return jsonb_build_object('id', l.id, 'code', l.code, 'code_expires', l.code_expires,
        'paired', l.paired_until > now(), 'paired_until', l.paired_until,
        'paired_name', (select display_name from profiles where id = l.paired_user));
    end if;
  end if;
  if rate_over('logger_hello', coalesce(ip, 'unknown'), 10, interval '1 hour') then
    raise exception 'Too many new loggers from this connection. Try again later.';
  end if;
  perform rate_note('logger_hello', coalesce(ip, 'unknown'));
  sec := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
  insert into raid_loggers (id, secret_hash, code, code_expires)
    values ('LG-' || raid_code(), encode(digest(sec, 'sha256'), 'hex'), raid_code(), now() + interval '3 minutes')
    returning * into l;
  return jsonb_build_object('id', l.id, 'secret', sec, 'code', l.code, 'code_expires', l.code_expires, 'paired', false);
end $$;

-- Website: a signed-in member pairs a logger by its ID + current code (valid 12 hours)
create or replace function public.pair_logger(lid text, lcode text) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare uid uuid := auth.uid(); l raid_loggers;
begin
  if uid is null then raise exception 'Sign in first.'; end if;
  if rate_over('pair', uid::text, 10, interval '10 minutes') then raise exception 'Too many tries. Wait a few minutes.'; end if;
  perform rate_note('pair', uid::text);
  select * into l from raid_loggers where id = upper(trim(lid));
  if l.id is null or l.code is null or l.code_expires < now() or l.code <> upper(trim(lcode)) then
    raise exception 'That logger ID and code don''t match. Check the code on the Raid Logger page; it changes every few minutes.';
  end if;
  update raid_loggers set paired_user = uid, paired_until = now() + interval '12 hours', code = null, code_expires = null
    where id = l.id returning * into l;
  return jsonb_build_object('id', l.id, 'paired_until', l.paired_until);
end $$;

create or replace function public.unpair_logger(lid text) returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  update raid_loggers set paired_until = null, paired_user = null
   where id = lid and (paired_user = auth.uid() or has_perm('users.manage'));
  if not found then raise exception 'Not your logger.'; end if;
end $$;

create or replace function public.list_loggers() returns table (id text, paired_name text, paired_until timestamptz, last_push timestamptz, mine boolean)
language sql stable security definer set search_path = public as $$
  select l.id, p.display_name, l.paired_until, l.last_push, l.paired_user = auth.uid()
  from raid_loggers l left join profiles p on p.id = l.paired_user
  where l.paired_until > now() and (l.paired_user = auth.uid() or has_perm('users.manage'))
  order by l.last_push desc nulls last;
$$;

-- Blizzard item details, cached. Accepts an item ID or an exact name; returns null if unknown or keys aren't set.
create or replace function public.item_lookup(iid int, iname text) returns item_cache
language plpgsql volatile security definer set search_path = public, extensions as $$
declare k text; c item_cache; j jsonb; reg text := lower(wow_setting('wowRegion', 'us')); r record; tok text;
begin
  k := case when iid is not null then 'id:' || iid else 'name:' || lower(trim(iname)) end;
  select * into c from item_cache where key = k;
  if c.key is not null and c.fetched_at > now() - interval '30 days' then return c; end if;
  begin
    tok := bnet_token();
    perform set_config('http.timeout_msec', '6000', true);
    if iid is not null then
      select * into r from http(('GET', 'https://' || reg || '.api.blizzard.com/data/wow/item/' || iid || '?namespace=static-forever-' || reg || '&locale=en_US',
        array[http_header('Authorization', 'Bearer ' || tok)], null, null)::http_request);
      if r.status = 200 then j := r.content::jsonb; end if;
    else
      select * into r from http(('GET', 'https://' || reg || '.api.blizzard.com/data/wow/search/item?namespace=static-forever-' || reg
          || '&name.en_US=' || urlencode(trim(iname)) || '&orderby=id&_pageSize=5',
        array[http_header('Authorization', 'Bearer ' || tok)], null, null)::http_request);
      if r.status = 200 then
        select x->'data' into j from jsonb_array_elements(coalesce(r.content::jsonb->'results', '[]')) x
         where lower(x->'data'->'name'->>'en_US') = lower(trim(iname)) limit 1;
        if j is not null then j := jsonb_set(j, '{name}', to_jsonb(j->'name'->>'en_US')); end if;
      end if;
    end if;
  exception when others then j := null;   -- no keys / API down: show the drop without details
  end;
  if j is null then return null; end if;
  insert into item_cache (key, item_id, name, item_level, quality, sell_price, fetched_at)
  values (k, (j->>'id')::int, left(coalesce(j->>'name', iname), 100), coalesce((j->>'level')::int, (j->>'item_level')::int),
          left(coalesce(j->'quality'->>'name', j->'quality'->>'type'), 20), (j->>'sell_price')::int, now())
  on conflict (key) do update set item_id = excluded.item_id, name = excluded.name, item_level = excluded.item_level,
     quality = excluded.quality, sell_price = excluded.sell_price, fetched_at = now()
  returning * into c;
  return c;
end $$;

-- Logger page: send a batch (about once a second)
create or replace function public.push_raid(lid text, lsecret text, batch jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare l raid_loggers; s raid_sessions; pl raid_pulls; u jsonb; e jsonb; lt jsonb; ic item_cache;
        now_ts timestamptz := now(); n_units int := 0; n_loot int := 0; hk timestamptz;
begin
  select * into l from raid_loggers where id = lid;
  if l.id is null or l.secret_hash <> encode(digest(coalesce(lsecret, ''), 'sha256'), 'hex') then
    raise exception 'Unknown logger. Reload the Raid Logger page.';
  end if;
  if l.paired_until is null or l.paired_until < now_ts then raise exception 'not_paired'; end if;
  if octet_length(batch::text) > 200000 then raise exception 'Batch too large.'; end if;
  if rate_over('push', lid, 240, interval '1 minute') then raise exception 'Sending too fast.'; end if;
  perform rate_note('push', lid);
  update raid_loggers set last_push = now_ts where id = lid;

  -- current session: anything active in the last 2 hours, else a new one
  select * into s from raid_sessions where last_at > now_ts - interval '2 hours' and not archived order by last_at desc limit 1;
  if s.id is null then insert into raid_sessions (zone) values (left(batch->>'zone', 60)) returning * into s; end if;
  update raid_sessions set last_at = now_ts, zone = coalesce(left(batch->>'zone', 60), zone),
    map_ids = (select array(select distinct m from unnest(map_ids || coalesce((select array_agg((x->>'m')::int) from jsonb_array_elements(coalesce(batch->'units','[]')) x where x->>'m' ~ '^\d+$'), '{}')) m where m is not null))
    where id = s.id returning * into s;

  -- encounter start / end
  for e in select * from jsonb_array_elements(coalesce(batch->'events', '[]')) loop
    if e->>'t' = 'encounter_start' then
      if not exists (select 1 from raid_pulls where session_id = s.id and ended_at is null and encounter_id = (e->>'id')::int) then
        insert into raid_pulls (session_id, encounter_id, name) values (s.id, (e->>'id')::int, left(e->>'name', 80));
      end if;
    elsif e->>'t' = 'encounter_end' then
      update raid_pulls set ended_at = now_ts, success = (e->>'ok')::boolean
       where session_id = s.id and ended_at is null and encounter_id = (e->>'id')::int;
      if (e->>'ok')::boolean is distinct from true then
        delete from raid_live where session_id = s.id and kind = 'boss';
      end if;
    end if;
  end loop;
  select * into pl from raid_pulls where session_id = s.id and ended_at is null order by started_at desc limit 1;

  -- units: raiders + bosses only
  for u in select * from jsonb_array_elements(coalesce(batch->'units', '[]')) limit 120 loop
    continue when u->>'k' not in ('raider','boss') or coalesce(u->>'g', '') = '';
    insert into raid_live (unit, session_id, name, kind, class, x, y, map_id, hp, dead, updated_at)
    values (left(u->>'g', 80), s.id, left(u->>'n', 60), u->>'k', left(u->>'c', 20),
            (u->>'x')::double precision, (u->>'y')::double precision, nullif(u->>'m','')::int,
            greatest(0, least(100, coalesce((u->>'hp')::int, 100))), coalesce((u->>'d')::boolean, false), now_ts)
    on conflict (unit) do update set session_id = excluded.session_id, name = excluded.name, kind = excluded.kind,
      class = coalesce(excluded.class, raid_live.class), x = coalesce(excluded.x, raid_live.x), y = coalesce(excluded.y, raid_live.y),
      map_id = coalesce(excluded.map_id, raid_live.map_id), hp = excluded.hp, dead = excluded.dead, updated_at = now_ts;
    if pl.id is not null and u->>'x' is not null then
      insert into raid_samples (session_id, pull_id, unit, name, kind, class, t, x, y, map_id, hp, dead)
      values (s.id, pl.id, left(u->>'g', 80), left(u->>'n', 60), u->>'k', left(u->>'c', 20), now_ts,
              (u->>'x')::double precision, (u->>'y')::double precision, nullif(u->>'m','')::int,
              greatest(0, least(100, coalesce((u->>'hp')::int, 100))), coalesce((u->>'d')::boolean, false));
    end if;
    n_units := n_units + 1;
  end loop;
  delete from raid_live where updated_at < now_ts - interval '10 minutes';

  -- loot (two loggers may report the same drop: keep one)
  for lt in select * from jsonb_array_elements(coalesce(batch->'loot', '[]')) limit 40 loop
    continue when coalesce(lt->>'name', '') = '' and lt->>'id' is null;
    continue when exists (select 1 from raid_loot where session_id = s.id and player = left(lt->>'p', 60)
                          and coalesce(item_name,'') = coalesce(left(lt->>'name', 100),'') and at > now_ts - interval '3 minutes');
    ic := item_lookup(nullif(lt->>'id','')::int, lt->>'name');
    insert into raid_loot (session_id, pull_id, boss, player, item_id, item_name, item_level, quality, sell_price)
    values (s.id, (select id from raid_pulls where session_id = s.id and started_at > now_ts - interval '10 minutes' order by started_at desc limit 1),
            (select name from raid_pulls where session_id = s.id and started_at > now_ts - interval '10 minutes' order by started_at desc limit 1),
            left(lt->>'p', 60), coalesce(ic.item_id, nullif(lt->>'id','')::int), left(coalesce(ic.name, lt->>'name'), 100),
            ic.item_level, ic.quality, ic.sell_price);
    n_loot := n_loot + 1;
  end loop;

  -- housekeeping once an hour: drop raid data older than 30 days unless archived
  select last_cleanup into hk from raid_housekeeping where id = 1;
  if hk is null or hk < now_ts - interval '1 hour' then
    update raid_housekeeping set last_cleanup = now_ts where id = 1;
    delete from raid_sessions where not archived and last_at < now_ts - interval '30 days';
    delete from raid_loggers where (paired_until is null or paired_until < now_ts - interval '7 days') and created_at < now_ts - interval '7 days';
  end if;
  return jsonb_build_object('session', s.id, 'pull', pl.name, 'units', n_units, 'loot', n_loot);
end $$;

create or replace function public.archive_raid(sid uuid, aname text) returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  if not has_perm('users.manage') and not has_perm('content.raids') then raise exception 'Only officers can archive raids.'; end if;
  update raid_sessions set archived = aname is not null, archive_name = left(nullif(trim(aname), ''), 80),
         archived_by = case when aname is null then null else auth.uid() end where id = sid;
end $$;

create or replace function public.delete_raid(sid uuid) returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  if not has_perm('users.manage') then raise exception 'Only officers can delete raids.'; end if;
  delete from raid_sessions where id = sid;
end $$;

alter table public.raid_loggers      enable row level security;
alter table public.raid_sessions     enable row level security;
alter table public.raid_pulls        enable row level security;
alter table public.raid_live         enable row level security;
alter table public.raid_samples      enable row level security;
alter table public.raid_loot         enable row level security;
alter table public.item_cache        enable row level security;
alter table public.raid_housekeeping enable row level security;
revoke all on public.raid_loggers, public.item_cache, public.raid_housekeeping from anon, authenticated;
revoke insert, update, delete on public.raid_sessions, public.raid_pulls, public.raid_live, public.raid_samples, public.raid_loot from anon, authenticated;
grant select on public.raid_sessions, public.raid_pulls, public.raid_live, public.raid_samples, public.raid_loot to anon, authenticated;
drop policy if exists raid_sessions_read on public.raid_sessions;
drop policy if exists raid_pulls_read on public.raid_pulls;
drop policy if exists raid_live_read on public.raid_live;
drop policy if exists raid_samples_read on public.raid_samples;
drop policy if exists raid_loot_read on public.raid_loot;
create policy raid_sessions_read on public.raid_sessions for select to anon, authenticated using (raid_can_view());
create policy raid_pulls_read    on public.raid_pulls    for select to anon, authenticated using (raid_can_view());
create policy raid_live_read     on public.raid_live     for select to anon, authenticated using (raid_can_view());
create policy raid_samples_read  on public.raid_samples  for select to anon, authenticated using (raid_can_view());
create policy raid_loot_read     on public.raid_loot     for select to anon, authenticated using (raid_can_view());

revoke all on function public.item_lookup(int, text), public.raid_code() from public, anon, authenticated;
grant execute on function public.logger_hello(text, text), public.push_raid(text, text, jsonb), public.raid_can_view() to anon, authenticated;
grant execute on function public.pair_logger(text, text), public.unpair_logger(text), public.list_loggers(),
  public.archive_raid(uuid, text), public.delete_raid(uuid) to authenticated;

-- live updates for the map (Supabase Realtime)
do $$ begin
  alter publication supabase_realtime add table public.raid_live;
exception when others then null; end $$;
do $$ begin
  alter publication supabase_realtime add table public.raid_loot;
exception when others then null; end $$;

-- v3: the default rank is simply "Member"
update public.roles set name = 'Member' where is_default and name = 'Member (no access)'
  and not exists (select 1 from public.roles where name = 'Member');

-- v2: roster permission for existing databases
update public.roles set permissions = array_append(permissions, 'content.roster')
  where name in ('Officer','Raid Leader') and not ('content.roster' = any(permissions));

grant execute on function public.has_perm(text), public.is_super(), public.my_access() to authenticated;
revoke all on function public.has_email_login(uuid) from public, anon;

-- ---------------------------------------------------------------------
-- API access (row-level security above still decides which rows)
-- ---------------------------------------------------------------------
grant usage on schema public to anon, authenticated;
grant select                         on public.site_content     to anon, authenticated;
grant insert, update                 on public.site_content     to authenticated;
grant insert                         on public.applications     to anon, authenticated;
grant select, update, delete         on public.applications     to authenticated;
grant select, insert, update, delete on public.roles            to authenticated;
grant select, update                 on public.profiles         to authenticated;
grant select, insert, update, delete on public.private_settings to authenticated;
grant usage, select on all sequences in schema public to anon, authenticated;
