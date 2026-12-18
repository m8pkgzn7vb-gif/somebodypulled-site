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
-- Blizzard's API has no WoW Forever item data yet (its static namespace answers 404), so item
-- details also come from Wowhead's public tooltip service. Returns the same compact shape as item_compact().
create or replace function public.wowhead_item(iid int) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare r record; j jsonb; t text; m text[]; stats jsonb := '[]'; spells jsonb := '[]'; ic text;
begin
  if iid is null or iid <= 0 then return null; end if;
  perform set_config('http.timeout_msec', '6000', true);
  select * into r from http(('GET', 'https://nether.wowhead.com/forever/tooltip/item/' || iid, null, null, null)::http_request);
  if r.status <> 200 then return null; end if;
  j := r.content::jsonb;
  if coalesce(j->>'name', '') = '' then return null; end if;
  t := coalesce(j->>'tooltip', '');
  for m in select regexp_matches(t, '<!--stat\d+-->([+-]?\d+) ([A-Za-z][A-Za-z ]*[A-Za-z])', 'g') loop
    stats := stats || jsonb_build_object('t', upper(replace(m[2], ' ', '_')), 'v', m[1]::int, 'd', m[1] || ' ' || m[2]);
  end loop;
  for m in select regexp_matches(t, '<span class="q2">(.*?)</span>', 'g') loop
    spells := spells || to_jsonb(left(trim(regexp_replace(regexp_replace(m[1], '<[^>]+>', '', 'g'), '&nbsp;', ' ', 'g')), 300));
  end loop;
  ic := lower(j->>'icon');
  return jsonb_strip_nulls(jsonb_build_object(
    'id', iid,
    'name', left(j->>'name', 100),
    'quality', case (j->>'quality')::int when 0 then 'POOR' when 1 then 'COMMON' when 2 then 'UNCOMMON' when 3 then 'RARE'
                 when 4 then 'EPIC' when 5 then 'LEGENDARY' when 6 then 'ARTIFACT' when 7 then 'HEIRLOOM' end,
    'level', substring(t from '<!--ilvl-->(\d+)')::int,
    'req', substring(t from '<!--rlvl-->(\d+)')::int,
    'bind', substring(t from '(Binds when picked up|Binds when equipped|Binds when used|Binds to account)'),
    'unique', substring(t from '<br>(Unique(?:-Equipped)?)'),
    'slot', substring(t from '<table width="100%"><tr><td>([^<]+)</td>'),
    'kind', nullif(trim(substring(t from '<table width="100%"><tr><td>[^<]+</td><th>(?:<!--[^>]*-->)?(?:<span[^>]*>)?([^<]*)')), ''),
    'armor', substring(t from '(\d+) Armor')::int,
    'weapon', case when t ~ '\d+ - \d+[^<]*Damage' then jsonb_strip_nulls(jsonb_build_object(
                'damage', substring(t from '(\d+ - \d+[^<]*Damage)'),
                'speed', 'Speed ' || substring(t from 'Speed (?:<!--[^>]*-->)?([0-9.]+)'),
                'dps', '(' || substring(t from '([0-9.]+) damage per second') || ' damage per second)')) end,
    'stats', nullif(stats, '[]'),
    'spells', nullif(spells, '[]'),
    'durability', 'Durability ' || substring(t from 'Durability (\d+ / \d+)'),
    'icon_url', case when ic ~ '^[a-z0-9_-]+$' then 'https://wow.zamimg.com/images/wow/icons/large/' || ic || '.jpg' end,
    'source', 'wowhead'));
exception when others then return null;
end $$;

create or replace function public.item_lookup(iid int, iname text) returns item_cache
language plpgsql volatile security definer set search_path = public, extensions as $$
declare k text; c item_cache; j jsonb; w jsonb; reg text := lower(wow_setting('wowRegion', 'us')); r record; tok text;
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
  if j is null and iid is not null then    -- Blizzard has no Forever item data yet: ask Wowhead
    w := wowhead_item(iid);
    if w is not null then
      j := jsonb_build_object('id', iid, 'name', w->>'name', 'level', w->'level', 'quality', jsonb_build_object('type', w->>'quality'));
    end if;
  end if;
  if j is null then return null; end if;
  insert into item_cache (key, item_id, name, item_level, quality, sell_price, data, icon, fetched_at)
  values (k, (j->>'id')::int, left(coalesce(j->>'name', iname), 100), coalesce((j->>'level')::int, (j->>'item_level')::int),
          left(coalesce(j->'quality'->>'name', j->'quality'->>'type'), 20), (j->>'sell_price')::int,
          w - 'icon_url', w->>'icon_url', now())
  on conflict (key) do update set item_id = excluded.item_id, name = excluded.name, item_level = excluded.item_level,
     quality = excluded.quality, sell_price = excluded.sell_price, data = coalesce(excluded.data, item_cache.data),
     icon = coalesce(excluded.icon, item_cache.icon), fetched_at = now()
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

-- =====================================================================
-- Guild parses (members only): Warcraft Logs reports, gear windows, BiS lists
-- =====================================================================

-- "Member" = signed in, account active, and holding any rank (new accounts get Member)
create or replace function public.is_member() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from profiles pr join roles r on r.id = pr.role_id
                 where pr.id = auth.uid() and pr.active);
$$;

create or replace function public.need_member() returns void
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_member() then raise exception 'This page is for guild members. Sign in with an approved account.'; end if;
end $$;

-- ---------- gear ----------
alter table public.wow_characters add column if not exists equipment    jsonb;
alter table public.wow_characters add column if not exists equipment_at timestamptz;
alter table public.item_cache     add column if not exists data jsonb;
alter table public.item_cache     add column if not exists icon text;

-- GET a static (game data) endpoint; null on any error
create or replace function public.bnet_static(path text) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare r record; reg text := lower(wow_setting('wowRegion', 'us'));
begin
  if reg not in ('us','eu','kr','tw') then reg := 'us'; end if;
  perform set_config('http.timeout_msec', '6000', true);
  select * into r from http(('GET', 'https://' || reg || '.api.blizzard.com' || path
      || case when position('?' in path) > 0 then '&' else '?' end || 'namespace=static-forever-' || reg || '&locale=en_US',
    array[http_header('Authorization', 'Bearer ' || bnet_token())], null, null)::http_request);
  if r.status <> 200 then return null; end if;
  return r.content::jsonb;
exception when others then return null;
end $$;

-- Shrink a Blizzard item (equipment entry or preview_item) to what the tooltip needs
create or replace function public.item_compact(j jsonb) returns jsonb
language sql immutable as $$
  select jsonb_strip_nulls(jsonb_build_object(
    'id',       coalesce((j->'item'->>'id')::int, (j->>'id')::int),
    'name',     left(case jsonb_typeof(j->'name') when 'object' then j->'name'->>'en_US' else j->>'name' end, 100),
    'quality',  coalesce(j->'quality'->>'type', j->>'quality'),
    'level',    coalesce((j->'level'->>'value')::int, (j->>'level')::int),
    'req',      (j->'requirements'->'level'->>'value')::int,
    'bind',     j->'binding'->>'name',
    'unique',   j->>'unique_equipped',
    'slot',     j->'inventory_type'->>'name',
    'slot_type',j->'inventory_type'->>'type',
    'kind',     j->'item_subclass'->>'name',
    'armor',    (j->'armor'->>'value')::int,
    'weapon',   case when j ? 'weapon' then jsonb_build_object(
                  'damage', j->'weapon'->'damage'->>'display_string',
                  'speed',  j->'weapon'->'attack_speed'->>'display_string',
                  'dps',    j->'weapon'->'dps'->>'display_string') end,
    'stats',    (select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('t', s->'type'->>'type', 'v', (s->>'value')::int,
                    'd', s->'display'->>'display_string', 'neg', case when (s->>'is_negated')::boolean then true end)))
                 from jsonb_array_elements(coalesce(j->'stats', '[]')) s),
    'spells',   (select jsonb_agg(sp->>'description') from jsonb_array_elements(coalesce(j->'spells', '[]')) sp where sp ? 'description'),
    'enchants', (select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('d', e->>'display_string', 'slot', e->'enchantment_slot'->>'type',
                    'item', (e->'source_item'->>'id')::int)))
                 from jsonb_array_elements(coalesce(j->'enchantments', '[]')) e),
    'set',      case when j ? 'set' then jsonb_strip_nulls(jsonb_build_object(
                  'name',    coalesce(j->'set'->>'display_string', j->'set'->'item_set'->>'name'),
                  'items',   (select jsonb_agg(jsonb_build_object('n', si->'item'->>'name', 'on', coalesce((si->>'is_equipped')::boolean, false)))
                              from jsonb_array_elements(coalesce(j->'set'->'items', '[]')) si),
                  'effects', (select jsonb_agg(jsonb_build_object('d', se->>'display_string', 'on', coalesce((se->>'is_active')::boolean, false)))
                              from jsonb_array_elements(coalesce(j->'set'->'effects', '[]')) se))) end,
    'durability', j->'durability'->>'display_string',
    'desc',     j->>'description',
    'sell',     coalesce((j->'sell_price'->>'value')::int, (j->>'sell_price')::int)
  ));
$$;

-- Item details + icon for a list of IDs (cached 30 days). At most 15 new lookups per call;
-- the rest come back as {"id":..,"pending":true} so the page can ask again.
create or replace function public.item_info(ids int[]) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare iid int; c item_cache; j jsonb; m jsonb; ic text; out jsonb := '[]'; fetched int := 0;
begin
  perform need_member();
  if coalesce(array_length(ids, 1), 0) > 60 then raise exception 'Too many items at once.'; end if;
  foreach iid in array coalesce(ids, '{}') loop
    continue when iid is null or iid <= 0;
    select * into c from item_cache where key = 'id:' || iid;
    if c.key is null or c.data is null or c.fetched_at < now() - interval '30 days' then
      if fetched >= 15 then out := out || jsonb_build_object('id', iid, 'pending', true); continue; end if;
      fetched := fetched + 1;
      j := bnet_static('/data/wow/item/' || iid);
      if j is not null then
        m := bnet_static('/data/wow/media/item/' || iid);
        select wow_img(x->>'value') into ic from jsonb_array_elements(coalesce(m->'assets', '[]')) x where x->>'key' = 'icon' limit 1;
        j := item_compact(coalesce(j->'preview_item', '{}') || jsonb_build_object('id', iid,
               'name', j->'name', 'quality', j->'quality', 'level', j->'level', 'sell_price', j->'sell_price'))
             || jsonb_strip_nulls(jsonb_build_object('ilvl', (j->>'level')::int, 'req', (j->>'required_level')::int));
      else
        j := wowhead_item(iid);            -- Blizzard has no Forever item data yet
        if j is null then
          out := out || jsonb_build_object('id', iid, 'missing', true);
          continue;
        end if;
        ic := j->>'icon_url';
        j := (j - 'icon_url') || jsonb_strip_nulls(jsonb_build_object('ilvl', (j->>'level')::int));
      end if;
      insert into item_cache (key, item_id, name, item_level, quality, sell_price, data, icon, fetched_at)
      values ('id:' || iid, iid, left(j->>'name', 100), (j->>'ilvl')::int, j->>'quality', (j->>'sell')::int, j, ic, now())
      on conflict (key) do update set item_id = excluded.item_id, name = excluded.name, item_level = excluded.item_level,
         quality = excluded.quality, sell_price = excluded.sell_price, data = excluded.data,
         icon = coalesce(excluded.icon, item_cache.icon), fetched_at = now()
      returning * into c;
    end if;
    out := out || (c.data || jsonb_strip_nulls(jsonb_build_object('id', iid, 'icon', c.icon)));
  end loop;
  return out;
end $$;

-- Fetch and store one character's equipped gear
create or replace function public.gear_fetch(cid uuid) returns wow_characters
language plpgsql volatile security definer set search_path = public, extensions as $$
declare c wow_characters; e jsonb; items jsonb;
begin
  select * into c from wow_characters where id = cid;
  e := bnet_get(c.region, '/profile/wow/character/' || urlencode(c.slug) || '/equipment');
  if e is null then raise exception 'Blizzard has no gear for % yet. Log out in game and try again in a little while.', coalesce(c.name, c.slug); end if;
  select coalesce(jsonb_agg(item_compact(x) || jsonb_build_object('at', x->'slot'->>'type')), '[]') into items
    from jsonb_array_elements(coalesce(e->'equipped_items', '[]')) x;
  update wow_characters set equipment = items, equipment_at = now() where id = cid returning * into c;
  return c;
end $$;

-- Gear window data for any guild member's character. Refreshes from Blizzard when older than 30 minutes
-- (or when asked, at most once every 5 minutes per character).
create or replace function public.character_gear(cid uuid, force boolean default false) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare c wow_characters; err text; icons jsonb;
begin
  perform need_member();
  select * into c from wow_characters where id = cid;
  if c.id is null then raise exception 'That character is no longer linked.'; end if;
  if c.equipment is null or c.equipment_at < now() - interval '30 minutes'
     or (force and c.equipment_at < now() - interval '5 minutes') then
    if rate_over('gear', auth.uid()::text, 60, interval '1 hour') then
      err := 'Showing saved gear: too many refreshes this hour.';
    else
      perform rate_note('gear', auth.uid()::text);
      begin
        c := gear_fetch(cid);
      exception when others then err := sqlerrm;
      end;
    end if;
  end if;
  select coalesce(jsonb_object_agg(ic.item_id::text, ic.icon), '{}') into icons
    from item_cache ic where ic.key in (select 'id:' || (x->>'id') from jsonb_array_elements(coalesce(c.equipment, '[]')) x)
     and ic.icon is not null;
  return jsonb_strip_nulls(jsonb_build_object(
    'id', c.id, 'name', c.name, 'level', c.level, 'class', c.class, 'race', c.race, 'faction', c.faction,
    'guild', c.guild, 'item_level', c.item_level, 'avatar_url', c.avatar_url, 'inset_url', c.inset_url, 'main_url', c.main_url,
    'items', c.equipment, 'items_at', c.equipment_at, 'icons', icons, 'error', err));
end $$;

-- Everyone's linked characters (for the Gear tab picker)
create or replace function public.guild_gear_roster() returns table (id uuid, name text, class text, level int, race text,
  item_level int, avatar_url text, is_main boolean, member text, mine boolean, equipment_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
begin
  perform need_member();
  return query
    select w.id, w.name, w.class, w.level, w.race, w.item_level, w.avatar_url, w.is_main,
           coalesce(p.display_name, 'Member'), w.user_id = auth.uid(), w.equipment_at
    from wow_characters w join profiles p on p.id = w.user_id
    where p.active and p.role_id is not null
    order by (w.user_id = auth.uid()) desc, w.is_main desc, w.name;
end $$;

-- ---------- best in slot ----------
create table if not exists public.bis_items (
  id          bigint generated always as identity primary key,
  class       text not null,                     -- 'mage'
  spec        text not null,                     -- 'arcane'
  tier        text not null check (tier in ('P1','PRE','BUDGET')),
  slot        text not null,                     -- Head, Neck, ..., Main Hand, Off Hand, Two-Hand, Ranged, Relic
  rank        int  not null default 1,
  item_id     int  not null,
  name        text not null check (char_length(name) <= 100),
  source      text check (char_length(source) <= 120),
  updated_at  timestamptz not null default now(),
  updated_by  uuid references auth.users(id) on delete set null
);
create unique index if not exists bis_items_unique on public.bis_items (class, spec, tier, slot, item_id);

create table if not exists public.bis_enchants (
  id          bigint generated always as identity primary key,
  role        text not null check (role in ('caster','healer','melee','hunter','tank')),
  slot        text not null,
  name        text not null check (char_length(name) <= 80),
  effect      text check (char_length(effect) <= 80),
  match       text check (char_length(match) <= 120),   -- case-insensitive pattern tested against the in-game enchant text
  source      text check (char_length(source) <= 120),
  updated_at  timestamptz not null default now()
);
create unique index if not exists bis_enchants_unique on public.bis_enchants (role, slot);

-- Officers (raid content permission) edit the lists
create or replace function public.save_bis_item(bid bigint, cls text, sp text, t text, sl text, rk int, iid int, iname text, src text) returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  if not has_perm('content.raids') then raise exception 'Only raid officers can edit BiS lists.'; end if;
  if bid is null then
    insert into bis_items (class, spec, tier, slot, rank, item_id, name, source, updated_by)
    values (lower(cls), lower(sp), upper(t), sl, coalesce(rk, 1), iid, left(trim(iname), 100), left(src, 120), auth.uid())
    on conflict (class, spec, tier, slot, item_id) do update set rank = excluded.rank, name = excluded.name,
      source = excluded.source, updated_at = now(), updated_by = auth.uid();
  else
    update bis_items set tier = upper(t), slot = sl, rank = coalesce(rk, 1), item_id = iid, name = left(trim(iname), 100),
           source = left(src, 120), updated_at = now(), updated_by = auth.uid() where id = bid;
  end if;
end $$;

create or replace function public.delete_bis_item(bid bigint) returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  if not has_perm('content.raids') then raise exception 'Only raid officers can edit BiS lists.'; end if;
  delete from bis_items where id = bid;
end $$;

create or replace function public.save_bis_enchant(r text, sl text, ename text, eff text, pat text, src text) returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  if not has_perm('content.raids') then raise exception 'Only raid officers can edit enchant lists.'; end if;
  if nullif(trim(ename), '') is null then delete from bis_enchants where role = r and slot = sl; return; end if;
  if pat is not null then perform 'x' ~* pat; end if;   -- reject a broken pattern now, not on the page
  insert into bis_enchants (role, slot, name, effect, match, source) values (r, sl, left(trim(ename), 80), left(eff, 80), left(pat, 120), left(src, 120))
  on conflict (role, slot) do update set name = excluded.name, effect = excluded.effect, match = excluded.match,
    source = excluded.source, updated_at = now();
end $$;

alter table public.bis_items    enable row level security;
alter table public.bis_enchants enable row level security;
revoke insert, update, delete on public.bis_items, public.bis_enchants from anon, authenticated;
revoke select on public.bis_items, public.bis_enchants from anon;
grant select on public.bis_items, public.bis_enchants to authenticated;
drop policy if exists bis_items_read on public.bis_items;
drop policy if exists bis_enchants_read on public.bis_enchants;
create policy bis_items_read    on public.bis_items    for select to authenticated using (is_member());
create policy bis_enchants_read on public.bis_enchants for select to authenticated using (is_member());

-- ---------- Warcraft Logs ----------
create table if not exists public.wcl_api (
  id            int primary key default 1 check (id = 1),
  client_id     text,
  client_secret text,
  token         text,
  token_expires timestamptz,
  site_url      text not null default 'https://forever.warcraftlogs.com',
  guild_id      int,
  guild_name    text,
  guild_server  text,
  guild_region  text,
  last_error    text,
  updated_at    timestamptz default now()
);
insert into public.wcl_api (id) values (1) on conflict (id) do nothing;

create table if not exists public.wcl_cache (
  key         text primary key,
  data        jsonb,
  fetched_at  timestamptz not null default now()
);

create or replace function public.wcl_token() returns text
language plpgsql volatile security definer set search_path = public, extensions as $$
declare w wcl_api; r record; j jsonb;
begin
  select * into w from wcl_api where id = 1 for update;
  if w.client_id is null or w.client_secret is null then
    raise exception 'Warcraft Logs isn''t connected yet. A Super Admin needs to add the Warcraft Logs API keys in Settings.';
  end if;
  if w.token is not null and w.token_expires > now() + interval '10 minutes' then return w.token; end if;
  perform set_config('http.timeout_msec', '10000', true);
  select * into r from http(('POST', 'https://www.warcraftlogs.com/oauth/token',
    array[http_header('Authorization', 'Basic ' || replace(encode(convert_to(w.client_id || ':' || w.client_secret, 'UTF8'), 'base64'), E'\n', ''))],
    'application/x-www-form-urlencoded', 'grant_type=client_credentials')::http_request);
  if r.status <> 200 then
    update wcl_api set last_error = 'Token request failed (' || r.status || ')', updated_at = now() where id = 1;
    raise exception 'Warcraft Logs rejected the API keys (status %). Check them in Settings.', r.status;
  end if;
  j := r.content::jsonb;
  update wcl_api set token = j->>'access_token', token_expires = now() + make_interval(secs => coalesce((j->>'expires_in')::int, 3600)),
         last_error = null, updated_at = now() where id = 1;
  return j->>'access_token';
end $$;

-- Run one GraphQL query against the Warcraft Logs public API
create or replace function public.wcl_query(q text, vars jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare r record; j jsonb; tok text := wcl_token(); site text;
begin
  select rtrim(site_url, '/') into site from wcl_api where id = 1;
  perform set_config('http.timeout_msec', '15000', true);
  select * into r from http(('POST', site || '/api/v2/client',
    array[http_header('Authorization', 'Bearer ' || tok)], 'application/json',
    jsonb_build_object('query', q, 'variables', coalesce(vars, '{}'))::text)::http_request);
  if r.status = 401 then update wcl_api set token = null where id = 1; raise exception 'Warcraft Logs login expired, please try again.'; end if;
  if r.status = 429 then raise exception 'Warcraft Logs is rate limiting us. Try again in a few minutes.'; end if;
  if r.status <> 200 then
    update wcl_api set last_error = 'API error (' || r.status || ')', updated_at = now() where id = 1;
    raise exception 'Warcraft Logs API error (status %).', r.status;
  end if;
  j := r.content::jsonb;
  if j->'errors' is not null and j->'data' is null then
    update wcl_api set last_error = left(j->'errors'->0->>'message', 200), updated_at = now() where id = 1;
    raise exception 'Warcraft Logs: %', j->'errors'->0->>'message';
  end if;
  return j->'data';
end $$;

-- cache helper: returns cached data younger than ttl, else null
create or replace function public.wcl_cached(k text, ttl interval) returns jsonb
language sql stable security definer set search_path = public as $$
  select data from wcl_cache where key = k and fetched_at > now() - ttl;
$$;

create or replace function public.wcl_store(k text, d jsonb) returns jsonb
language sql volatile security definer set search_path = public as $$
  insert into wcl_cache (key, data, fetched_at) values (k, d, now())
  on conflict (key) do update set data = excluded.data, fetched_at = now();
  delete from wcl_cache where fetched_at < now() - interval '60 days';
  select d;
$$;

-- one WCL call per member per few seconds, 120 per hour
create or replace function public.wcl_budget() returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  if rate_over('wcl', auth.uid()::text, 120, interval '1 hour') then raise exception 'Too many Warcraft Logs refreshes. Try again later.'; end if;
  perform rate_note('wcl', auth.uid()::text);
end $$;

-- The guild's latest reports
create or replace function public.wcl_reports(force boolean default false) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare w wcl_api; d jsonb; k text := 'reports';
begin
  perform need_member();
  d := wcl_cached(k, case when force then interval '1 minute' else interval '10 minutes' end);
  if d is not null then return d; end if;
  select * into w from wcl_api where id = 1;
  if w.guild_id is null and w.guild_name is null then
    raise exception 'No guild is set for Warcraft Logs yet. An officer can paste the guild''s Warcraft Logs page in Settings.';
  end if;
  perform wcl_budget();
  d := wcl_query('query($g:Int,$n:String,$s:String,$r:String){reportData{reports(guildID:$g,guildName:$n,guildServerSlug:$s,guildServerRegion:$r,limit:30){data{code title startTime endTime zone{id name} owner{name}}}}}',
    jsonb_strip_nulls(jsonb_build_object('g', w.guild_id, 'n', case when w.guild_id is null then w.guild_name end,
      's', case when w.guild_id is null then w.guild_server end, 'r', case when w.guild_id is null then w.guild_region end)));
  return wcl_store(k, coalesce(d->'reportData'->'reports'->'data', '[]'));
end $$;

-- One report: fights and players
create or replace function public.wcl_report(rcode text) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare d jsonb; k text;
begin
  perform need_member();
  if rcode !~ '^[A-Za-z0-9]{8,32}$' then raise exception 'That isn''t a Warcraft Logs report code.'; end if;
  k := 'report:' || rcode;
  d := wcl_cached(k, interval '5 minutes');
  if d is null then
    d := (select data from wcl_cache where key = k and (data->>'endTime')::bigint < (extract(epoch from now()) - 21600) * 1000);
  end if;   -- reports that ended over 6 hours ago don't change
  if d is not null then return d; end if;
  perform wcl_budget();
  d := wcl_query('query($c:String){reportData{report(code:$c){code title startTime endTime owner{name} zone{id name}
      fights(killType:Encounters){id encounterID name kill difficulty size startTime endTime fightPercentage bossPercentage}
      masterData{actors(type:"Player"){id name server subType icon}}}}}', jsonb_build_object('c', rcode));
  if d->'reportData'->'report' is null or jsonb_typeof(d->'reportData'->'report') = 'null' then raise exception 'Report % was not found on Warcraft Logs.', rcode; end if;
  return wcl_store(k, d->'reportData'->'report');
end $$;

-- Keep only what the page draws from a WCL table
create or replace function public.wcl_trim_table(t jsonb) returns jsonb
language sql immutable as $$
  select jsonb_strip_nulls(jsonb_build_object(
    'totalTime', t->'data'->'totalTime',
    'entries', (select jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
        'id', e->'id', 'name', e->'name', 'type', e->'type', 'icon', e->'icon', 'total', e->'total',
        'activeTime', e->'activeTime', 'itemLevel', e->'itemLevel', 'overheal', e->'overheal',
        'timestamp', e->'timestamp', 'killingBlow', e->'killingBlow'->'name', 'ability', e->'ability'->'name',
        'gear', (select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id', g->'id', 'slot', g->'slot', 'quality', g->'quality',
                   'icon', g->'icon', 'itemLevel', g->'itemLevel', 'enchant', g->'permanentEnchant', 'enchantName', g->'permanentEnchantName')))
                 from jsonb_array_elements(case when jsonb_typeof(e->'gear') = 'array' then e->'gear' else '[]' end) g where (g->>'id')::int > 0))))
      from jsonb_array_elements(case when jsonb_typeof(t->'data'->'entries') = 'array' then t->'data'->'entries' else '[]' end) e)));
$$;

-- Damage, healing, deaths and parse % for one fight (or all boss fights when fid is null)
create or replace function public.wcl_fight(rcode text, fid int) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare d jsonb; k text; rep jsonb; done boolean;
begin
  perform need_member();
  if rcode !~ '^[A-Za-z0-9]{8,32}$' then raise exception 'That isn''t a Warcraft Logs report code.'; end if;
  k := 'fight:' || rcode || ':' || coalesce(fid::text, 'all');
  rep := wcl_report(rcode);
  done := (rep->>'endTime')::bigint < (extract(epoch from now()) - 21600) * 1000;
  d := wcl_cached(k, case when done then interval '30 days' else interval '5 minutes' end);
  if d is not null then return d; end if;
  perform wcl_budget();
  if fid is null then
    d := wcl_query('query($c:String){reportData{report(code:$c){
        dmg:table(dataType:DamageDone,killType:Encounters) heal:table(dataType:Healing,killType:Encounters)
        deaths:table(dataType:Deaths,killType:Encounters)}}}', jsonb_build_object('c', rcode));
  else
    d := wcl_query('query($c:String,$f:[Int]){reportData{report(code:$c){
        dmg:table(dataType:DamageDone,fightIDs:$f) heal:table(dataType:Healing,fightIDs:$f) deaths:table(dataType:Deaths,fightIDs:$f)
        dps:rankings(fightIDs:$f,playerMetric:dps) hps:rankings(fightIDs:$f,playerMetric:hps)}}}',
      jsonb_build_object('c', rcode, 'f', jsonb_build_array(fid)));
  end if;
  d := d->'reportData'->'report';
  return wcl_store(k, jsonb_strip_nulls(jsonb_build_object(
    'fight', fid, 'dmg', wcl_trim_table(d->'dmg'), 'heal', wcl_trim_table(d->'heal'), 'deaths', wcl_trim_table(d->'deaths'),
    'dps', d->'dps'->'data', 'hps', d->'hps'->'data')));
end $$;

-- Settings
create or replace function public.set_wcl_keys(cid text, csecret text) returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  if not is_super() then raise exception 'Only a Super Admin can change the Warcraft Logs API keys.'; end if;
  update wcl_api set client_id = nullif(trim(cid), ''), client_secret = nullif(trim(csecret), ''),
         token = null, token_expires = null, last_error = null, updated_at = now() where id = 1;
end $$;

-- Accepts a guild page URL (…/guild/id/123 or …/guild/us/server-name/Guild%20Name) or a bare guild ID
create or replace function public.set_wcl_guild(guild text, site text) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare g text := trim(coalesce(guild, '')); s text := lower(rtrim(trim(coalesce(site, '')), '/')); m text[];
begin
  if not has_perm('settings.manage') then raise exception 'Only officers with Settings access can change this.'; end if;
  if s = '' then s := 'https://forever.warcraftlogs.com'; end if;
  if s !~ '^https://[a-z0-9-]+\.warcraftlogs\.com$' then raise exception 'The site must be a warcraftlogs.com address, like https://forever.warcraftlogs.com'; end if;
  if g = '' then
    update wcl_api set guild_id = null, guild_name = null, guild_server = null, guild_region = null, site_url = s, updated_at = now() where id = 1;
  elsif g ~ '^\d+$' or g ~ '/guild/id/\d+' then
    update wcl_api set guild_id = coalesce(substring(g from '/guild/id/(\d+)'), g)::int, guild_name = null, guild_server = null,
           guild_region = null, site_url = s, updated_at = now() where id = 1;
  else
    m := regexp_match(g, '/guild/([a-z]{2})/([^/?#]+)/([^/?#]+)', 'i');
    if m is null then raise exception 'Paste the guild''s page from Warcraft Logs, like https://forever.warcraftlogs.com/guild/id/12345'; end if;
    update wcl_api set guild_id = null, guild_region = lower(m[1]), guild_server = lower(m[2]),
           guild_name = replace(replace(m[3], '%20', ' '), '+', ' '), site_url = s, updated_at = now() where id = 1;
  end if;
  delete from wcl_cache where key = 'reports';
  return wcl_status();
end $$;

create or replace function public.wcl_status() returns jsonb
language sql stable security definer set search_path = public as $$
  select case when has_perm('settings.manage') then
    jsonb_build_object('configured', client_id is not null and client_secret is not null,
      'client_id_hint', case when client_id is not null then left(client_id, 4) || '…' end,
      'site_url', site_url, 'guild_id', guild_id, 'guild_name', guild_name, 'guild_server', guild_server, 'guild_region', guild_region,
      'last_error', last_error, 'updated_at', updated_at)
  end from wcl_api where id = 1;
$$;

-- what the Parses page needs to know up front (no secrets)
create or replace function public.parses_info() returns jsonb
language sql stable security definer set search_path = public as $$
  select case when is_member() then jsonb_build_object(
    'wcl', (select client_id is not null and client_secret is not null and (guild_id is not null or guild_name is not null) from wcl_api where id = 1),
    'site', (select site_url from wcl_api where id = 1),
    'guild_url', (select case when guild_id is not null then site_url || '/guild/id/' || guild_id
                              when guild_name is not null then site_url || '/guild/' || guild_region || '/' || guild_server || '/' || guild_name end
                  from wcl_api where id = 1),
    'blizzard', (select client_id is not null from blizzard_api where id = 1),
    'can_edit_bis', has_perm('content.raids')) end;
$$;

alter table public.wcl_api   enable row level security;
alter table public.wcl_cache enable row level security;
revoke all on public.wcl_api, public.wcl_cache from anon, authenticated;

revoke all on function public.need_member(), public.bnet_static(text), public.wowhead_item(int), public.gear_fetch(uuid), public.wcl_token(),
  public.wcl_query(text, jsonb), public.wcl_cached(text, interval), public.wcl_store(text, jsonb), public.wcl_budget()
  from public, anon, authenticated;
revoke all on function public.item_info(int[]), public.character_gear(uuid, boolean), public.guild_gear_roster(),
  public.wcl_reports(boolean), public.wcl_report(text), public.wcl_fight(text, int), public.set_wcl_keys(text, text),
  public.set_wcl_guild(text, text), public.wcl_status(), public.parses_info(), public.is_member(),
  public.save_bis_item(bigint, text, text, text, text, int, int, text, text), public.delete_bis_item(bigint),
  public.save_bis_enchant(text, text, text, text, text, text) from public, anon;
grant execute on function public.item_info(int[]), public.character_gear(uuid, boolean), public.guild_gear_roster(),
  public.wcl_reports(boolean), public.wcl_report(text), public.wcl_fight(text, int), public.set_wcl_keys(text, text),
  public.set_wcl_guild(text, text), public.wcl_status(), public.parses_info(), public.is_member(),
  public.save_bis_item(bigint, text, text, text, text, int, int, text, text), public.delete_bis_item(bigint),
  public.save_bis_enchant(text, text, text, text, text, text) to authenticated;

-- =====================================================================
-- Group Finder (members only): saved Characters, and Groups of up to five players.
-- Words used here are defined in GLOSSARY.md (Group, Leader, Activity, Role, Stale Group).
-- =====================================================================
create table if not exists public.saved_characters (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null default auth.uid() references auth.users(id) on delete cascade,
  name        text not null check (char_length(name) between 2 and 24),
  class       text not null check (class in ('Warrior','Paladin','Hunter','Rogue','Priest','Shaman','Mage','Warlock','Druid')),
  spec        text not null check (spec ~ '^[a-z-]{3,20}$'),
  role        text not null check (role in ('Tank','Healer','DPS')),
  created_at  timestamptz not null default now()
);
create unique index if not exists saved_characters_name on public.saved_characters (user_id, lower(name));

create table if not exists public.groups (
  id          uuid primary key default gen_random_uuid(),
  activity    text not null check (activity ~ '^[a-z0-9-]{2,30}$'),   -- key from js/groups-data.js
  title       text check (char_length(title) <= 40),                  -- only for "other"
  note        text check (char_length(note) <= 200),
  starts_at   timestamptz,                                            -- null = Open Group
  leader      uuid not null references auth.users(id) on delete cascade,
  created_at  timestamptz not null default now(),
  changed_at  timestamptz not null default now()                      -- last join, leave, kick or edit
);

create table if not exists public.group_players (
  group_id    uuid not null references public.groups(id) on delete cascade,
  user_id     uuid not null references auth.users(id) on delete cascade,
  name        text not null,          -- copied from the saved Character when joining
  class       text not null,
  spec        text not null,
  role        text not null,
  joined_at   timestamptz not null default now(),
  primary key (group_id, user_id)
);
create unique index if not exists group_players_one_group on public.group_players (user_id);   -- one Group at a time

-- When each Member last used the site: stamped with the database's clock by site_active(), which
-- js/store.js calls on real input (clicks, keys, scrolling), never on page loads, so an idle open tab doesn't count.
create table if not exists public.member_activity (
  user_id  uuid primary key references auth.users(id) on delete cascade,
  at       timestamptz not null default now()
);

create or replace function public.site_active() returns void
language sql volatile security definer set search_path = public as $$
  insert into member_activity (user_id, at) select auth.uid(), now() where auth.uid() is not null
  on conflict (user_id) do update set at = now();
$$;

-- Stale Group: an hour with neither its Leader active on the site nor a change to the Group;
-- for a Group with a start time, counted from then.
create or replace function public.close_stale_groups() returns void
language sql volatile security definer set search_path = public as $$
  delete from groups g
  where greatest(g.changed_at, g.starts_at, (select a.at from member_activity a where a.user_id = g.leader))
        < now() - interval '1 hour';
$$;

create or replace function public.my_character(cid uuid) returns saved_characters
language plpgsql stable security definer set search_path = public as $$
declare c saved_characters;
begin
  select * into c from saved_characters where id = cid and user_id = auth.uid();
  if not found then raise exception 'Pick one of your characters first.'; end if;
  return c;
end $$;

-- take a player out of a Group: the earliest joiner takes over as Leader, an empty Group closes
create or replace function public.group_drop(gid uuid, uid uuid) returns void
language plpgsql volatile security definer set search_path = public as $$
declare nxt uuid;
begin
  perform 1 from groups where id = gid for update;
  delete from group_players where group_id = gid and user_id = uid;
  select user_id into nxt from group_players where group_id = gid order by joined_at, user_id limit 1;
  if nxt is null then delete from groups where id = gid;
  else update groups set leader = case when leader = uid then nxt else leader end, changed_at = now() where id = gid;
  end if;
end $$;

create or replace function public.group_check_start(gstart timestamptz) returns void
language plpgsql stable as $$
begin
  if gstart is not null and (gstart < now() - interval '1 hour' or gstart > now() + interval '14 days') then
    raise exception 'Pick a start time within the next two weeks.';
  end if;
end $$;

create or replace function public.group_leave() returns void
language plpgsql volatile security definer set search_path = public as $$
declare gid uuid;
begin
  select group_id into gid from group_players where user_id = auth.uid();
  if gid is not null then perform group_drop(gid, auth.uid()); end if;
end $$;

create or replace function public.group_create(act text, gtitle text, gnote text, gstart timestamptz, cid uuid) returns uuid
language plpgsql volatile security definer set search_path = public as $$
declare c saved_characters; gid uuid;
begin
  perform need_member();
  c := my_character(cid);
  if act = 'other' and coalesce(btrim(gtitle), '') = '' then raise exception 'Say what the group is for.'; end if;
  perform group_check_start(gstart);
  perform group_leave();
  insert into groups (activity, title, note, starts_at, leader)
    values (act, case when act = 'other' then left(btrim(gtitle), 40) end, nullif(left(btrim(coalesce(gnote, '')), 200), ''), gstart, auth.uid())
    returning id into gid;
  insert into group_players (group_id, user_id, name, class, spec, role) values (gid, auth.uid(), c.name, c.class, c.spec, c.role);
  return gid;
end $$;

-- join a Group, leaving any other one
create or replace function public.group_join(gid uuid, cid uuid) returns void
language plpgsql volatile security definer set search_path = public as $$
declare c saved_characters; old uuid;
begin
  perform need_member();
  c := my_character(cid);
  perform close_stale_groups();
  select group_id into old from group_players where user_id = auth.uid();
  if old = gid then return; end if;
  -- lock both Groups in one fixed order, so two Members swapping Groups can't deadlock
  perform 1 from groups where id in (gid, old) order by id for update;
  if not exists (select 1 from groups where id = gid) then raise exception 'That group has closed.'; end if;
  if (select count(*) from group_players where group_id = gid) >= 5 then raise exception 'That group is full.'; end if;
  perform group_leave();
  insert into group_players (group_id, user_id, name, class, spec, role) values (gid, auth.uid(), c.name, c.class, c.spec, c.role);
  update groups set changed_at = now() where id = gid;
end $$;

create or replace function public.group_need_leader(gid uuid) returns void
language plpgsql stable security definer set search_path = public as $$
begin
  perform need_member();
  if not exists (select 1 from groups where id = gid and leader = auth.uid()) then raise exception 'Only the group''s leader can do that.'; end if;
end $$;

create or replace function public.group_remove(gid uuid, uid uuid) returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  perform group_need_leader(gid);
  if uid = auth.uid() then raise exception 'Use Leave to leave your own group.'; end if;
  perform group_drop(gid, uid);
end $$;

create or replace function public.group_close(gid uuid) returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  perform group_need_leader(gid);
  delete from groups where id = gid;
end $$;

create or replace function public.group_update(gid uuid, gnote text, gstart timestamptz) returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  perform group_need_leader(gid);
  -- check the start time only when it changes, so a note can still be edited after the start
  if date_trunc('minute', gstart) is distinct from (select date_trunc('minute', starts_at) from groups where id = gid) then
    perform group_check_start(gstart);
  end if;
  update groups set note = nullif(left(btrim(coalesce(gnote, '')), 200), ''), starts_at = gstart, changed_at = now() where id = gid;
end $$;

-- the board: closes Stale Groups first, then every open Group with its players
create or replace function public.group_board() returns jsonb
language plpgsql volatile security definer set search_path = public as $$
begin
  perform need_member();
  perform close_stale_groups();
  return coalesce((select jsonb_agg(jsonb_build_object('id', g.id, 'activity', g.activity, 'title', g.title, 'note', g.note,
      'starts_at', g.starts_at, 'created_at', g.created_at, 'leader', g.leader,
      'players', (select jsonb_agg(to_jsonb(p) - 'group_id' order by p.joined_at) from group_players p where p.group_id = g.id)))
    from groups g), '[]'::jsonb);
end $$;

alter table public.saved_characters enable row level security;
alter table public.groups           enable row level security;
alter table public.group_players    enable row level security;
alter table public.member_activity  enable row level security;
revoke all on public.saved_characters, public.groups, public.group_players, public.member_activity from anon, authenticated;
grant select, insert, update, delete on public.saved_characters to authenticated;
grant select on public.groups, public.group_players to authenticated;    -- reads for live updates; writes go through the functions
drop policy if exists saved_characters_own on public.saved_characters;
drop policy if exists groups_read on public.groups;
drop policy if exists group_players_read on public.group_players;
create policy saved_characters_own on public.saved_characters for all to authenticated
  using (user_id = auth.uid() and is_member()) with check (user_id = auth.uid() and is_member());
create policy groups_read        on public.groups        for select to authenticated using (is_member());
create policy group_players_read on public.group_players for select to authenticated using (is_member());

revoke all on function public.close_stale_groups(), public.my_character(uuid), public.group_drop(uuid, uuid),
  public.group_check_start(timestamptz), public.group_need_leader(uuid) from public, anon, authenticated;
revoke all on function public.group_board(), public.group_create(text, text, text, timestamptz, uuid), public.group_join(uuid, uuid),
  public.group_leave(), public.group_remove(uuid, uuid), public.group_close(uuid), public.group_update(uuid, text, timestamptz),
  public.site_active() from public, anon;
grant execute on function public.group_board(), public.group_create(text, text, text, timestamptz, uuid), public.group_join(uuid, uuid),
  public.group_leave(), public.group_remove(uuid, uuid), public.group_close(uuid), public.group_update(uuid, text, timestamptz),
  public.site_active() to authenticated;

-- live updates for the Group Finder (Supabase Realtime)
do $$ begin
  alter publication supabase_realtime add table public.groups;
exception when others then null; end $$;
do $$ begin
  alter publication supabase_realtime add table public.group_players;
exception when others then null; end $$;

-- >>> BIS SEED (generated by tools/bis_seed.py; edit the lists on the site instead)
insert into public.bis_items (class, spec, tier, slot, rank, item_id, name, source)
select v.* from (values
  ('druid','balance','P1','Head',1,278457,'Starsong Circlet','Lady Starsong (Hyjal Summit)'),
  ('druid','balance','P1','Head',2,278615,'Crown of the Hollow Queen','Chillhowl (Barrow Deeps)'),
  ('druid','balance','PRE','Head',1,22267,'Spellweaver''s Turban','General Drakkisath (Blackrock Spire)'),
  ('druid','balance','PRE','Head',2,226773,'Feralheart Cowl','Tier 0.5 quest'),
  ('druid','balance','P1','Neck',1,278495,'King''s Covenant','Raid'),
  ('druid','balance','PRE','Neck',1,22403,'Nacreous Shell Necklace','Cannon Master Willey (Stratholme)'),
  ('druid','balance','PRE','Neck',2,19426,'Orb of the Darkmoon','Darkmoon Faire 1200 tickets'),
  ('druid','balance','P1','Shoulders',1,278607,'Auroral Epaulets','Chillhowl (Barrow Deeps)'),
  ('druid','balance','P1','Shoulders',2,279482,'Mantle of Malignant Ascension','Valdrus Blackthorne (Hyjal Summit)'),
  ('druid','balance','PRE','Shoulders',1,226778,'Feralheart Spaulders','Tier 0.5 quest'),
  ('druid','balance','P1','Back',1,278539,'Astral Veil','Vaelorian (Hyjal Summit)'),
  ('druid','balance','P1','Back',2,17078,'Sapphiron Drape','Onyxia'),
  ('druid','balance','PRE','Back',1,272411,'Arcanoweave Cloak','Pix Xizzix (Stranglethorn Vale)'),
  ('druid','balance','P1','Chest',1,278307,'Starshaper Vestments','Anara Chillwind (Hyjal Summit)'),
  ('druid','balance','PRE','Chest',1,226776,'Feralheart Vest','Tier 0.5 quest'),
  ('druid','balance','PRE','Chest',2,280057,'Robes of Dark Summons','Impaan the Imprisoner (Blackmaw Hold)'),
  ('druid','balance','P1','Wrist',1,278542,'Dreamsap Wristguards','Elder Minderel (Hyjal Summit)'),
  ('druid','balance','P1','Wrist',2,278210,'Moonwake Bands','Bandalar (Hyjal Summit)'),
  ('druid','balance','PRE','Wrist',1,13409,'Tearfall Bracers','The Unforgiven (Stratholme)'),
  ('druid','balance','PRE','Wrist',2,226775,'Feralheart Wraps','Tier 0.5 quest'),
  ('druid','balance','P1','Hands',1,281003,'Grovekeeper Grips','Raid'),
  ('druid','balance','P1','Hands',2,279485,'Gloves of Unbound Thought','Ancient of Decay (Hyjal Summit)'),
  ('druid','balance','PRE','Hands',1,13253,'Hands of Power','Quartermaster Zigris (Blackrock Spire)'),
  ('druid','balance','PRE','Hands',2,226777,'Feralheart Hands','Tier 0.5 quest'),
  ('druid','balance','P1','Waist',1,278659,'Webwoven Sash','Khalith the Dreadspinner (Barrow Deeps)'),
  ('druid','balance','PRE','Waist',1,18405,'Belt of the Archmage','Tailoring'),
  ('druid','balance','PRE','Waist',2,11662,'Ban''thok Sash','Ok''thor the Breaker (Blackrock Depths)'),
  ('druid','balance','P1','Legs',1,278414,'Miststalker Leggings','Old Gloomlurker (Hyjal Summit)'),
  ('druid','balance','P1','Legs',2,278389,'Wildweave Pants','Tracker Stillwind (Hyjal Summit)'),
  ('druid','balance','PRE','Legs',1,252486,'Ironfeather Leggings','Leatherworking'),
  ('druid','balance','PRE','Legs',2,13170,'Skyshroud Leggings','Highlord Omokk (Blackrock Spire)'),
  ('druid','balance','P1','Feet',1,281002,'Grovekeeper Stompers','Raid'),
  ('druid','balance','PRE','Feet',1,18322,'Waterspout Boots','Hydrospawn (Dire Maul)'),
  ('druid','balance','PRE','Feet',2,11822,'Omnicast Boots','Golem Lord Argelmach (Blackrock Depths)'),
  ('druid','balance','PRE','Feet',3,226774,'Feralheart Galoshes','Tier 0.5 quest'),
  ('druid','balance','P1','Ring',1,278395,'Band of the Bound Wyrm','Raid'),
  ('druid','balance','P1','Ring',2,275982,'Warden''s Signet of Brilliance','The Watchers (Exalted)'),
  ('druid','balance','PRE','Ring',1,22339,'Rune Band of Wizardry','Lord Valthalak (Blackrock Spire)'),
  ('druid','balance','PRE','Ring',2,272406,'Channeler''s Ring','Pix Xizzix (Stranglethorn Vale)'),
  ('druid','balance','P1','Trinket',1,278304,'Prism of Duality','Anara Chillwind (Hyjal Summit)'),
  ('druid','balance','PRE','Trinket',1,272438,'Weakness Analyzer','Pix Xizzix (Stranglethorn Vale)'),
  ('druid','balance','PRE','Trinket',2,12930,'Briarwood Reed','Jed Runewatcher (Blackrock Spire)'),
  ('druid','balance','PRE','Trinket',3,13968,'Eye of the Beast','Blackrock Spire quest'),
  ('druid','balance','P1','Two-Hand',1,228166,'Key to the Kingdom','Onyxia'),
  ('druid','balance','P1','Two-Hand',2,278229,'Soulrip Staff','Kathris (Hyjal Summit)'),
  ('druid','balance','PRE','Two-Hand',1,13937,'Headmaster''s Charge','Darkmaster Gandling (Scholomance)'),
  ('druid','balance','P1','Off Hand',1,17067,'Ancient Cornerstone Grimoire','Onyxia'),
  ('druid','balance','PRE','Off Hand',1,22253,'Tome of the Lost','General Drakkisath (Blackrock Spire)'),
  ('druid','balance','P1','Relic',1,278460,'Idol of the Wild Court','Raid'),
  ('druid','balance','PRE','Relic',1,272430,'Swarming Idol','Pix Xizzix (Stranglethorn Vale)'),
  ('druid','balance','PRE','Relic',2,23197,'Idol of the Moon','Dire Maul'),
  ('druid','restoration','P1','Head',1,280977,'Grovekeeper Cover','Raid'),
  ('druid','restoration','P1','Neck',1,18723,'Animated Chain Necklace','Ramstein the Gorger (Stratholme)'),
  ('druid','restoration','P1','Shoulders',1,280976,'Grovekeeper Pauldrons','Raid'),
  ('druid','restoration','P1','Back',1,278317,'Shroud of Vitality','Elder Minderel (Hyjal Summit)'),
  ('druid','restoration','P1','Chest',1,280974,'Grovekeeper Chestguard','Raid'),
  ('druid','restoration','P1','Wrist',1,278505,'Shackles of Lost Sisters','Kathris (Hyjal Summit)'),
  ('druid','restoration','P1','Hands',1,280965,'Grovekeeper Handguards','Raid'),
  ('druid','restoration','P1','Waist',1,278272,'Belt of Restorative Gales','Sylvestris Dusksong (Hyjal Summit)'),
  ('druid','restoration','P1','Legs',1,280971,'Grovekeeper Legguards','Raid'),
  ('druid','restoration','P1','Feet',1,278522,'Footpads of the Sisterhood','Raid'),
  ('druid','restoration','P1','Ring',1,278498,'Astraea''s Promise','Raid'),
  ('druid','restoration','P1','Ring',2,275983,'Warden''s Signet of Resolve','The Watchers (Exalted)'),
  ('druid','restoration','P1','Trinket',1,272439,'Serenity Field','Pix Xizzix (Stranglethorn Vale)'),
  ('druid','restoration','P1','Trinket',2,19288,'Darkmoon Card: Blue Dragon','Darkmoon Beast Deck'),
  ('druid','restoration','P1','Main Hand',1,278223,'Fang of the Forlorn','Raid'),
  ('druid','restoration','P1','Off Hand',1,278157,'Premier Grand Marshal''s Tome of Restoration','PvP vendor'),
  ('druid','restoration','P1','Relic',1,279250,'Idol of Swiftness','Enchanting'),
  ('druid','restoration','PRE','Head',1,226786,'Feralheart Headdress','Tier 0.5 quest'),
  ('druid','restoration','PRE','Neck',1,18723,'Animated Chain Necklace','Ramstein the Gorger (Stratholme)'),
  ('druid','restoration','PRE','Shoulders',1,226785,'Feralheart Mantle','Tier 0.5 quest'),
  ('druid','restoration','PRE','Back',1,18510,'Hide of the Wild','Leatherworking'),
  ('druid','restoration','PRE','Chest',1,226783,'Feralheart Embrace','Tier 0.5 quest'),
  ('druid','restoration','PRE','Wrist',1,226782,'Feralheart Bindings','Tier 0.5 quest'),
  ('druid','restoration','PRE','Hands',1,226784,'Feralheart Gauntlets','Tier 0.5 quest'),
  ('druid','restoration','PRE','Waist',1,226780,'Feralheart Cord','Tier 0.5 quest'),
  ('druid','restoration','PRE','Legs',1,226787,'Feralheart Pants','Tier 0.5 quest'),
  ('druid','restoration','PRE','Feet',1,226781,'Feralheart Sandals','Tier 0.5 quest'),
  ('druid','restoration','PRE','Ring',1,22334,'Band of Mending','Stratholme'),
  ('druid','restoration','PRE','Ring',2,272407,'Blessed Band of Light','Pix Xizzix (Stranglethorn Vale)'),
  ('druid','restoration','PRE','Trinket',1,272439,'Serenity Field','Pix Xizzix (Stranglethorn Vale)'),
  ('druid','restoration','PRE','Trinket',2,19288,'Darkmoon Card: Blue Dragon','Darkmoon Beast Deck'),
  ('druid','restoration','PRE','Main Hand',1,13360,'Gift of the Elven Magi','Stratholme'),
  ('druid','restoration','PRE','Off Hand',1,19312,'Lei of the Lifegiver','Stormpike Guard (Exalted)'),
  ('druid','restoration','PRE','Relic',1,272429,'Idol of Synthesis','Pix Xizzix (Stranglethorn Vale)'),
  ('hunter','beast-mastery','PRE','Head',1,252605,'Black Dragonscale Helm','Leatherworking'),
  ('hunter','beast-mastery','PRE','Head',2,18421,'Backwood Helm','Dire Maul quest'),
  ('hunter','beast-mastery','PRE','Head',3,226887,'Beastmaster''s Cap','Tier 0.5 quest'),
  ('hunter','beast-mastery','PRE','Shoulders',1,272106,'Darkspear Epaulets','Darkspear Raiders (Exalted)'),
  ('hunter','beast-mastery','PRE','Shoulders',2,18686,'Bone Golem Shoulders','Rattlegore (Scholomance)'),
  ('hunter','beast-mastery','PRE','Back',1,13340,'Cape of the Black Baron','Baron Rivendare (Stratholme)'),
  ('hunter','beast-mastery','PRE','Back',2,18496,'Heliotrope Cloak','Dire Maul'),
  ('hunter','beast-mastery','PRE','Chest',1,252483,'Dawn Armor','Leatherworking'),
  ('hunter','beast-mastery','PRE','Chest',2,226886,'Beastmaster''s Tunic','Tier 0.5 quest'),
  ('hunter','beast-mastery','PRE','Chest',3,18530,'Ogre Forged Hauberk','Dire Maul'),
  ('hunter','beast-mastery','PRE','Wrist',1,22011,'Beastmaster''s Bindings','Tier 0.5 quest'),
  ('hunter','beast-mastery','PRE','Wrist',2,270125,'Satyrhide Armbands','Dire Maul quest'),
  ('hunter','beast-mastery','PRE','Wrist',3,18375,'Bracers of the Eclipse','Prince Tortheldrin (Dire Maul)'),
  ('hunter','beast-mastery','PRE','Hands',1,15063,'Devilsaur Gauntlets','Leatherworking'),
  ('hunter','beast-mastery','PRE','Hands',2,18349,'Gauntlets of Accuracy','Illyanna Ravenoak (Dire Maul)'),
  ('hunter','beast-mastery','PRE','Hands',3,13963,'Voone''s Vice Grips','Blackrock Spire quest'),
  ('hunter','beast-mastery','PRE','Waist',1,272397,'Ranger''s Belt','Pix Xizzix (Stranglethorn Vale)'),
  ('hunter','beast-mastery','PRE','Waist',2,18393,'Warpwood Binding','Tendris Warpwood (Dire Maul)'),
  ('hunter','beast-mastery','PRE','Legs',1,15062,'Devilsaur Leggings','Leatherworking'),
  ('hunter','beast-mastery','PRE','Legs',2,18736,'Plaguehound Leggings','Stratholme'),
  ('hunter','beast-mastery','PRE','Feet',1,13967,'Windreaver Greaves','Kirtonos the Herald (Scholomance)'),
  ('hunter','beast-mastery','PRE','Feet',2,226881,'Beastmaster''s Treads','Tier 0.5 quest'),
  ('hunter','beast-mastery','PRE','Feet',3,14616,'Bloodmail Boots','Scholomance'),
  ('hunter','beast-mastery','PRE','Neck',1,22340,'Pendant of Celerity','Lord Valthalak (Blackrock Spire)'),
  ('hunter','beast-mastery','PRE','Neck',2,22150,'Beads of Ogre Might','Falrin''s Vendetta quest'),
  ('hunter','beast-mastery','PRE','Neck',3,15411,'Mark of Fordring','In Dreams quest'),
  ('hunter','beast-mastery','PRE','Ring',1,19325,'Don Julio''s Band','Stormpike Guard / Frostwolf Clan (Exalted)'),
  ('hunter','beast-mastery','PRE','Ring',2,272408,'Cutthroat''s Signet','Pix Xizzix (Stranglethorn Vale)'),
  ('hunter','beast-mastery','PRE','Ring',3,18500,'Tarnished Elven Ring','Dire Maul'),
  ('hunter','beast-mastery','PRE','Trinket',1,13965,'Blackhand''s Breadth','Blackrock Spire quest'),
  ('hunter','beast-mastery','PRE','Trinket',2,22321,'Heart of Wyrmthalak','Overlord Wyrmthalak (Blackrock Spire)'),
  ('hunter','beast-mastery','PRE','Trinket',3,260205,'Highborne Research Tablet','Azshara quest'),
  ('hunter','beast-mastery','PRE','Two-Hand',1,250619,'Legionite Glaive','Blacksmithing'),
  ('hunter','beast-mastery','PRE','Two-Hand',2,279910,'Beastslayer''s Trident','Quest'),
  ('hunter','beast-mastery','PRE','Main Hand',1,280021,'Tooth of the Matriarch','Direhorn Matriarch'),
  ('hunter','beast-mastery','PRE','Ranged',1,13023,'Eaglehorn Long Bow','World drop'),
  ('hunter','beast-mastery','PRE','Ranged',2,19107,'Bloodseeker','Alterac Valley quest'),
  ('hunter','beast-mastery','PRE','Ranged',3,280020,'Deep Jungle Rifle','Thunderhoof (Shaper''s Terrace)'),
  ('hunter','marksmanship','PRE','Head',1,252605,'Black Dragonscale Helm','Leatherworking'),
  ('hunter','marksmanship','PRE','Head',2,18421,'Backwood Helm','Dire Maul quest'),
  ('hunter','marksmanship','PRE','Head',3,226887,'Beastmaster''s Cap','Tier 0.5 quest'),
  ('hunter','marksmanship','PRE','Shoulders',1,272106,'Darkspear Epaulets','Darkspear Raiders (Exalted)'),
  ('hunter','marksmanship','PRE','Shoulders',2,18686,'Bone Golem Shoulders','Rattlegore (Scholomance)'),
  ('hunter','marksmanship','PRE','Back',1,13340,'Cape of the Black Baron','Baron Rivendare (Stratholme)'),
  ('hunter','marksmanship','PRE','Back',2,18496,'Heliotrope Cloak','Dire Maul'),
  ('hunter','marksmanship','PRE','Chest',1,252483,'Dawn Armor','Leatherworking'),
  ('hunter','marksmanship','PRE','Chest',2,226886,'Beastmaster''s Tunic','Tier 0.5 quest'),
  ('hunter','marksmanship','PRE','Chest',3,18530,'Ogre Forged Hauberk','Dire Maul'),
  ('hunter','marksmanship','PRE','Wrist',1,22011,'Beastmaster''s Bindings','Tier 0.5 quest'),
  ('hunter','marksmanship','PRE','Wrist',2,270125,'Satyrhide Armbands','Dire Maul quest'),
  ('hunter','marksmanship','PRE','Wrist',3,18375,'Bracers of the Eclipse','Prince Tortheldrin (Dire Maul)'),
  ('hunter','marksmanship','PRE','Hands',1,15063,'Devilsaur Gauntlets','Leatherworking'),
  ('hunter','marksmanship','PRE','Hands',2,18349,'Gauntlets of Accuracy','Illyanna Ravenoak (Dire Maul)'),
  ('hunter','marksmanship','PRE','Hands',3,13963,'Voone''s Vice Grips','Blackrock Spire quest'),
  ('hunter','marksmanship','PRE','Waist',1,272397,'Ranger''s Belt','Pix Xizzix (Stranglethorn Vale)'),
  ('hunter','marksmanship','PRE','Waist',2,18393,'Warpwood Binding','Tendris Warpwood (Dire Maul)'),
  ('hunter','marksmanship','PRE','Legs',1,15062,'Devilsaur Leggings','Leatherworking'),
  ('hunter','marksmanship','PRE','Legs',2,18736,'Plaguehound Leggings','Stratholme'),
  ('hunter','marksmanship','PRE','Feet',1,13967,'Windreaver Greaves','Kirtonos the Herald (Scholomance)'),
  ('hunter','marksmanship','PRE','Feet',2,226881,'Beastmaster''s Treads','Tier 0.5 quest'),
  ('hunter','marksmanship','PRE','Feet',3,14616,'Bloodmail Boots','Scholomance'),
  ('hunter','marksmanship','PRE','Neck',1,22340,'Pendant of Celerity','Lord Valthalak (Blackrock Spire)'),
  ('hunter','marksmanship','PRE','Neck',2,22150,'Beads of Ogre Might','Falrin''s Vendetta quest'),
  ('hunter','marksmanship','PRE','Neck',3,15411,'Mark of Fordring','In Dreams quest'),
  ('hunter','marksmanship','PRE','Ring',1,19325,'Don Julio''s Band','Stormpike Guard / Frostwolf Clan (Exalted)'),
  ('hunter','marksmanship','PRE','Ring',2,272408,'Cutthroat''s Signet','Pix Xizzix (Stranglethorn Vale)'),
  ('hunter','marksmanship','PRE','Ring',3,18500,'Tarnished Elven Ring','Dire Maul'),
  ('hunter','marksmanship','PRE','Trinket',1,13965,'Blackhand''s Breadth','Blackrock Spire quest'),
  ('hunter','marksmanship','PRE','Trinket',2,22321,'Heart of Wyrmthalak','Overlord Wyrmthalak (Blackrock Spire)'),
  ('hunter','marksmanship','PRE','Trinket',3,260205,'Highborne Research Tablet','Azshara quest'),
  ('hunter','marksmanship','PRE','Two-Hand',1,250619,'Legionite Glaive','Blacksmithing'),
  ('hunter','marksmanship','PRE','Two-Hand',2,279910,'Beastslayer''s Trident','Quest'),
  ('hunter','marksmanship','PRE','Main Hand',1,280021,'Tooth of the Matriarch','Direhorn Matriarch'),
  ('hunter','marksmanship','PRE','Ranged',1,13023,'Eaglehorn Long Bow','World drop'),
  ('hunter','marksmanship','PRE','Ranged',2,19107,'Bloodseeker','Alterac Valley quest'),
  ('hunter','marksmanship','PRE','Ranged',3,280020,'Deep Jungle Rifle','Thunderhoof (Shaper''s Terrace)'),
  ('hunter','survival','PRE','Head',1,252605,'Black Dragonscale Helm','Leatherworking'),
  ('hunter','survival','PRE','Head',2,18421,'Backwood Helm','Dire Maul quest'),
  ('hunter','survival','PRE','Head',3,226887,'Beastmaster''s Cap','Tier 0.5 quest'),
  ('hunter','survival','PRE','Shoulders',1,272106,'Darkspear Epaulets','Darkspear Raiders (Exalted)'),
  ('hunter','survival','PRE','Shoulders',2,18686,'Bone Golem Shoulders','Rattlegore (Scholomance)'),
  ('hunter','survival','PRE','Back',1,13340,'Cape of the Black Baron','Baron Rivendare (Stratholme)'),
  ('hunter','survival','PRE','Back',2,18496,'Heliotrope Cloak','Dire Maul'),
  ('hunter','survival','PRE','Chest',1,252483,'Dawn Armor','Leatherworking'),
  ('hunter','survival','PRE','Chest',2,226886,'Beastmaster''s Tunic','Tier 0.5 quest'),
  ('hunter','survival','PRE','Chest',3,18530,'Ogre Forged Hauberk','Dire Maul'),
  ('hunter','survival','PRE','Wrist',1,22011,'Beastmaster''s Bindings','Tier 0.5 quest'),
  ('hunter','survival','PRE','Wrist',2,270125,'Satyrhide Armbands','Dire Maul quest'),
  ('hunter','survival','PRE','Wrist',3,18375,'Bracers of the Eclipse','Prince Tortheldrin (Dire Maul)'),
  ('hunter','survival','PRE','Hands',1,15063,'Devilsaur Gauntlets','Leatherworking'),
  ('hunter','survival','PRE','Hands',2,18349,'Gauntlets of Accuracy','Illyanna Ravenoak (Dire Maul)'),
  ('hunter','survival','PRE','Hands',3,13963,'Voone''s Vice Grips','Blackrock Spire quest'),
  ('hunter','survival','PRE','Waist',1,272397,'Ranger''s Belt','Pix Xizzix (Stranglethorn Vale)'),
  ('hunter','survival','PRE','Waist',2,18393,'Warpwood Binding','Tendris Warpwood (Dire Maul)'),
  ('hunter','survival','PRE','Legs',1,15062,'Devilsaur Leggings','Leatherworking'),
  ('hunter','survival','PRE','Legs',2,18736,'Plaguehound Leggings','Stratholme'),
  ('hunter','survival','PRE','Feet',1,13967,'Windreaver Greaves','Kirtonos the Herald (Scholomance)'),
  ('hunter','survival','PRE','Feet',2,226881,'Beastmaster''s Treads','Tier 0.5 quest'),
  ('hunter','survival','PRE','Feet',3,14616,'Bloodmail Boots','Scholomance'),
  ('hunter','survival','PRE','Neck',1,22340,'Pendant of Celerity','Lord Valthalak (Blackrock Spire)'),
  ('hunter','survival','PRE','Neck',2,22150,'Beads of Ogre Might','Falrin''s Vendetta quest'),
  ('hunter','survival','PRE','Neck',3,15411,'Mark of Fordring','In Dreams quest'),
  ('hunter','survival','PRE','Ring',1,19325,'Don Julio''s Band','Stormpike Guard / Frostwolf Clan (Exalted)'),
  ('hunter','survival','PRE','Ring',2,272408,'Cutthroat''s Signet','Pix Xizzix (Stranglethorn Vale)'),
  ('hunter','survival','PRE','Ring',3,18500,'Tarnished Elven Ring','Dire Maul'),
  ('hunter','survival','PRE','Trinket',1,13965,'Blackhand''s Breadth','Blackrock Spire quest'),
  ('hunter','survival','PRE','Trinket',2,22321,'Heart of Wyrmthalak','Overlord Wyrmthalak (Blackrock Spire)'),
  ('hunter','survival','PRE','Trinket',3,260205,'Highborne Research Tablet','Azshara quest'),
  ('hunter','survival','PRE','Two-Hand',1,250619,'Legionite Glaive','Blacksmithing'),
  ('hunter','survival','PRE','Two-Hand',2,279910,'Beastslayer''s Trident','Quest'),
  ('hunter','survival','PRE','Main Hand',1,280021,'Tooth of the Matriarch','Direhorn Matriarch'),
  ('hunter','survival','PRE','Ranged',1,13023,'Eaglehorn Long Bow','World drop'),
  ('hunter','survival','PRE','Ranged',2,19107,'Bloodseeker','Alterac Valley quest'),
  ('hunter','survival','PRE','Ranged',3,280020,'Deep Jungle Rifle','Thunderhoof (Shaper''s Terrace)'),
  ('mage','arcane','P1','Head',1,280455,'Manaflare Crown','Raid'),
  ('mage','arcane','P1','Neck',1,278495,'King''s Covenant','Raid'),
  ('mage','arcane','P1','Shoulders',1,280454,'Manaflare Mantle','Raid'),
  ('mage','arcane','P1','Back',1,278539,'Astral Veil','Vaelorian (Hyjal Summit)'),
  ('mage','arcane','P1','Chest',1,280450,'Manaflare Robes','Raid'),
  ('mage','arcane','P1','Wrist',1,278210,'Moonwake Bands','Bandalar, Summit Guardian (Hyjal Summit)'),
  ('mage','arcane','P1','Hands',1,280451,'Manaflare Gloves','Raid'),
  ('mage','arcane','P1','Waist',1,18405,'Belt of the Archmage','Tailoring'),
  ('mage','arcane','P1','Legs',1,278389,'Wildweave Pants','Tracker Stillwind (Hyjal Summit)'),
  ('mage','arcane','P1','Feet',1,280452,'Manaflare Boots','Raid'),
  ('mage','arcane','P1','Ring',1,272406,'Channeler''s Ring','Pix Xizzix (Stranglethorn Vale)'),
  ('mage','arcane','P1','Ring',2,278395,'Band of the Bound Wyrm','Raid'),
  ('mage','arcane','P1','Trinket',1,22268,'Draconic Infused Emblem','General Drakkisath (Blackrock Spire)'),
  ('mage','arcane','P1','Trinket',2,278304,'Prism of Duality','Anara Chillwind (Hyjal Summit)'),
  ('mage','arcane','P1','Main Hand',1,22383,'Sageblade','Blacksmithing'),
  ('mage','arcane','P1','Off Hand',1,17067,'Ancient Cornerstone Grimoire','Onyxia'),
  ('mage','arcane','P1','Ranged',1,278226,'Wand of Forgotten Wails','Old Gloomlurker (Hyjal Summit)'),
  ('mage','arcane','PRE','Head',1,226935,'Sorcerer''s Crown','Tier 0.5 quest'),
  ('mage','arcane','PRE','Neck',1,22403,'Nacreous Shell Necklace','Cannon Master Willey (Stratholme)'),
  ('mage','arcane','PRE','Shoulders',1,226936,'Sorcerer''s Mantle','Tier 0.5 quest'),
  ('mage','arcane','PRE','Back',1,272411,'Arcanoweave Cloak','Pix Xizzix (Stranglethorn Vale)'),
  ('mage','arcane','PRE','Chest',1,14152,'Robe of the Archmage','Tailoring'),
  ('mage','arcane','PRE','Wrist',1,226929,'Sorcerer''s Bindings','Tier 0.5 quest'),
  ('mage','arcane','PRE','Hands',1,226930,'Sorcerer''s Gauntlets','Tier 0.5 quest'),
  ('mage','arcane','PRE','Waist',1,18405,'Belt of the Archmage','Tailoring'),
  ('mage','arcane','PRE','Legs',1,226933,'Sorcerer''s Leggings','Tier 0.5 quest'),
  ('mage','arcane','PRE','Feet',1,226931,'Sorcerer''s Sandals','Tier 0.5 quest'),
  ('mage','arcane','PRE','Ring',1,272406,'Channeler''s Ring','Pix Xizzix (Stranglethorn Vale)'),
  ('mage','arcane','PRE','Ring',2,12543,'Songstone of Ironforge','The Princess''s Surprise (Blackrock Depths)'),
  ('mage','arcane','PRE','Trinket',1,13968,'Eye of the Beast','General Drakkisath''s Demise (Blackrock Spire)'),
  ('mage','arcane','PRE','Trinket',2,22268,'Draconic Infused Emblem','General Drakkisath (Blackrock Spire)'),
  ('mage','arcane','PRE','Main Hand',1,22383,'Sageblade','Blacksmithing'),
  ('mage','arcane','PRE','Off Hand',1,19315,'Therazane''s Touch','Stormpike Guard (Exalted)'),
  ('mage','arcane','PRE','Ranged',1,13938,'Bonecreeper Stylus','Darkmaster Gandling (Scholomance)'),
  ('mage','arcane','BUDGET','Head',1,22267,'Spellweaver''s Turban','General Drakkisath (Blackrock Spire)'),
  ('mage','arcane','BUDGET','Neck',1,22403,'Nacreous Shell Necklace','Cannon Master Willey (Stratholme)'),
  ('mage','arcane','BUDGET','Shoulders',1,18681,'Burial Shawl','Scholomance'),
  ('mage','arcane','BUDGET','Back',1,272411,'Arcanoweave Cloak','Pix Xizzix (Stranglethorn Vale)'),
  ('mage','arcane','BUDGET','Chest',1,280057,'Robes of Dark Summons','Impaan the Imprisoner (Blackmaw Hold)'),
  ('mage','arcane','BUDGET','Wrist',1,16683,'Magister''s Bindings','Blackrock Spire'),
  ('mage','arcane','BUDGET','Hands',1,16684,'Magister''s Gloves','Scholomance'),
  ('mage','arcane','BUDGET','Waist',1,11662,'Ban''thok Sash','Ok''thor the Breaker (Blackrock Depths)'),
  ('mage','arcane','BUDGET','Legs',1,16687,'Magister''s Leggings','Baron Rivendare (Stratholme)'),
  ('mage','arcane','BUDGET','Feet',1,22231,'Kayser''s Boots of Precision','War Master Voone (Blackrock Spire)'),
  ('mage','arcane','BUDGET','Ring',1,272406,'Channeler''s Ring','Pix Xizzix (Stranglethorn Vale)'),
  ('mage','arcane','BUDGET','Ring',2,12543,'Songstone of Ironforge','The Princess''s Surprise (Blackrock Depths)'),
  ('mage','arcane','BUDGET','Trinket',1,272438,'Weakness Analyzer','Pix Xizzix (Stranglethorn Vale)'),
  ('mage','arcane','BUDGET','Trinket',2,22268,'Draconic Infused Emblem','General Drakkisath (Blackrock Spire)'),
  ('mage','arcane','BUDGET','Main Hand',1,13937,'Headmaster''s Charge','Darkmaster Gandling (Scholomance)'),
  ('mage','arcane','BUDGET','Ranged',1,13938,'Bonecreeper Stylus','Darkmaster Gandling (Scholomance)'),
  ('mage','fire','P1','Head',1,280455,'Manaflare Crown','Raid'),
  ('mage','fire','P1','Neck',1,278495,'King''s Covenant','Raid'),
  ('mage','fire','P1','Shoulders',1,280454,'Manaflare Mantle','Raid'),
  ('mage','fire','P1','Back',1,278539,'Astral Veil','Vaelorian (Hyjal Summit)'),
  ('mage','fire','P1','Chest',1,280450,'Manaflare Robes','Raid'),
  ('mage','fire','P1','Wrist',1,279047,'Black Court Bindings','Onyxia'),
  ('mage','fire','P1','Hands',1,280451,'Manaflare Gloves','Raid'),
  ('mage','fire','P1','Waist',1,18405,'Belt of the Archmage','Tailoring'),
  ('mage','fire','P1','Legs',1,278389,'Wildweave Pants','Tracker Stillwind (Hyjal Summit)'),
  ('mage','fire','P1','Feet',1,280452,'Manaflare Boots','Raid'),
  ('mage','fire','P1','Ring',1,272406,'Channeler''s Ring','Pix Xizzix (Stranglethorn Vale)'),
  ('mage','fire','P1','Ring',2,278395,'Band of the Bound Wyrm','Raid'),
  ('mage','fire','P1','Trinket',1,272438,'Weakness Analyzer','Pix Xizzix (Stranglethorn Vale)'),
  ('mage','fire','P1','Trinket',2,278304,'Prism of Duality','Anara Chillwind (Hyjal Summit)'),
  ('mage','fire','P1','Main Hand',1,944,'Elemental Mage Staff','World drop'),
  ('mage','fire','P1','Ranged',1,278226,'Wand of Forgotten Wails','Old Gloomlurker (Hyjal Summit)'),
  ('mage','fire','PRE','Head',1,226935,'Sorcerer''s Crown','Tier 0.5 quest'),
  ('mage','fire','PRE','Neck',1,22403,'Nacreous Shell Necklace','Cannon Master Willey (Stratholme)'),
  ('mage','fire','PRE','Shoulders',1,226936,'Sorcerer''s Mantle','Tier 0.5 quest'),
  ('mage','fire','PRE','Back',1,272411,'Arcanoweave Cloak','Pix Xizzix (Stranglethorn Vale)'),
  ('mage','fire','PRE','Chest',1,14152,'Robe of the Archmage','Tailoring'),
  ('mage','fire','PRE','Wrist',1,226929,'Sorcerer''s Bindings','Tier 0.5 quest'),
  ('mage','fire','PRE','Hands',1,226930,'Sorcerer''s Gauntlets','Tier 0.5 quest'),
  ('mage','fire','PRE','Waist',1,11662,'Ban''thok Sash','Ok''thor the Breaker (Blackrock Depths)'),
  ('mage','fire','PRE','Legs',1,226933,'Sorcerer''s Leggings','Tier 0.5 quest'),
  ('mage','fire','PRE','Feet',1,226931,'Sorcerer''s Sandals','Tier 0.5 quest'),
  ('mage','fire','PRE','Ring',1,272406,'Channeler''s Ring','Pix Xizzix (Stranglethorn Vale)'),
  ('mage','fire','PRE','Ring',2,22339,'Rune Band of Wizardry','Lord Valthalak (Blackrock Spire)'),
  ('mage','fire','PRE','Trinket',1,272438,'Weakness Analyzer','Pix Xizzix (Stranglethorn Vale)'),
  ('mage','fire','PRE','Trinket',2,13968,'Eye of the Beast','General Drakkisath''s Demise (Blackrock Spire)'),
  ('mage','fire','PRE','Main Hand',1,944,'Elemental Mage Staff','World drop'),
  ('mage','fire','PRE','Ranged',1,13938,'Bonecreeper Stylus','Darkmaster Gandling (Scholomance)'),
  ('mage','fire','BUDGET','Head',1,22267,'Spellweaver''s Turban','General Drakkisath (Blackrock Spire)'),
  ('mage','fire','BUDGET','Neck',1,22403,'Nacreous Shell Necklace','Cannon Master Willey (Stratholme)'),
  ('mage','fire','BUDGET','Shoulders',1,18720,'Shroud of the Nathrezim','Stratholme'),
  ('mage','fire','BUDGET','Back',1,272411,'Arcanoweave Cloak','Pix Xizzix (Stranglethorn Vale)'),
  ('mage','fire','BUDGET','Chest',1,280057,'Robes of Dark Summons','Impaan the Imprisoner (Blackmaw Hold)'),
  ('mage','fire','BUDGET','Wrist',1,10248,'Master''s Bracers of Fiery Wrath','World drop'),
  ('mage','fire','BUDGET','Hands',1,18408,'Inferno Gloves','Tailoring'),
  ('mage','fire','BUDGET','Waist',1,11662,'Ban''thok Sash','Ok''thor the Breaker (Blackrock Depths)'),
  ('mage','fire','BUDGET','Legs',1,13170,'Skyshroud Leggings','Highlord Omokk (Blackrock Spire)'),
  ('mage','fire','BUDGET','Feet',1,22231,'Kayser''s Boots of Precision','War Master Voone (Blackrock Spire)'),
  ('mage','fire','BUDGET','Ring',1,272406,'Channeler''s Ring','Pix Xizzix (Stranglethorn Vale)'),
  ('mage','fire','BUDGET','Ring',2,22339,'Rune Band of Wizardry','Lord Valthalak (Blackrock Spire)'),
  ('mage','fire','BUDGET','Trinket',1,272438,'Weakness Analyzer','Pix Xizzix (Stranglethorn Vale)'),
  ('mage','fire','BUDGET','Trinket',2,13968,'Eye of the Beast','General Drakkisath''s Demise (Blackrock Spire)'),
  ('mage','fire','BUDGET','Main Hand',1,22335,'Lord Valthalak''s Staff of Command','Lord Valthalak (Blackrock Spire)'),
  ('mage','fire','BUDGET','Ranged',1,13938,'Bonecreeper Stylus','Darkmaster Gandling (Scholomance)'),
  ('mage','frost','P1','Head',1,280455,'Manaflare Crown','Raid'),
  ('mage','frost','P1','Neck',1,278495,'King''s Covenant','Raid'),
  ('mage','frost','P1','Shoulders',1,280454,'Manaflare Mantle','Raid'),
  ('mage','frost','P1','Back',1,278539,'Astral Veil','Vaelorian (Hyjal Summit)'),
  ('mage','frost','P1','Chest',1,14152,'Robe of the Archmage','Tailoring'),
  ('mage','frost','P1','Wrist',1,19595,'Dryad''s Wrist Bindings','Silverwing Sentinels / Warsong Outriders (Exalted)'),
  ('mage','frost','P1','Hands',1,280451,'Manaflare Gloves','Raid'),
  ('mage','frost','P1','Waist',1,278659,'Webwoven Sash','Khalith the Dreadspinner (Barrow Deeps)'),
  ('mage','frost','P1','Legs',1,280453,'Manaflare Pants','Raid'),
  ('mage','frost','P1','Feet',1,280452,'Manaflare Boots','Raid'),
  ('mage','frost','P1','Ring',1,272406,'Channeler''s Ring','Pix Xizzix (Stranglethorn Vale)'),
  ('mage','frost','P1','Ring',2,278395,'Band of the Bound Wyrm','Raid'),
  ('mage','frost','P1','Trinket',1,272438,'Weakness Analyzer','Pix Xizzix (Stranglethorn Vale)'),
  ('mage','frost','P1','Trinket',2,278304,'Prism of Duality','Anara Chillwind (Hyjal Summit)'),
  ('mage','frost','P1','Main Hand',1,944,'Elemental Mage Staff','World drop'),
  ('mage','frost','P1','Ranged',1,278226,'Wand of Forgotten Wails','Old Gloomlurker (Hyjal Summit)'),
  ('mage','frost','PRE','Head',1,226935,'Sorcerer''s Crown','Tier 0.5 quest'),
  ('mage','frost','PRE','Neck',1,22403,'Nacreous Shell Necklace','Cannon Master Willey (Stratholme)'),
  ('mage','frost','PRE','Shoulders',1,226936,'Sorcerer''s Mantle','Tier 0.5 quest'),
  ('mage','frost','PRE','Back',1,272411,'Arcanoweave Cloak','Pix Xizzix (Stranglethorn Vale)'),
  ('mage','frost','PRE','Chest',1,14152,'Robe of the Archmage','Tailoring'),
  ('mage','frost','PRE','Wrist',1,226929,'Sorcerer''s Bindings','Tier 0.5 quest'),
  ('mage','frost','PRE','Hands',1,226930,'Sorcerer''s Gauntlets','Tier 0.5 quest'),
  ('mage','frost','PRE','Waist',1,18405,'Belt of the Archmage','Tailoring'),
  ('mage','frost','PRE','Legs',1,226933,'Sorcerer''s Leggings','Tier 0.5 quest'),
  ('mage','frost','PRE','Feet',1,226931,'Sorcerer''s Sandals','Tier 0.5 quest'),
  ('mage','frost','PRE','Ring',1,272406,'Channeler''s Ring','Pix Xizzix (Stranglethorn Vale)'),
  ('mage','frost','PRE','Ring',2,12543,'Songstone of Ironforge','The Princess''s Surprise (Blackrock Depths)'),
  ('mage','frost','PRE','Trinket',1,13968,'Eye of the Beast','Quest (Blackrock Spire)'),
  ('mage','frost','PRE','Trinket',2,22268,'Draconic Infused Emblem','General Drakkisath (Blackrock Spire)'),
  ('mage','frost','PRE','Main Hand',1,944,'Elemental Mage Staff','World drop'),
  ('mage','frost','PRE','Ranged',1,19108,'Wand of Biting Cold','Alterac Valley quest'),
  ('mage','frost','BUDGET','Head',1,22267,'Spellweaver''s Turban','General Drakkisath (Blackrock Spire)'),
  ('mage','frost','BUDGET','Neck',1,22403,'Nacreous Shell Necklace','Cannon Master Willey (Stratholme)'),
  ('mage','frost','BUDGET','Shoulders',1,18681,'Burial Shawl','Scholomance'),
  ('mage','frost','BUDGET','Back',1,272411,'Arcanoweave Cloak','Pix Xizzix (Stranglethorn Vale)'),
  ('mage','frost','BUDGET','Chest',1,16688,'Magister''s Robes','General Drakkisath (Blackrock Spire)'),
  ('mage','frost','BUDGET','Wrist',1,16683,'Magister''s Bindings','Blackrock Spire'),
  ('mage','frost','BUDGET','Hands',1,13253,'Hands of Power','Quartermaster Zigris (Blackrock Spire)'),
  ('mage','frost','BUDGET','Waist',1,272393,'Magician''s Cord','Pix Xizzix (Stranglethorn Vale)'),
  ('mage','frost','BUDGET','Legs',1,16687,'Magister''s Leggings','Baron Rivendare (Stratholme)'),
  ('mage','frost','BUDGET','Feet',1,22231,'Kayser''s Boots of Precision','War Master Voone (Blackrock Spire)'),
  ('mage','frost','BUDGET','Ring',1,272406,'Channeler''s Ring','Pix Xizzix (Stranglethorn Vale)'),
  ('mage','frost','BUDGET','Ring',2,22339,'Rune Band of Wizardry','Lord Valthalak (Blackrock Spire)'),
  ('mage','frost','BUDGET','Trinket',1,13968,'Eye of the Beast','Quest (Blackrock Spire)'),
  ('mage','frost','BUDGET','Trinket',2,22268,'Draconic Infused Emblem','General Drakkisath (Blackrock Spire)'),
  ('mage','frost','BUDGET','Main Hand',1,13964,'Witchblade','Darkmaster Gandling (Scholomance)'),
  ('mage','frost','BUDGET','Off Hand',1,22253,'Tome of the Lost','General Drakkisath (Blackrock Spire)'),
  ('mage','frost','BUDGET','Ranged',1,13938,'Bonecreeper Stylus','Darkmaster Gandling (Scholomance)'),
  ('paladin','holy','PRE','Head',1,252561,'Living Crown','Leatherworking'),
  ('paladin','holy','PRE','Neck',1,18723,'Animated Chain Necklace','Ramstein the Gorger (Stratholme)'),
  ('paladin','holy','PRE','Shoulders',1,274247,'Premier Lamellar Shoulders','PvP vendor'),
  ('paladin','holy','PRE','Back',1,18510,'Hide of the Wild','Leatherworking'),
  ('paladin','holy','PRE','Chest',1,250601,'Breastplate of Salvation','Blacksmithing'),
  ('paladin','holy','PRE','Wrist',1,13969,'Loomguard Armbraces','Kirtonos the Herald (Scholomance)'),
  ('paladin','holy','PRE','Hands',1,274256,'Premier Lamellar Gauntlets','PvP vendor'),
  ('paladin','holy','PRE','Waist',1,14553,'Sash of Mercy','World drop'),
  ('paladin','holy','PRE','Legs',1,250600,'Martyr''s Legplates','Blacksmithing'),
  ('paladin','holy','PRE','Feet',1,13954,'Verdant Footpads','Stonespine (Stratholme)'),
  ('paladin','holy','PRE','Ring',1,22334,'Band of Mending','Stratholme'),
  ('paladin','holy','PRE','Ring',2,16058,'Fordring''s Seal','In Dreams quest'),
  ('paladin','holy','PRE','Trinket',1,272439,'Serenity Field','Pix Xizzix (Stranglethorn Vale)'),
  ('paladin','holy','PRE','Trinket',2,18472,'Royal Seal of Eldre''Thalas','Dire Maul quest'),
  ('paladin','holy','PRE','Main Hand',1,18717,'Hammer of the Grand Crusader','Stratholme'),
  ('paladin','holy','PRE','Relic',1,272436,'Libram of Economy','Pix Xizzix (Stranglethorn Vale)'),
  ('paladin','protection','PRE','Head',1,250599,'Stalwart Helm','Blacksmithing'),
  ('paladin','protection','PRE','Neck',1,275736,'Horn of Ve''han','Work Well Done quest'),
  ('paladin','protection','PRE','Shoulders',1,14552,'Stockade Pauldrons','World drop'),
  ('paladin','protection','PRE','Back',1,272411,'Arcanoweave Cloak','Pix Xizzix (Stranglethorn Vale)'),
  ('paladin','protection','PRE','Chest',1,226992,'Soulforge Chestguards','Tier 0.5 quest'),
  ('paladin','protection','PRE','Wrist',1,226985,'Soulforge Wristguards','Tier 0.5 quest'),
  ('paladin','protection','PRE','Hands',1,226990,'Soulforge Handguards','Tier 0.5 quest'),
  ('paladin','protection','PRE','Waist',1,250573,'Warder''s Waistguard','Blacksmithing'),
  ('paladin','protection','PRE','Waist',2,272404,'Vindicator''s Belt','Pix Xizzix (Stranglethorn Vale)'),
  ('paladin','protection','PRE','Legs',1,22753,'Sentinel''s Lamellar Legguards','Silverwing Sentinels (Exalted)'),
  ('paladin','protection','PRE','Feet',1,226974,'Soulforge Warboots','Tier 0.5 quest'),
  ('paladin','protection','PRE','Ring',1,19325,'Don Julio''s Band','Stormpike Guard (Exalted)'),
  ('paladin','protection','PRE','Ring',2,272409,'Ring of Awareness','Pix Xizzix (Stranglethorn Vale)'),
  ('paladin','protection','PRE','Trinket',1,14557,'The Lion Horn of Stormwind','World drop (BoE)'),
  ('paladin','protection','PRE','Trinket',2,272437,'Adaptive Combat Assistant','Pix Xizzix (Stranglethorn Vale)'),
  ('paladin','protection','PRE','Main Hand',1,22383,'Sageblade','Blacksmithing'),
  ('paladin','protection','PRE','Off Hand',1,19321,'The Immovable Object','Stormpike Guard (Exalted)'),
  ('paladin','protection','PRE','Relic',1,23203,'Libram of Fervor','World drop (BoE)'),
  ('paladin','retribution','PRE','Head',1,12640,'Lionheart Helm','Blacksmithing'),
  ('paladin','retribution','PRE','Head',2,250599,'Stalwart Helm','Blacksmithing'),
  ('paladin','retribution','PRE','Neck',1,22403,'Nacreous Shell Necklace','Cannon Master Willey (Stratholme)'),
  ('paladin','retribution','PRE','Neck',2,15411,'Mark of Fordring','In Dreams quest'),
  ('paladin','retribution','PRE','Neck',3,19491,'Amulet of the Darkmoon','Darkmoon Faire 1200 tickets'),
  ('paladin','retribution','PRE','Shoulders',1,226969,'Soulforge Spaulders','Tier 0.5 quest'),
  ('paladin','retribution','PRE','Back',1,272411,'Arcanoweave Cloak','Pix Xizzix (Stranglethorn Vale)'),
  ('paladin','retribution','PRE','Back',2,272414,'Howler''s Furs','Pix Xizzix (Stranglethorn Vale)'),
  ('paladin','retribution','PRE','Chest',1,252484,'Timbermaw Tunic','Leatherworking'),
  ('paladin','retribution','PRE','Chest',2,226973,'Soulforge Breastplate','Tier 0.5 quest'),
  ('paladin','retribution','PRE','Chest',3,252483,'Dawn Armor','Leatherworking'),
  ('paladin','retribution','PRE','Wrist',1,226970,'Soulforge Bracers','Tier 0.5 quest'),
  ('paladin','retribution','PRE','Hands',1,226975,'Soulforge Gauntlets','Tier 0.5 quest'),
  ('paladin','retribution','PRE','Hands',2,271940,'Theramore Gauntlets','Theramore Expeditionary Force (Exalted)'),
  ('paladin','retribution','PRE','Hands',3,280028,'Heartflame Gauntlets','Cinder or Vitrix'),
  ('paladin','retribution','PRE','Waist',1,226971,'Soulforge Belt','Tier 0.5 quest'),
  ('paladin','retribution','PRE','Waist',2,272404,'Vindicator''s Belt','Pix Xizzix (Stranglethorn Vale)'),
  ('paladin','retribution','PRE','Legs',1,252606,'Pristine Scorpid Leggings','Leatherworking'),
  ('paladin','retribution','PRE','Legs',2,252486,'Ironfeather Leggings','Leatherworking'),
  ('paladin','retribution','PRE','Feet',1,226974,'Soulforge Warboots','Tier 0.5 quest'),
  ('paladin','retribution','PRE','Feet',2,287033,'Furbolg Berserker''s Boots','Blackmaw Hold'),
  ('paladin','retribution','PRE','Ring',1,19325,'Don Julio''s Band','Stormpike Guard / Frostwolf Clan (Exalted)'),
  ('paladin','retribution','PRE','Ring',2,272406,'Channeler''s Ring','Pix Xizzix (Stranglethorn Vale)'),
  ('paladin','retribution','PRE','Trinket',1,22321,'Heart of Wyrmthalak','Overlord Wyrmthalak (Blackrock Spire)'),
  ('paladin','retribution','PRE','Trinket',2,13965,'Blackhand''s Breadth','For The Horde! quest'),
  ('paladin','retribution','PRE','Trinket',3,272438,'Weakness Analyzer','Pix Xizzix (Stranglethorn Vale)'),
  ('paladin','retribution','PRE','Trinket',4,11815,'Hand of Justice','Emperor Dagran Thaurissan (Blackrock Depths)'),
  ('paladin','retribution','PRE','Two-Hand',1,647,'Destiny','World drop (BoE)'),
  ('paladin','retribution','PRE','Two-Hand',2,9418,'Stoneslayer','Archaedas (Uldaman)'),
  ('paladin','retribution','PRE','Two-Hand',3,12592,'Blackblade of Shahram','General Drakkisath (Blackrock Spire)'),
  ('paladin','retribution','PRE','Relic',1,23203,'Libram of Fervor','World drop (BoE)'),
  ('paladin','retribution','BUDGET','Head',1,13404,'Mask of the Unforgiven','The Unforgiven (Stratholme)'),
  ('paladin','retribution','BUDGET','Head',2,22411,'Helm of the Executioner','Baron Rivendare (Stratholme)'),
  ('paladin','retribution','BUDGET','Waist',1,13959,'Omokk''s Girth Restrainer','Warlord''s Command quest'),
  ('paladin','retribution','BUDGET','Relic',1,272435,'Libram of Law','Pix Xizzix (Stranglethorn Vale)'),
  ('priest','discipline','PRE','Head',1,226947,'Virtuous Crown','Tier 0.5 quest'),
  ('priest','discipline','PRE','Head',2,14140,'Mooncloth Circlet','Tailoring'),
  ('priest','discipline','PRE','Head',3,16693,'Devout Crown','Darkmaster Gandling (Scholomance)'),
  ('priest','discipline','PRE','Shoulders',1,226951,'Virtuous Mantle','Tier 0.5 quest'),
  ('priest','discipline','PRE','Shoulders',2,22405,'Mantle of the Scarlet Crusade','Cannon Master Willey (Stratholme)'),
  ('priest','discipline','PRE','Shoulders',3,22234,'Mantle of Lost Hope','Lord Roccor (Blackrock Depths)'),
  ('priest','discipline','PRE','Back',1,18510,'Hide of the Wild','Leatherworking'),
  ('priest','discipline','PRE','Back',2,276072,'Soulwoven Drape','Vectus (Scholomance)'),
  ('priest','discipline','BUDGET','Back',1,272413,'Drape of Recovery','Pix Xizzix (Stranglethorn Vale)'),
  ('priest','discipline','PRE','Chest',1,14154,'Truefaith Vestments','Tailoring'),
  ('priest','discipline','PRE','Chest',2,226945,'Virtuous Robe','Tier 0.5 quest'),
  ('priest','discipline','BUDGET','Chest',1,13346,'Robes of the Exalted','Baron Rivendare (Stratholme)'),
  ('priest','discipline','PRE','Wrist',1,226949,'Virtuous Bracers','Tier 0.5 quest'),
  ('priest','discipline','PRE','Wrist',2,13958,'Wyrmthalak''s Shackles','Warlord''s Command quest'),
  ('priest','discipline','PRE','Wrist',3,254131,'Earthenweave Cuffs','Tailoring'),
  ('priest','discipline','PRE','Hands',1,226950,'Virtuous Mitts','Tier 0.5 quest'),
  ('priest','discipline','PRE','Hands',2,20717,'Desert Bloom Gloves','Silithus quest'),
  ('priest','discipline','PRE','Hands',3,12554,'Hands of the Exalted Herald','Princess Moira Bronzebeard (Blackrock Depths)'),
  ('priest','discipline','PRE','Waist',1,272394,'Penitent''s Cinch','Pix Xizzix (Stranglethorn Vale)'),
  ('priest','discipline','PRE','Waist',2,226948,'Virtuous Belt','Tier 0.5 quest'),
  ('priest','discipline','PRE','Waist',3,18327,'Whipvine Cord','Alzzin the Wildshaper (Dire Maul)'),
  ('priest','discipline','PRE','Legs',1,226946,'Virtuous Skirt','Tier 0.5 quest'),
  ('priest','discipline','PRE','Legs',2,11841,'Senior Designer''s Pantaloons','Fineous Darkvire (Blackrock Depths)'),
  ('priest','discipline','PRE','Legs',3,18386,'Padre''s Trousers','Illyanna Ravenoak (Dire Maul)'),
  ('priest','discipline','PRE','Feet',1,226952,'Virtuous Sandals','Tier 0.5 quest'),
  ('priest','discipline','PRE','Feet',2,13282,'Ogreseer Tower Boots','Spirestone Lord Magus (Blackrock Spire)'),
  ('priest','discipline','PRE','Feet',3,18507,'Boots of the Full Moon','Captain Kromcrush (Dire Maul)'),
  ('priest','discipline','PRE','Neck',1,1443,'Jeweled Amulet of Cainwyn','World drop'),
  ('priest','discipline','PRE','Neck',2,18723,'Animated Chain Necklace','Ramstein the Gorger (Stratholme)'),
  ('priest','discipline','PRE','Neck',3,19426,'Orb of the Darkmoon','Darkmoon Faire 1200 tickets'),
  ('priest','discipline','PRE','Ring',1,272407,'Blessed Band of Light','Pix Xizzix (Stranglethorn Vale)'),
  ('priest','discipline','PRE','Ring',2,16058,'Fordring''s Seal','In Dreams quest'),
  ('priest','discipline','PRE','Ring',3,13178,'Rosewine Circle','Urok Doomhowl (Blackrock Spire)'),
  ('priest','discipline','PRE','Trinket',1,18469,'Royal Seal of Eldre''Thalas','Dire Maul quest'),
  ('priest','discipline','PRE','Trinket',2,272439,'Serenity Field','Pix Xizzix (Stranglethorn Vale)'),
  ('priest','discipline','PRE','Trinket',3,19288,'Darkmoon Card: Blue Dragon','Darkmoon Beast Deck'),
  ('priest','discipline','PRE','Main Hand',1,13360,'Gift of the Elven Magi','Balnazzar (Stratholme)'),
  ('priest','discipline','PRE','Main Hand',2,18491,'Lorespinner','Dire Maul quest'),
  ('priest','discipline','PRE','Two-Hand',1,22394,'Staff of Metanoia','Jandice Barov (Scholomance)'),
  ('priest','discipline','PRE','Two-Hand',2,22406,'Redemption','Cannon Master Willey (Stratholme)'),
  ('priest','discipline','PRE','Off Hand',1,15805,'Penelope''s Rose','Scholomance quest'),
  ('priest','discipline','PRE','Off Hand',2,19312,'Lei of the Lifegiver','Stormpike Guard / Frostwolf Clan (Exalted)'),
  ('priest','discipline','PRE','Ranged',1,22254,'Wand of Eternal Light','Secret Safe (Blackrock Depths)'),
  ('priest','discipline','PRE','Ranged',2,18761,'Oblivion''s Touch','Death Knight Darkreaver (Scholomance)'),
  ('priest','holy','PRE','Head',1,226947,'Virtuous Crown','Tier 0.5 quest'),
  ('priest','holy','PRE','Head',2,14140,'Mooncloth Circlet','Tailoring'),
  ('priest','holy','PRE','Head',3,16693,'Devout Crown','Darkmaster Gandling (Scholomance)'),
  ('priest','holy','PRE','Shoulders',1,226951,'Virtuous Mantle','Tier 0.5 quest'),
  ('priest','holy','PRE','Shoulders',2,22405,'Mantle of the Scarlet Crusade','Cannon Master Willey (Stratholme)'),
  ('priest','holy','PRE','Shoulders',3,22234,'Mantle of Lost Hope','Lord Roccor (Blackrock Depths)'),
  ('priest','holy','PRE','Back',1,18510,'Hide of the Wild','Leatherworking'),
  ('priest','holy','PRE','Back',2,276072,'Soulwoven Drape','Vectus (Scholomance)'),
  ('priest','holy','BUDGET','Back',1,272413,'Drape of Recovery','Pix Xizzix (Stranglethorn Vale)'),
  ('priest','holy','PRE','Chest',1,14154,'Truefaith Vestments','Tailoring'),
  ('priest','holy','PRE','Chest',2,226945,'Virtuous Robe','Tier 0.5 quest'),
  ('priest','holy','BUDGET','Chest',1,13346,'Robes of the Exalted','Baron Rivendare (Stratholme)'),
  ('priest','holy','PRE','Wrist',1,226949,'Virtuous Bracers','Tier 0.5 quest'),
  ('priest','holy','PRE','Wrist',2,13958,'Wyrmthalak''s Shackles','Warlord''s Command quest'),
  ('priest','holy','PRE','Wrist',3,254131,'Earthenweave Cuffs','Tailoring'),
  ('priest','holy','PRE','Hands',1,226950,'Virtuous Mitts','Tier 0.5 quest'),
  ('priest','holy','PRE','Hands',2,20717,'Desert Bloom Gloves','Silithus quest'),
  ('priest','holy','PRE','Hands',3,12554,'Hands of the Exalted Herald','Princess Moira Bronzebeard (Blackrock Depths)'),
  ('priest','holy','PRE','Waist',1,272394,'Penitent''s Cinch','Pix Xizzix (Stranglethorn Vale)'),
  ('priest','holy','PRE','Waist',2,226948,'Virtuous Belt','Tier 0.5 quest'),
  ('priest','holy','PRE','Waist',3,18327,'Whipvine Cord','Alzzin the Wildshaper (Dire Maul)'),
  ('priest','holy','PRE','Legs',1,226946,'Virtuous Skirt','Tier 0.5 quest'),
  ('priest','holy','PRE','Legs',2,11841,'Senior Designer''s Pantaloons','Fineous Darkvire (Blackrock Depths)'),
  ('priest','holy','PRE','Legs',3,18386,'Padre''s Trousers','Illyanna Ravenoak (Dire Maul)'),
  ('priest','holy','PRE','Feet',1,226952,'Virtuous Sandals','Tier 0.5 quest'),
  ('priest','holy','PRE','Feet',2,13282,'Ogreseer Tower Boots','Spirestone Lord Magus (Blackrock Spire)'),
  ('priest','holy','PRE','Feet',3,18507,'Boots of the Full Moon','Captain Kromcrush (Dire Maul)'),
  ('priest','holy','PRE','Neck',1,1443,'Jeweled Amulet of Cainwyn','World drop'),
  ('priest','holy','PRE','Neck',2,18723,'Animated Chain Necklace','Ramstein the Gorger (Stratholme)'),
  ('priest','holy','PRE','Neck',3,19426,'Orb of the Darkmoon','Darkmoon Faire 1200 tickets'),
  ('priest','holy','PRE','Ring',1,272407,'Blessed Band of Light','Pix Xizzix (Stranglethorn Vale)'),
  ('priest','holy','PRE','Ring',2,16058,'Fordring''s Seal','In Dreams quest'),
  ('priest','holy','PRE','Ring',3,13178,'Rosewine Circle','Urok Doomhowl (Blackrock Spire)'),
  ('priest','holy','PRE','Trinket',1,18469,'Royal Seal of Eldre''Thalas','Dire Maul quest'),
  ('priest','holy','PRE','Trinket',2,272439,'Serenity Field','Pix Xizzix (Stranglethorn Vale)'),
  ('priest','holy','PRE','Trinket',3,19288,'Darkmoon Card: Blue Dragon','Darkmoon Beast Deck'),
  ('priest','holy','PRE','Main Hand',1,13360,'Gift of the Elven Magi','Balnazzar (Stratholme)'),
  ('priest','holy','PRE','Main Hand',2,18491,'Lorespinner','Dire Maul quest'),
  ('priest','holy','PRE','Two-Hand',1,22394,'Staff of Metanoia','Jandice Barov (Scholomance)'),
  ('priest','holy','PRE','Two-Hand',2,22406,'Redemption','Cannon Master Willey (Stratholme)'),
  ('priest','holy','PRE','Off Hand',1,15805,'Penelope''s Rose','Scholomance quest'),
  ('priest','holy','PRE','Off Hand',2,19312,'Lei of the Lifegiver','Stormpike Guard / Frostwolf Clan (Exalted)'),
  ('priest','holy','PRE','Ranged',1,22254,'Wand of Eternal Light','Secret Safe (Blackrock Depths)'),
  ('priest','holy','PRE','Ranged',2,18761,'Oblivion''s Touch','Death Knight Darkreaver (Scholomance)'),
  ('priest','shadow','P1','Head',1,279484,'Shawl of the Seventh Vision','Ancient of Decay (Hyjal Summit)'),
  ('priest','shadow','P1','Head',2,280924,'Crown of Conviction','Onyxia token'),
  ('priest','shadow','PRE','Head',1,22267,'Spellweaver''s Turban','General Drakkisath (Blackrock Spire)'),
  ('priest','shadow','PRE','Head',2,226957,'Virtuous Cowl','Tier 0.5 quest'),
  ('priest','shadow','P1','Shoulders',1,278441,'Dreamless Sky Epaulets','Raid'),
  ('priest','shadow','PRE','Shoulders',1,226955,'Virtuous Epaulets','Tier 0.5 quest'),
  ('priest','shadow','PRE','Shoulders',2,19050,'Mantle of the Timbermaw','Tailoring'),
  ('priest','shadow','BUDGET','Shoulders',1,18681,'Burial Shawl','Scholomance'),
  ('priest','shadow','P1','Back',1,278539,'Astral Veil','Vaelorian (Hyjal Summit)'),
  ('priest','shadow','PRE','Back',1,272411,'Arcanoweave Cloak','Pix Xizzix (Stranglethorn Vale)'),
  ('priest','shadow','BUDGET','Back',1,13386,'Archivist Cape','Archivist Galford (Stratholme)'),
  ('priest','shadow','P1','Chest',1,280919,'Garb of Conviction','Hyjal Summit token'),
  ('priest','shadow','PRE','Chest',1,14136,'Robe of Winter Night','Tailoring'),
  ('priest','shadow','BUDGET','Chest',1,280057,'Robes of Dark Summons','Impaan the Imprisoner (Blackmaw Hold)'),
  ('priest','shadow','PRE','Wrist',1,13409,'Tearfall Bracers','The Unforgiven (Stratholme)'),
  ('priest','shadow','PRE','Wrist',2,19596,'Dryad''s Wrist Bindings','Warsong Outriders (Exalted)'),
  ('priest','shadow','P1','Wrist',1,278210,'Moonwake Bands','Bandalar (Hyjal Summit)'),
  ('priest','shadow','PRE','Hands',1,14146,'Gloves of Spell Mastery','Tailoring'),
  ('priest','shadow','PRE','Hands',2,18407,'Felcloth Gloves','Tailoring'),
  ('priest','shadow','P1','Hands',1,280920,'Gloves of Conviction','Raid token'),
  ('priest','shadow','BUDGET','Hands',1,13253,'Hands of Power','Quartermaster Zigris (Blackrock Spire)'),
  ('priest','shadow','PRE','Waist',1,18405,'Belt of the Archmage','Tailoring'),
  ('priest','shadow','P1','Waist',1,278659,'Webwoven Sash','Khalith the Dreadspinner (Barrow Deeps)'),
  ('priest','shadow','P1','Waist',2,278428,'Cincture of Possession','Gharalis the Abyssal (Hyjal Summit)'),
  ('priest','shadow','BUDGET','Waist',1,11662,'Ban''thok Sash','Ok''thor the Breaker (Blackrock Depths)'),
  ('priest','shadow','P1','Legs',1,279495,'Leggings of Overwhelming Power','Well of Sorrow (Barrow Deeps)'),
  ('priest','shadow','P1','Legs',2,278389,'Wildweave Pants','Tracker Stillwind (Hyjal Summit)'),
  ('priest','shadow','PRE','Legs',1,22342,'Leggings of Torment','Lord Valthalak (Blackrock Spire)'),
  ('priest','shadow','BUDGET','Legs',1,13170,'Skyshroud Leggings','Highlord Omokk (Blackrock Spire)'),
  ('priest','shadow','P1','Feet',1,278463,'Shriekstep Slippers','Raid'),
  ('priest','shadow','P1','Feet',2,280921,'Treads of Conviction','Hyjal Summit token'),
  ('priest','shadow','PRE','Feet',1,226959,'Virtuous Slippers','Tier 0.5 quest'),
  ('priest','shadow','PRE','Feet',2,11822,'Omnicast Boots','Golem Lord Argelmach (Blackrock Depths)'),
  ('priest','shadow','P1','Neck',1,278495,'King''s Covenant','Raid'),
  ('priest','shadow','PRE','Neck',1,22403,'Nacreous Shell Necklace','Cannon Master Willey (Stratholme)'),
  ('priest','shadow','PRE','Neck',2,19426,'Orb of the Darkmoon','Darkmoon Faire 1200 tickets'),
  ('priest','shadow','P1','Ring',1,275982,'Warden''s Signet of Brilliance','The Watchers (Exalted)'),
  ('priest','shadow','P1','Ring',2,278395,'Band of the Bound Wyrm','Raid'),
  ('priest','shadow','PRE','Ring',1,21563,'Don Rodrigo''s Band','Stormpike Guard / Frostwolf Clan (Exalted)'),
  ('priest','shadow','PRE','Ring',2,12545,'Eye of Orgrimmar','The Princess Saved? quest'),
  ('priest','shadow','PRE','Trinket',1,272438,'Weakness Analyzer','Pix Xizzix (Stranglethorn Vale)'),
  ('priest','shadow','PRE','Trinket',2,13968,'Eye of the Beast','Blackrock Spire quest'),
  ('priest','shadow','P1','Trinket',1,291869,'Wild God''s Blessing','Valdrus Blackthorne (Hyjal Summit)'),
  ('priest','shadow','P1','Trinket',2,278304,'Prism of Duality','Anara Chillwind (Hyjal Summit)'),
  ('priest','shadow','P1','Main Hand',1,279513,'Dream''s Divide','Hyjal Summit (BoE)'),
  ('priest','shadow','P1','Main Hand',2,278454,'Astralthorn Dagger','Raid'),
  ('priest','shadow','PRE','Main Hand',1,18372,'Blade of the New Moon','Immol''thar (Dire Maul)'),
  ('priest','shadow','BUDGET','Main Hand',1,13964,'Witchblade','Darkmaster Gandling (Scholomance)'),
  ('rogue','assassination','PRE','Head',1,226829,'Darkmantle Cap','Tier 0.5 quest'),
  ('rogue','assassination','PRE','Head',2,13404,'Mask of the Unforgiven','The Unforgiven (Stratholme)'),
  ('rogue','assassination','PRE','Head',3,12587,'Eye of Rend','Warchief Rend Blackhand (Blackrock Spire)'),
  ('rogue','assassination','PRE','Neck',1,15411,'Mark of Fordring','In Dreams quest'),
  ('rogue','assassination','PRE','Neck',2,22150,'Beads of Ogre Might','Falrin''s Vendetta quest'),
  ('rogue','assassination','PRE','Neck',3,22340,'Pendant of Celerity','Lord Valthalak (Blackrock Spire)'),
  ('rogue','assassination','PRE','Shoulders',1,22008,'Darkmantle Spaulders','Tier 0.5 quest'),
  ('rogue','assassination','PRE','Shoulders',2,12927,'Truestrike Shoulders','Pyroguard Emberseer (Blackrock Spire)'),
  ('rogue','assassination','PRE','Back',1,272414,'Howler''s Furs','Pix Xizzix (Stranglethorn Vale)'),
  ('rogue','assassination','PRE','Back',2,13340,'Cape of the Black Baron','Baron Rivendare (Stratholme)'),
  ('rogue','assassination','PRE','Back',3,11626,'Blackveil Cape','High Interrogator Gerstahn (Blackrock Depths)'),
  ('rogue','assassination','PRE','Chest',1,252483,'Dawn Armor','Leatherworking'),
  ('rogue','assassination','PRE','Chest',2,252484,'Timbermaw Tunic','Leatherworking'),
  ('rogue','assassination','PRE','Chest',3,226825,'Darkmantle Tunic','Tier 0.5 quest'),
  ('rogue','assassination','PRE','Wrist',1,18375,'Bracers of the Eclipse','Prince Tortheldrin (Dire Maul)'),
  ('rogue','assassination','PRE','Wrist',2,226830,'Darkmantle Bracers','Tier 0.5 quest'),
  ('rogue','assassination','PRE','Wrist',3,13120,'Deepfury Bracers','World drop'),
  ('rogue','assassination','PRE','Hands',1,15063,'Devilsaur Gauntlets','Leatherworking'),
  ('rogue','assassination','PRE','Hands',2,226828,'Darkmantle Grips','Tier 0.5 quest'),
  ('rogue','assassination','PRE','Hands',3,21278,'Stormshroud Gloves','Leatherworking'),
  ('rogue','assassination','PRE','Waist',1,272395,'Assassin''s Waistguard','Pix Xizzix (Stranglethorn Vale)'),
  ('rogue','assassination','PRE','Waist',2,20045,'Highlander''s Leather Girdle','League of Arathor / Defilers (Honored)'),
  ('rogue','assassination','PRE','Waist',3,22002,'Darkmantle Belt','Tier 0.5 quest'),
  ('rogue','assassination','PRE','Legs',1,15062,'Devilsaur Leggings','Leatherworking'),
  ('rogue','assassination','PRE','Legs',2,226827,'Darkmantle Pants','Tier 0.5 quest'),
  ('rogue','assassination','PRE','Legs',3,15057,'Stormshroud Pants','Leatherworking'),
  ('rogue','assassination','PRE','Feet',1,226831,'Darkmantle Footpads','Tier 0.5 quest'),
  ('rogue','assassination','PRE','Feet',2,12553,'Swiftwalker Boots','Princess Moira Bronzebeard (Blackrock Depths)'),
  ('rogue','assassination','PRE','Feet',3,16711,'Shadowcraft Boots','Rattlegore (Scholomance)'),
  ('rogue','assassination','PRE','Ring',1,19325,'Don Julio''s Band','Stormpike Guard / Frostwolf Clan (Exalted)'),
  ('rogue','assassination','PRE','Ring',2,272408,'Cutthroat''s Signet','Pix Xizzix (Stranglethorn Vale)'),
  ('rogue','assassination','PRE','Ring',3,17713,'Blackstone Ring','Princess Theradras (Maraudon)'),
  ('rogue','assassination','PRE','Trinket',1,22321,'Heart of Wyrmthalak','Overlord Wyrmthalak (Blackrock Spire)'),
  ('rogue','assassination','PRE','Trinket',2,260205,'Highborne Research Tablet','Azshara quest'),
  ('rogue','assassination','PRE','Trinket',3,11815,'Hand of Justice','Emperor Dagran Thaurissan (Blackrock Depths)'),
  ('rogue','assassination','PRE','Main Hand',1,1728,'Teebu''s Blazing Longsword','World drop'),
  ('rogue','assassination','PRE','Main Hand',2,22384,'Persuader','Blacksmithing'),
  ('rogue','assassination','PRE','Main Hand',3,11684,'Ironfoe','Emperor Dagran Thaurissan (Blackrock Depths)'),
  ('rogue','assassination','PRE','Off Hand',1,871,'Flurry Axe','World drop'),
  ('rogue','assassination','PRE','Off Hand',2,12590,'Felstriker','Warchief Rend Blackhand (Blackrock Spire)'),
  ('rogue','assassination','PRE','Off Hand',3,13368,'Bonescraper','Baron Rivendare (Stratholme)'),
  ('rogue','assassination','PRE','Ranged',1,18323,'Satyr''s Bow','Zevrim Thornhoof (Dire Maul)'),
  ('rogue','assassination','PRE','Ranged',2,12651,'Blackcrow','Shadow Hunter Vosh''gajin (Blackrock Spire)'),
  ('rogue','combat','PRE','Head',1,226829,'Darkmantle Cap','Tier 0.5 quest'),
  ('rogue','combat','PRE','Head',2,13404,'Mask of the Unforgiven','The Unforgiven (Stratholme)'),
  ('rogue','combat','PRE','Head',3,12587,'Eye of Rend','Warchief Rend Blackhand (Blackrock Spire)'),
  ('rogue','combat','PRE','Neck',1,15411,'Mark of Fordring','In Dreams quest'),
  ('rogue','combat','PRE','Neck',2,22150,'Beads of Ogre Might','Falrin''s Vendetta quest'),
  ('rogue','combat','PRE','Neck',3,22340,'Pendant of Celerity','Lord Valthalak (Blackrock Spire)'),
  ('rogue','combat','PRE','Shoulders',1,22008,'Darkmantle Spaulders','Tier 0.5 quest'),
  ('rogue','combat','PRE','Shoulders',2,12927,'Truestrike Shoulders','Pyroguard Emberseer (Blackrock Spire)'),
  ('rogue','combat','PRE','Back',1,272414,'Howler''s Furs','Pix Xizzix (Stranglethorn Vale)'),
  ('rogue','combat','PRE','Back',2,13340,'Cape of the Black Baron','Baron Rivendare (Stratholme)'),
  ('rogue','combat','PRE','Back',3,11626,'Blackveil Cape','High Interrogator Gerstahn (Blackrock Depths)'),
  ('rogue','combat','PRE','Chest',1,252483,'Dawn Armor','Leatherworking'),
  ('rogue','combat','PRE','Chest',2,252484,'Timbermaw Tunic','Leatherworking'),
  ('rogue','combat','PRE','Chest',3,226825,'Darkmantle Tunic','Tier 0.5 quest'),
  ('rogue','combat','PRE','Wrist',1,18375,'Bracers of the Eclipse','Prince Tortheldrin (Dire Maul)'),
  ('rogue','combat','PRE','Wrist',2,226830,'Darkmantle Bracers','Tier 0.5 quest'),
  ('rogue','combat','PRE','Wrist',3,13120,'Deepfury Bracers','World drop'),
  ('rogue','combat','PRE','Hands',1,15063,'Devilsaur Gauntlets','Leatherworking'),
  ('rogue','combat','PRE','Hands',2,226828,'Darkmantle Grips','Tier 0.5 quest'),
  ('rogue','combat','PRE','Hands',3,21278,'Stormshroud Gloves','Leatherworking'),
  ('rogue','combat','PRE','Waist',1,272395,'Assassin''s Waistguard','Pix Xizzix (Stranglethorn Vale)'),
  ('rogue','combat','PRE','Waist',2,20045,'Highlander''s Leather Girdle','League of Arathor / Defilers (Honored)'),
  ('rogue','combat','PRE','Waist',3,22002,'Darkmantle Belt','Tier 0.5 quest'),
  ('rogue','combat','PRE','Legs',1,15062,'Devilsaur Leggings','Leatherworking'),
  ('rogue','combat','PRE','Legs',2,226827,'Darkmantle Pants','Tier 0.5 quest'),
  ('rogue','combat','PRE','Legs',3,15057,'Stormshroud Pants','Leatherworking'),
  ('rogue','combat','PRE','Feet',1,226831,'Darkmantle Footpads','Tier 0.5 quest'),
  ('rogue','combat','PRE','Feet',2,12553,'Swiftwalker Boots','Princess Moira Bronzebeard (Blackrock Depths)'),
  ('rogue','combat','PRE','Feet',3,16711,'Shadowcraft Boots','Rattlegore (Scholomance)'),
  ('rogue','combat','PRE','Ring',1,19325,'Don Julio''s Band','Stormpike Guard / Frostwolf Clan (Exalted)'),
  ('rogue','combat','PRE','Ring',2,272408,'Cutthroat''s Signet','Pix Xizzix (Stranglethorn Vale)'),
  ('rogue','combat','PRE','Ring',3,17713,'Blackstone Ring','Princess Theradras (Maraudon)'),
  ('rogue','combat','PRE','Trinket',1,22321,'Heart of Wyrmthalak','Overlord Wyrmthalak (Blackrock Spire)'),
  ('rogue','combat','PRE','Trinket',2,260205,'Highborne Research Tablet','Azshara quest'),
  ('rogue','combat','PRE','Trinket',3,11815,'Hand of Justice','Emperor Dagran Thaurissan (Blackrock Depths)'),
  ('rogue','combat','PRE','Main Hand',1,1728,'Teebu''s Blazing Longsword','World drop'),
  ('rogue','combat','PRE','Main Hand',2,22384,'Persuader','Blacksmithing'),
  ('rogue','combat','PRE','Main Hand',3,11684,'Ironfoe','Emperor Dagran Thaurissan (Blackrock Depths)'),
  ('rogue','combat','PRE','Off Hand',1,871,'Flurry Axe','World drop'),
  ('rogue','combat','PRE','Off Hand',2,12590,'Felstriker','Warchief Rend Blackhand (Blackrock Spire)'),
  ('rogue','combat','PRE','Off Hand',3,13368,'Bonescraper','Baron Rivendare (Stratholme)'),
  ('rogue','combat','PRE','Ranged',1,18323,'Satyr''s Bow','Zevrim Thornhoof (Dire Maul)'),
  ('rogue','combat','PRE','Ranged',2,12651,'Blackcrow','Shadow Hunter Vosh''gajin (Blackrock Spire)'),
  ('rogue','subtlety','PRE','Head',1,226829,'Darkmantle Cap','Tier 0.5 quest'),
  ('rogue','subtlety','PRE','Head',2,13404,'Mask of the Unforgiven','The Unforgiven (Stratholme)'),
  ('rogue','subtlety','PRE','Head',3,12587,'Eye of Rend','Warchief Rend Blackhand (Blackrock Spire)'),
  ('rogue','subtlety','PRE','Neck',1,15411,'Mark of Fordring','In Dreams quest'),
  ('rogue','subtlety','PRE','Neck',2,22150,'Beads of Ogre Might','Falrin''s Vendetta quest'),
  ('rogue','subtlety','PRE','Neck',3,22340,'Pendant of Celerity','Lord Valthalak (Blackrock Spire)'),
  ('rogue','subtlety','PRE','Shoulders',1,22008,'Darkmantle Spaulders','Tier 0.5 quest'),
  ('rogue','subtlety','PRE','Shoulders',2,12927,'Truestrike Shoulders','Pyroguard Emberseer (Blackrock Spire)'),
  ('rogue','subtlety','PRE','Back',1,272414,'Howler''s Furs','Pix Xizzix (Stranglethorn Vale)'),
  ('rogue','subtlety','PRE','Back',2,13340,'Cape of the Black Baron','Baron Rivendare (Stratholme)'),
  ('rogue','subtlety','PRE','Back',3,11626,'Blackveil Cape','High Interrogator Gerstahn (Blackrock Depths)'),
  ('rogue','subtlety','PRE','Chest',1,252483,'Dawn Armor','Leatherworking'),
  ('rogue','subtlety','PRE','Chest',2,252484,'Timbermaw Tunic','Leatherworking'),
  ('rogue','subtlety','PRE','Chest',3,226825,'Darkmantle Tunic','Tier 0.5 quest'),
  ('rogue','subtlety','PRE','Wrist',1,18375,'Bracers of the Eclipse','Prince Tortheldrin (Dire Maul)'),
  ('rogue','subtlety','PRE','Wrist',2,226830,'Darkmantle Bracers','Tier 0.5 quest'),
  ('rogue','subtlety','PRE','Wrist',3,13120,'Deepfury Bracers','World drop'),
  ('rogue','subtlety','PRE','Hands',1,15063,'Devilsaur Gauntlets','Leatherworking'),
  ('rogue','subtlety','PRE','Hands',2,226828,'Darkmantle Grips','Tier 0.5 quest'),
  ('rogue','subtlety','PRE','Hands',3,21278,'Stormshroud Gloves','Leatherworking'),
  ('rogue','subtlety','PRE','Waist',1,272395,'Assassin''s Waistguard','Pix Xizzix (Stranglethorn Vale)'),
  ('rogue','subtlety','PRE','Waist',2,20045,'Highlander''s Leather Girdle','League of Arathor / Defilers (Honored)'),
  ('rogue','subtlety','PRE','Waist',3,22002,'Darkmantle Belt','Tier 0.5 quest'),
  ('rogue','subtlety','PRE','Legs',1,15062,'Devilsaur Leggings','Leatherworking'),
  ('rogue','subtlety','PRE','Legs',2,226827,'Darkmantle Pants','Tier 0.5 quest'),
  ('rogue','subtlety','PRE','Legs',3,15057,'Stormshroud Pants','Leatherworking'),
  ('rogue','subtlety','PRE','Feet',1,226831,'Darkmantle Footpads','Tier 0.5 quest'),
  ('rogue','subtlety','PRE','Feet',2,12553,'Swiftwalker Boots','Princess Moira Bronzebeard (Blackrock Depths)'),
  ('rogue','subtlety','PRE','Feet',3,16711,'Shadowcraft Boots','Rattlegore (Scholomance)'),
  ('rogue','subtlety','PRE','Ring',1,19325,'Don Julio''s Band','Stormpike Guard / Frostwolf Clan (Exalted)'),
  ('rogue','subtlety','PRE','Ring',2,272408,'Cutthroat''s Signet','Pix Xizzix (Stranglethorn Vale)'),
  ('rogue','subtlety','PRE','Ring',3,17713,'Blackstone Ring','Princess Theradras (Maraudon)'),
  ('rogue','subtlety','PRE','Trinket',1,22321,'Heart of Wyrmthalak','Overlord Wyrmthalak (Blackrock Spire)'),
  ('rogue','subtlety','PRE','Trinket',2,260205,'Highborne Research Tablet','Azshara quest'),
  ('rogue','subtlety','PRE','Trinket',3,11815,'Hand of Justice','Emperor Dagran Thaurissan (Blackrock Depths)'),
  ('rogue','subtlety','PRE','Main Hand',1,1728,'Teebu''s Blazing Longsword','World drop'),
  ('rogue','subtlety','PRE','Main Hand',2,22384,'Persuader','Blacksmithing'),
  ('rogue','subtlety','PRE','Main Hand',3,11684,'Ironfoe','Emperor Dagran Thaurissan (Blackrock Depths)'),
  ('rogue','subtlety','PRE','Off Hand',1,871,'Flurry Axe','World drop'),
  ('rogue','subtlety','PRE','Off Hand',2,12590,'Felstriker','Warchief Rend Blackhand (Blackrock Spire)'),
  ('rogue','subtlety','PRE','Off Hand',3,13368,'Bonescraper','Baron Rivendare (Stratholme)'),
  ('rogue','subtlety','PRE','Ranged',1,18323,'Satyr''s Bow','Zevrim Thornhoof (Dire Maul)'),
  ('rogue','subtlety','PRE','Ranged',2,12651,'Blackcrow','Shadow Hunter Vosh''gajin (Blackrock Spire)'),
  ('shaman','elemental','P1','Head',1,280963,'Spiritcaller Headdress','Raid'),
  ('shaman','elemental','PRE','Head',1,22267,'Spellweaver''s Turban','General Drakkisath (Blackrock Spire)'),
  ('shaman','elemental','PRE','Head',2,227002,'Coif of The Five Thunders','Tier 0.5 quest'),
  ('shaman','elemental','P1','Shoulders',1,278959,'Skyhowl Spaulder','Raid'),
  ('shaman','elemental','PRE','Shoulders',1,19050,'Mantle of the Timbermaw','Tailoring'),
  ('shaman','elemental','PRE','Shoulders',2,227003,'Pauldrons of The Five Thunders','Tier 0.5 quest'),
  ('shaman','elemental','P1','Back',1,278539,'Astral Veil','Vaelorian (Hyjal Summit)'),
  ('shaman','elemental','PRE','Back',1,272411,'Arcanoweave Cloak','Pix Xizzix (Stranglethorn Vale)'),
  ('shaman','elemental','PRE','Chest',1,280057,'Robes of Dark Summons','Impaan the Imprisoner (Blackmaw Hold)'),
  ('shaman','elemental','PRE','Chest',2,227004,'Vest of The Five Thunders','Tier 0.5 quest'),
  ('shaman','elemental','P1','Wrist',1,278542,'Dreamsap Wristguards','Elder Minderel (Hyjal Summit)'),
  ('shaman','elemental','PRE','Wrist',1,19595,'Dryad''s Wrist Bindings','Warsong Outriders (Exalted)'),
  ('shaman','elemental','PRE','Wrist',2,227001,'Bindings of The Five Thunders','Tier 0.5 quest'),
  ('shaman','elemental','P1','Hands',1,280958,'Spiritcaller Gloves','Raid'),
  ('shaman','elemental','PRE','Hands',1,20133,'Skyfury Gauntlets','The Darkreaver Menace quest'),
  ('shaman','elemental','PRE','Hands',2,227006,'Gauntlets of The Five Thunders','Tier 0.5 quest'),
  ('shaman','elemental','P1','Waist',1,278320,'Waistband of Ala''ro','Raid'),
  ('shaman','elemental','PRE','Waist',1,18405,'Belt of the Archmage','Tailoring'),
  ('shaman','elemental','PRE','Waist',2,227008,'Cord of The Five Thunders','Tier 0.5 quest'),
  ('shaman','elemental','PRE','Legs',1,252486,'Ironfeather Leggings','Leatherworking'),
  ('shaman','elemental','PRE','Legs',2,227005,'Kilt of The Five Thunders','Tier 0.5 quest'),
  ('shaman','elemental','P1','Feet',1,278301,'Phasewalkers','Raid'),
  ('shaman','elemental','PRE','Feet',1,22240,'Greaves of Withering Despair','High Interrogator Gerstahn (Blackrock Depths)'),
  ('shaman','elemental','PRE','Feet',2,227007,'Slippers of The Five Thunders','Tier 0.5 quest'),
  ('shaman','elemental','P1','Neck',1,278495,'King''s Covenant','Raid'),
  ('shaman','elemental','PRE','Neck',1,22403,'Nacreous Shell Necklace','Cannon Master Willey (Stratholme)'),
  ('shaman','elemental','P1','Ring',1,278395,'Band of the Bound Wyrm','Raid'),
  ('shaman','elemental','P1','Ring',2,275982,'Warden''s Signet of Brilliance','The Watchers (Exalted)'),
  ('shaman','elemental','PRE','Ring',1,22339,'Rune Band of Wizardry','Lord Valthalak (Blackrock Spire)'),
  ('shaman','elemental','PRE','Ring',2,272406,'Channeler''s Ring','Pix Xizzix (Stranglethorn Vale)'),
  ('shaman','elemental','P1','Trinket',1,278304,'Prism of Duality','Anara Chillwind (Hyjal Summit)'),
  ('shaman','elemental','PRE','Trinket',1,272438,'Weakness Analyzer','Pix Xizzix (Stranglethorn Vale)'),
  ('shaman','elemental','PRE','Trinket',2,18471,'Royal Seal of Eldre''Thalas','Dire Maul quest'),
  ('shaman','elemental','P1','Main Hand',1,272683,'Premier High Warlord''s Spellblade','PvP vendor'),
  ('shaman','elemental','PRE','Main Hand',1,13964,'Witchblade','Darkmaster Gandling (Scholomance)'),
  ('shaman','elemental','PRE','Two-Hand',1,13937,'Headmaster''s Charge','Darkmaster Gandling (Scholomance)'),
  ('shaman','elemental','P1','Off Hand',1,278658,'Crystalline Rampart','Raid'),
  ('shaman','elemental','PRE','Off Hand',1,19315,'Therazane''s Touch','Alterac Valley (Exalted)'),
  ('shaman','elemental','PRE','Off Hand',2,18316,'Obsidian Bauble','Pusillin (Dire Maul)'),
  ('shaman','elemental','PRE','Relic',1,23199,'Totem of the Storm','World drop'),
  ('shaman','elemental','PRE','Relic',2,228176,'Totem of Thunder','Enchanting'),
  ('shaman','elemental','PRE','Relic',3,272433,'Burning Totem','Pix Xizzix (Stranglethorn Vale)'),
  ('shaman','enhancement','PRE','Head',1,227021,'Face of The Five Thunders','Tier 0.5 quest'),
  ('shaman','enhancement','PRE','Head',2,252605,'Black Dragonscale Helm','Leatherworking'),
  ('shaman','enhancement','PRE','Head',3,20134,'Skyfury Helm','The Darkreaver Menace quest'),
  ('shaman','enhancement','PRE','Shoulders',1,227003,'Pauldrons of The Five Thunders','Tier 0.5 quest'),
  ('shaman','enhancement','PRE','Shoulders',2,14503,'Death''s Clutch','Ras Frostwhisper (Scholomance)'),
  ('shaman','enhancement','PRE','Back',1,272411,'Arcanoweave Cloak','Pix Xizzix (Stranglethorn Vale)'),
  ('shaman','enhancement','PRE','Back',2,272414,'Howler''s Furs','Pix Xizzix (Stranglethorn Vale)'),
  ('shaman','enhancement','PRE','Back',3,13340,'Cape of the Black Baron','Baron Rivendare (Stratholme)'),
  ('shaman','enhancement','PRE','Chest',1,227024,'Chain of The Five Thunders','Tier 0.5 quest'),
  ('shaman','enhancement','PRE','Chest',2,252484,'Timbermaw Tunic','Leatherworking'),
  ('shaman','enhancement','PRE','Wrist',1,227017,'Bands of The Five Thunders','Tier 0.5 quest'),
  ('shaman','enhancement','PRE','Wrist',2,12966,'Blackmist Armguards','The Beast (Blackrock Spire)'),
  ('shaman','enhancement','PRE','Hands',1,227006,'Gauntlets of The Five Thunders','Tier 0.5 quest'),
  ('shaman','enhancement','PRE','Hands',2,14615,'Bloodmail Gauntlets','Scholomance'),
  ('shaman','enhancement','PRE','Hands',3,20133,'Skyfury Gauntlets','The Darkreaver Menace quest'),
  ('shaman','enhancement','PRE','Waist',1,227018,'Girdle of The Five Thunders','Tier 0.5 quest'),
  ('shaman','enhancement','PRE','Waist',2,272410,'Windseeker''s Belt','Pix Xizzix (Stranglethorn Vale)'),
  ('shaman','enhancement','PRE','Legs',1,252486,'Ironfeather Leggings','Leatherworking'),
  ('shaman','enhancement','PRE','Legs',2,252606,'Pristine Scorpid Leggings','Leatherworking'),
  ('shaman','enhancement','PRE','Legs',3,14612,'Bloodmail Legguards','Scholomance'),
  ('shaman','enhancement','PRE','Feet',1,14616,'Bloodmail Boots','Scholomance'),
  ('shaman','enhancement','PRE','Feet',2,227023,'Treads of The Five Thunders','Tier 0.5 quest'),
  ('shaman','enhancement','PRE','Neck',1,22403,'Nacreous Shell Necklace','Cannon Master Willey (Stratholme)'),
  ('shaman','enhancement','PRE','Neck',2,22150,'Beads of Ogre Might','Falrin''s Vendetta quest'),
  ('shaman','enhancement','PRE','Neck',3,15411,'Mark of Fordring','In Dreams quest'),
  ('shaman','enhancement','PRE','Ring',1,19325,'Don Julio''s Band','Stormpike Guard / Frostwolf Clan (Exalted)'),
  ('shaman','enhancement','PRE','Ring',2,272406,'Channeler''s Ring','Pix Xizzix (Stranglethorn Vale)'),
  ('shaman','enhancement','PRE','Ring',3,17713,'Blackstone Ring','Princess Theradras (Maraudon)'),
  ('shaman','enhancement','PRE','Trinket',1,13965,'Blackhand''s Breadth','Blackrock Spire quest'),
  ('shaman','enhancement','PRE','Trinket',2,22321,'Heart of Wyrmthalak','Overlord Wyrmthalak (Blackrock Spire)'),
  ('shaman','enhancement','PRE','Trinket',3,11815,'Hand of Justice','Emperor Dagran Thaurissan (Blackrock Depths)'),
  ('shaman','enhancement','PRE','Two-Hand',1,19323,'The Unstoppable Force','Alterac Valley (Exalted)'),
  ('shaman','enhancement','PRE','Two-Hand',2,1263,'Brain Hacker','World drop'),
  ('shaman','enhancement','PRE','Two-Hand',3,280056,'Flameslash Crescent','Impaan the Imprisoner (Blackmaw Hold)'),
  ('shaman','enhancement','PRE','Relic',1,272432,'Totem of the Maelstrom','Pix Xizzix (Stranglethorn Vale)'),
  ('shaman','enhancement','PRE','Relic',2,23199,'Totem of the Storm','World drop'),
  ('shaman','enhancement','PRE','Relic',3,22395,'Totem of Rage','Magmus (Blackrock Depths)'),
  ('shaman','restoration','PRE','Head',1,252561,'Living Crown','Leatherworking'),
  ('shaman','restoration','PRE','Head',2,227013,'Crown of The Five Thunders','Tier 0.5 quest'),
  ('shaman','restoration','PRE','Head',3,14140,'Mooncloth Circlet','Tailoring'),
  ('shaman','restoration','PRE','Shoulders',1,274222,'Premier Linkmail Pauldrons','PvP vendor'),
  ('shaman','restoration','PRE','Shoulders',2,22405,'Mantle of the Scarlet Crusade','Cannon Master Willey (Stratholme)'),
  ('shaman','restoration','PRE','Shoulders',3,227011,'Mantle of The Five Thunders','Tier 0.5 quest'),
  ('shaman','restoration','PRE','Back',1,18510,'Hide of the Wild','Leatherworking'),
  ('shaman','restoration','PRE','Back',2,272413,'Drape of Recovery','Pix Xizzix (Stranglethorn Vale)'),
  ('shaman','restoration','PRE','Back',3,18389,'Cloak of the Cosmos','Immol''thar (Dire Maul)'),
  ('shaman','restoration','PRE','Chest',1,13346,'Robes of the Exalted','Baron Rivendare (Stratholme)'),
  ('shaman','restoration','PRE','Chest',2,227016,'Tunic of The Five Thunders','Tier 0.5 quest'),
  ('shaman','restoration','PRE','Chest',3,12462,'Embrace of the Wind Serpent','Shade of Hakkar (Sunken Temple)'),
  ('shaman','restoration','PRE','Wrist',1,13969,'Loomguard Armbraces','Kirtonos the Herald (Scholomance)'),
  ('shaman','restoration','PRE','Wrist',2,227009,'Bracers of The Five Thunders','Tier 0.5 quest'),
  ('shaman','restoration','PRE','Wrist',3,18525,'Bracers of Prosperity','King Gordok (Dire Maul)'),
  ('shaman','restoration','PRE','Hands',1,12554,'Hands of the Exalted Herald','Princess Moira Bronzebeard (Blackrock Depths)'),
  ('shaman','restoration','PRE','Hands',2,227014,'Grasp of The Five Thunders','Tier 0.5 quest'),
  ('shaman','restoration','PRE','Hands',3,20133,'Skyfury Gauntlets','The Darkreaver Menace quest'),
  ('shaman','restoration','PRE','Waist',1,14553,'Sash of Mercy','World drop'),
  ('shaman','restoration','PRE','Waist',2,227010,'Sash of The Five Thunders','Tier 0.5 quest'),
  ('shaman','restoration','PRE','Waist',3,18391,'Eyestalk Cord','Immol''thar (Dire Maul)'),
  ('shaman','restoration','PRE','Legs',1,18386,'Padre''s Trousers','Illyanna Ravenoak (Dire Maul)'),
  ('shaman','restoration','PRE','Legs',2,227012,'Leggings of The Five Thunders','Tier 0.5 quest'),
  ('shaman','restoration','PRE','Legs',3,18390,'Tanglemoss Leggings','Tendris Warpwood (Dire Maul)'),
  ('shaman','restoration','PRE','Feet',1,274217,'Premier Linkmail Walkers','PvP vendor'),
  ('shaman','restoration','PRE','Feet',2,227015,'Greaves of The Five Thunders','Tier 0.5 quest'),
  ('shaman','restoration','PRE','Feet',3,18507,'Boots of the Full Moon','Captain Kromcrush (Dire Maul)'),
  ('shaman','restoration','PRE','Neck',1,18723,'Animated Chain Necklace','Ramstein the Gorger (Stratholme)'),
  ('shaman','restoration','PRE','Neck',2,13960,'Heart of the Fiend','Kirtonos the Herald (Scholomance)'),
  ('shaman','restoration','PRE','Ring',1,16058,'Fordring''s Seal','In Dreams quest'),
  ('shaman','restoration','PRE','Ring',2,22334,'Band of Mending','Stratholme'),
  ('shaman','restoration','PRE','Ring',3,272407,'Blessed Band of Light','Pix Xizzix (Stranglethorn Vale)'),
  ('shaman','restoration','PRE','Trinket',1,272439,'Serenity Field','Pix Xizzix (Stranglethorn Vale)'),
  ('shaman','restoration','PRE','Trinket',2,11819,'Second Wind','Golem Lord Argelmach (Blackrock Depths)'),
  ('shaman','restoration','PRE','Trinket',3,11832,'Burst of Knowledge','Ambassador Flamelash (Blackrock Depths)'),
  ('shaman','restoration','PRE','Main Hand',1,13360,'Gift of the Elven Magi','Stratholme'),
  ('shaman','restoration','PRE','Main Hand',2,18491,'Lorespinner','Dire Maul quest'),
  ('shaman','restoration','PRE','Off Hand',1,19312,'Lei of the Lifegiver','Alterac Valley (Exalted)'),
  ('shaman','restoration','PRE','Off Hand',2,15805,'Penelope''s Rose','Scholomance quest'),
  ('shaman','restoration','PRE','Relic',1,249398,'Polished Driftwood Icon','Enchanting'),
  ('shaman','restoration','PRE','Relic',2,23200,'Totem of Sustaining','Scholomance'),
  ('shaman','restoration','PRE','Relic',3,272431,'Tidal Totem','Pix Xizzix (Stranglethorn Vale)'),
  ('warlock','affliction','PRE','Head',1,22267,'Spellweaver''s Turban','General Drakkisath (Blackrock Spire)'),
  ('warlock','affliction','PRE','Head',2,18727,'Crimson Felt Hat','Magistrate Barthilas (Stratholme)'),
  ('warlock','affliction','PRE','Head',3,10250,'Master''s Hat of Magic','World drop'),
  ('warlock','affliction','PRE','Neck',1,19426,'Orb of the Darkmoon','Darkmoon Faire 1200 tickets'),
  ('warlock','affliction','PRE','Neck',2,22403,'Nacreous Shell Necklace','Cannon Master Willey (Stratholme)'),
  ('warlock','affliction','PRE','Neck',3,22149,'Beads of Ogre Mojo','Falrin''s Vendetta quest'),
  ('warlock','affliction','PRE','Shoulders',1,19050,'Mantle of the Timbermaw','Tailoring'),
  ('warlock','affliction','PRE','Shoulders',2,19059,'Argent Shoulders','Tailoring'),
  ('warlock','affliction','PRE','Shoulders',3,18681,'Burial Shawl','Scholomance'),
  ('warlock','affliction','PRE','Back',1,272411,'Arcanoweave Cloak','Pix Xizzix (Stranglethorn Vale)'),
  ('warlock','affliction','PRE','Back',2,13386,'Archivist Cape of Magic','Archivist Galford (Stratholme)'),
  ('warlock','affliction','PRE','Back',3,18350,'Amplifying Cloak','Magister Kalendris (Dire Maul)'),
  ('warlock','affliction','PRE','Chest',1,14153,'Robe of the Void','Tailoring'),
  ('warlock','affliction','PRE','Chest',2,280057,'Robes of Dark Summons','Impaan the Imprisoner (Blackmaw Hold)'),
  ('warlock','affliction','PRE','Chest',3,13314,'Alanna''s Embrace','Ras Frostwhisper (Scholomance)'),
  ('warlock','affliction','PRE','Wrist',1,19595,'Dryad''s Wrist Bindings','Warsong Outriders (Exalted)'),
  ('warlock','affliction','PRE','Wrist',2,13409,'Tearfall Bracers of Magic','The Unforgiven (Stratholme)'),
  ('warlock','affliction','PRE','Wrist',3,18497,'Sublime Wristguards','Dire Maul'),
  ('warlock','affliction','PRE','Hands',1,14146,'Gloves of Spell Mastery','Tailoring'),
  ('warlock','affliction','PRE','Hands',2,22077,'Deathmist Wraps','Tier 0.5 quest'),
  ('warlock','affliction','PRE','Hands',3,13253,'Hands of Power','Quartermaster Zigris (Blackrock Spire)'),
  ('warlock','affliction','PRE','Waist',1,18405,'Belt of the Archmage','Tailoring'),
  ('warlock','affliction','PRE','Waist',2,272393,'Magician''s Cord','Pix Xizzix (Stranglethorn Vale)'),
  ('warlock','affliction','PRE','Waist',3,11662,'Ban''thok Sash','Ok''thor the Breaker (Blackrock Depths)'),
  ('warlock','affliction','PRE','Legs',1,22747,'Outrider''s Silk Leggings','Warsong Outriders (Exalted)'),
  ('warlock','affliction','PRE','Legs',2,13170,'Skyshroud Leggings','Highlord Omokk (Blackrock Spire)'),
  ('warlock','affliction','PRE','Legs',3,22342,'Leggings of Torment','Lord Valthalak (Blackrock Spire)'),
  ('warlock','affliction','PRE','Feet',1,10247,'Master''s Boots of Magic','World drop'),
  ('warlock','affliction','PRE','Feet',2,11822,'Omnicast Boots','Golem Lord Argelmach (Blackrock Depths)'),
  ('warlock','affliction','PRE','Feet',3,275606,'Venomspew Footpads','Tailoring'),
  ('warlock','affliction','PRE','Feet',4,18102,'Dragonrider Boots','Warchief Rend Blackhand (Blackrock Spire)'),
  ('warlock','affliction','PRE','Ring',1,22339,'Rune Band of Wizardry','Lord Valthalak (Blackrock Spire)'),
  ('warlock','affliction','PRE','Ring',2,275982,'Warden''s Signet of Brilliance','The Watchers (Exalted)'),
  ('warlock','affliction','PRE','Ring',3,275977,'Watcher''s Signet of Brilliance','The Watchers (Revered)'),
  ('warlock','affliction','PRE','Ring',4,272406,'Channeler''s Ring','Pix Xizzix (Stranglethorn Vale)'),
  ('warlock','affliction','PRE','Trinket',1,272438,'Weakness Analyzer','Pix Xizzix (Stranglethorn Vale)'),
  ('warlock','affliction','PRE','Trinket',2,18467,'Royal Seal of Eldre''Thalas','Dire Maul quest'),
  ('warlock','affliction','PRE','Trinket',3,13968,'Eye of the Beast','Blackrock Spire quest'),
  ('warlock','affliction','PRE','Trinket',4,12930,'Briarwood Reed','Jed Runewatcher (Blackrock Spire)'),
  ('warlock','affliction','PRE','Main Hand',1,22383,'Sageblade','Blacksmithing'),
  ('warlock','affliction','PRE','Main Hand',2,20214,'Mindfang','The Defilers (Exalted)'),
  ('warlock','affliction','PRE','Main Hand',3,13964,'Witchblade','Darkmaster Gandling (Scholomance)'),
  ('warlock','affliction','PRE','Two-Hand',1,20220,'Ironbark Staff','The Defilers (Exalted)'),
  ('warlock','affliction','PRE','Two-Hand',2,13937,'Headmaster''s Charge','Darkmaster Gandling (Scholomance)'),
  ('warlock','affliction','PRE','Two-Hand',3,280082,'Staff of Sorrow','Mopes (Blackmaw Hold)'),
  ('warlock','affliction','PRE','Off Hand',1,19315,'Therazane''s Touch','Alterac Valley (Exalted)'),
  ('warlock','affliction','PRE','Off Hand',2,19311,'Tome of Fiery Arcana','Alterac Valley'),
  ('warlock','affliction','PRE','Off Hand',3,18316,'Obsidian Bauble','Pusillin (Dire Maul)'),
  ('warlock','affliction','PRE','Ranged',1,13938,'Bonecreeper Stylus','Darkmaster Gandling (Scholomance)'),
  ('warlock','affliction','PRE','Ranged',2,18761,'Oblivion''s Touch','Death Knight Darkreaver (Scholomance)'),
  ('warlock','demonology','PRE','Head',1,22267,'Spellweaver''s Turban','General Drakkisath (Blackrock Spire)'),
  ('warlock','demonology','PRE','Head',2,18727,'Crimson Felt Hat','Magistrate Barthilas (Stratholme)'),
  ('warlock','demonology','PRE','Head',3,10250,'Master''s Hat of Magic','World drop'),
  ('warlock','demonology','PRE','Neck',1,19426,'Orb of the Darkmoon','Darkmoon Faire 1200 tickets'),
  ('warlock','demonology','PRE','Neck',2,22403,'Nacreous Shell Necklace','Cannon Master Willey (Stratholme)'),
  ('warlock','demonology','PRE','Neck',3,22149,'Beads of Ogre Mojo','Falrin''s Vendetta quest'),
  ('warlock','demonology','PRE','Shoulders',1,19050,'Mantle of the Timbermaw','Tailoring'),
  ('warlock','demonology','PRE','Shoulders',2,19059,'Argent Shoulders','Tailoring'),
  ('warlock','demonology','PRE','Shoulders',3,18681,'Burial Shawl','Scholomance'),
  ('warlock','demonology','PRE','Back',1,272411,'Arcanoweave Cloak','Pix Xizzix (Stranglethorn Vale)'),
  ('warlock','demonology','PRE','Back',2,13386,'Archivist Cape of Magic','Archivist Galford (Stratholme)'),
  ('warlock','demonology','PRE','Back',3,18350,'Amplifying Cloak','Magister Kalendris (Dire Maul)'),
  ('warlock','demonology','PRE','Chest',1,14153,'Robe of the Void','Tailoring'),
  ('warlock','demonology','PRE','Chest',2,280057,'Robes of Dark Summons','Impaan the Imprisoner (Blackmaw Hold)'),
  ('warlock','demonology','PRE','Chest',3,13314,'Alanna''s Embrace','Ras Frostwhisper (Scholomance)'),
  ('warlock','demonology','PRE','Wrist',1,19595,'Dryad''s Wrist Bindings','Warsong Outriders (Exalted)'),
  ('warlock','demonology','PRE','Wrist',2,13409,'Tearfall Bracers of Magic','The Unforgiven (Stratholme)'),
  ('warlock','demonology','PRE','Wrist',3,18497,'Sublime Wristguards','Dire Maul'),
  ('warlock','demonology','PRE','Hands',1,14146,'Gloves of Spell Mastery','Tailoring'),
  ('warlock','demonology','PRE','Hands',2,22077,'Deathmist Wraps','Tier 0.5 quest'),
  ('warlock','demonology','PRE','Hands',3,13253,'Hands of Power','Quartermaster Zigris (Blackrock Spire)'),
  ('warlock','demonology','PRE','Waist',1,18405,'Belt of the Archmage','Tailoring'),
  ('warlock','demonology','PRE','Waist',2,272393,'Magician''s Cord','Pix Xizzix (Stranglethorn Vale)'),
  ('warlock','demonology','PRE','Waist',3,11662,'Ban''thok Sash','Ok''thor the Breaker (Blackrock Depths)'),
  ('warlock','demonology','PRE','Legs',1,22747,'Outrider''s Silk Leggings','Warsong Outriders (Exalted)'),
  ('warlock','demonology','PRE','Legs',2,13170,'Skyshroud Leggings','Highlord Omokk (Blackrock Spire)'),
  ('warlock','demonology','PRE','Legs',3,22342,'Leggings of Torment','Lord Valthalak (Blackrock Spire)'),
  ('warlock','demonology','PRE','Feet',1,10247,'Master''s Boots of Magic','World drop'),
  ('warlock','demonology','PRE','Feet',2,11822,'Omnicast Boots','Golem Lord Argelmach (Blackrock Depths)'),
  ('warlock','demonology','PRE','Feet',3,275606,'Venomspew Footpads','Tailoring'),
  ('warlock','demonology','PRE','Feet',4,18102,'Dragonrider Boots','Warchief Rend Blackhand (Blackrock Spire)'),
  ('warlock','demonology','PRE','Ring',1,22339,'Rune Band of Wizardry','Lord Valthalak (Blackrock Spire)'),
  ('warlock','demonology','PRE','Ring',2,275982,'Warden''s Signet of Brilliance','The Watchers (Exalted)'),
  ('warlock','demonology','PRE','Ring',3,275977,'Watcher''s Signet of Brilliance','The Watchers (Revered)'),
  ('warlock','demonology','PRE','Ring',4,272406,'Channeler''s Ring','Pix Xizzix (Stranglethorn Vale)'),
  ('warlock','demonology','PRE','Trinket',1,272438,'Weakness Analyzer','Pix Xizzix (Stranglethorn Vale)'),
  ('warlock','demonology','PRE','Trinket',2,18467,'Royal Seal of Eldre''Thalas','Dire Maul quest'),
  ('warlock','demonology','PRE','Trinket',3,13968,'Eye of the Beast','Blackrock Spire quest'),
  ('warlock','demonology','PRE','Trinket',4,12930,'Briarwood Reed','Jed Runewatcher (Blackrock Spire)'),
  ('warlock','demonology','PRE','Main Hand',1,22383,'Sageblade','Blacksmithing'),
  ('warlock','demonology','PRE','Main Hand',2,20214,'Mindfang','The Defilers (Exalted)'),
  ('warlock','demonology','PRE','Main Hand',3,13964,'Witchblade','Darkmaster Gandling (Scholomance)'),
  ('warlock','demonology','PRE','Two-Hand',1,20220,'Ironbark Staff','The Defilers (Exalted)'),
  ('warlock','demonology','PRE','Two-Hand',2,13937,'Headmaster''s Charge','Darkmaster Gandling (Scholomance)'),
  ('warlock','demonology','PRE','Two-Hand',3,280082,'Staff of Sorrow','Mopes (Blackmaw Hold)'),
  ('warlock','demonology','PRE','Off Hand',1,19315,'Therazane''s Touch','Alterac Valley (Exalted)'),
  ('warlock','demonology','PRE','Off Hand',2,19311,'Tome of Fiery Arcana','Alterac Valley'),
  ('warlock','demonology','PRE','Off Hand',3,18316,'Obsidian Bauble','Pusillin (Dire Maul)'),
  ('warlock','demonology','PRE','Ranged',1,13938,'Bonecreeper Stylus','Darkmaster Gandling (Scholomance)'),
  ('warlock','demonology','PRE','Ranged',2,18761,'Oblivion''s Touch','Death Knight Darkreaver (Scholomance)'),
  ('warlock','destruction','PRE','Head',1,22267,'Spellweaver''s Turban','General Drakkisath (Blackrock Spire)'),
  ('warlock','destruction','PRE','Head',2,18727,'Crimson Felt Hat','Magistrate Barthilas (Stratholme)'),
  ('warlock','destruction','PRE','Head',3,10250,'Master''s Hat of Magic','World drop'),
  ('warlock','destruction','PRE','Neck',1,19426,'Orb of the Darkmoon','Darkmoon Faire 1200 tickets'),
  ('warlock','destruction','PRE','Neck',2,22403,'Nacreous Shell Necklace','Cannon Master Willey (Stratholme)'),
  ('warlock','destruction','PRE','Neck',3,22149,'Beads of Ogre Mojo','Falrin''s Vendetta quest'),
  ('warlock','destruction','PRE','Shoulders',1,19050,'Mantle of the Timbermaw','Tailoring'),
  ('warlock','destruction','PRE','Shoulders',2,19059,'Argent Shoulders','Tailoring'),
  ('warlock','destruction','PRE','Shoulders',3,18681,'Burial Shawl','Scholomance'),
  ('warlock','destruction','PRE','Back',1,272411,'Arcanoweave Cloak','Pix Xizzix (Stranglethorn Vale)'),
  ('warlock','destruction','PRE','Back',2,13386,'Archivist Cape of Magic','Archivist Galford (Stratholme)'),
  ('warlock','destruction','PRE','Back',3,18350,'Amplifying Cloak','Magister Kalendris (Dire Maul)'),
  ('warlock','destruction','PRE','Chest',1,14153,'Robe of the Void','Tailoring'),
  ('warlock','destruction','PRE','Chest',2,280057,'Robes of Dark Summons','Impaan the Imprisoner (Blackmaw Hold)'),
  ('warlock','destruction','PRE','Chest',3,13314,'Alanna''s Embrace','Ras Frostwhisper (Scholomance)'),
  ('warlock','destruction','PRE','Wrist',1,19595,'Dryad''s Wrist Bindings','Warsong Outriders (Exalted)'),
  ('warlock','destruction','PRE','Wrist',2,13409,'Tearfall Bracers of Magic','The Unforgiven (Stratholme)'),
  ('warlock','destruction','PRE','Wrist',3,18497,'Sublime Wristguards','Dire Maul'),
  ('warlock','destruction','PRE','Hands',1,14146,'Gloves of Spell Mastery','Tailoring'),
  ('warlock','destruction','PRE','Hands',2,22077,'Deathmist Wraps','Tier 0.5 quest'),
  ('warlock','destruction','PRE','Hands',3,13253,'Hands of Power','Quartermaster Zigris (Blackrock Spire)'),
  ('warlock','destruction','PRE','Waist',1,18405,'Belt of the Archmage','Tailoring'),
  ('warlock','destruction','PRE','Waist',2,272393,'Magician''s Cord','Pix Xizzix (Stranglethorn Vale)'),
  ('warlock','destruction','PRE','Waist',3,11662,'Ban''thok Sash','Ok''thor the Breaker (Blackrock Depths)'),
  ('warlock','destruction','PRE','Legs',1,22747,'Outrider''s Silk Leggings','Warsong Outriders (Exalted)'),
  ('warlock','destruction','PRE','Legs',2,13170,'Skyshroud Leggings','Highlord Omokk (Blackrock Spire)'),
  ('warlock','destruction','PRE','Legs',3,22342,'Leggings of Torment','Lord Valthalak (Blackrock Spire)'),
  ('warlock','destruction','PRE','Feet',1,10247,'Master''s Boots of Magic','World drop'),
  ('warlock','destruction','PRE','Feet',2,11822,'Omnicast Boots','Golem Lord Argelmach (Blackrock Depths)'),
  ('warlock','destruction','PRE','Feet',3,275606,'Venomspew Footpads','Tailoring'),
  ('warlock','destruction','PRE','Feet',4,18102,'Dragonrider Boots','Warchief Rend Blackhand (Blackrock Spire)'),
  ('warlock','destruction','PRE','Ring',1,22339,'Rune Band of Wizardry','Lord Valthalak (Blackrock Spire)'),
  ('warlock','destruction','PRE','Ring',2,275982,'Warden''s Signet of Brilliance','The Watchers (Exalted)'),
  ('warlock','destruction','PRE','Ring',3,275977,'Watcher''s Signet of Brilliance','The Watchers (Revered)'),
  ('warlock','destruction','PRE','Ring',4,272406,'Channeler''s Ring','Pix Xizzix (Stranglethorn Vale)'),
  ('warlock','destruction','PRE','Trinket',1,272438,'Weakness Analyzer','Pix Xizzix (Stranglethorn Vale)'),
  ('warlock','destruction','PRE','Trinket',2,18467,'Royal Seal of Eldre''Thalas','Dire Maul quest'),
  ('warlock','destruction','PRE','Trinket',3,13968,'Eye of the Beast','Blackrock Spire quest'),
  ('warlock','destruction','PRE','Trinket',4,12930,'Briarwood Reed','Jed Runewatcher (Blackrock Spire)'),
  ('warlock','destruction','PRE','Main Hand',1,22383,'Sageblade','Blacksmithing'),
  ('warlock','destruction','PRE','Main Hand',2,20214,'Mindfang','The Defilers (Exalted)'),
  ('warlock','destruction','PRE','Main Hand',3,13964,'Witchblade','Darkmaster Gandling (Scholomance)'),
  ('warlock','destruction','PRE','Two-Hand',1,20220,'Ironbark Staff','The Defilers (Exalted)'),
  ('warlock','destruction','PRE','Two-Hand',2,13937,'Headmaster''s Charge','Darkmaster Gandling (Scholomance)'),
  ('warlock','destruction','PRE','Two-Hand',3,280082,'Staff of Sorrow','Mopes (Blackmaw Hold)'),
  ('warlock','destruction','PRE','Off Hand',1,19315,'Therazane''s Touch','Alterac Valley (Exalted)'),
  ('warlock','destruction','PRE','Off Hand',2,19311,'Tome of Fiery Arcana','Alterac Valley'),
  ('warlock','destruction','PRE','Off Hand',3,18316,'Obsidian Bauble','Pusillin (Dire Maul)'),
  ('warlock','destruction','PRE','Ranged',1,13938,'Bonecreeper Stylus','Darkmaster Gandling (Scholomance)'),
  ('warlock','destruction','PRE','Ranged',2,18761,'Oblivion''s Touch','Death Knight Darkreaver (Scholomance)'),
  ('warrior','arms','PRE','Head',1,12640,'Lionheart Helm','Blacksmithing'),
  ('warrior','arms','PRE','Head',2,12587,'Eye of Rend','Warchief Rend Blackhand (Blackrock Spire)'),
  ('warrior','arms','PRE','Head',3,20521,'Fury Visor','Voodoo Feathers quest'),
  ('warrior','arms','PRE','Shoulders',1,22241,'Dark Warder''s Pauldrons','Warder Stilgiss (Blackrock Depths)'),
  ('warrior','arms','PRE','Shoulders',2,12927,'Truestrike Shoulders','Pyroguard Emberseer (Blackrock Spire)'),
  ('warrior','arms','PRE','Shoulders',3,14503,'Death''s Clutch','Ras Frostwhisper (Scholomance)'),
  ('warrior','arms','PRE','Back',1,272414,'Howler''s Furs','Pix Xizzix (Stranglethorn Vale)'),
  ('warrior','arms','PRE','Back',2,13340,'Cape of the Black Baron','Baron Rivendare (Stratholme)'),
  ('warrior','arms','PRE','Chest',1,252484,'Timbermaw Tunic','Leatherworking'),
  ('warrior','arms','PRE','Chest',2,252483,'Dawn Armor','Leatherworking'),
  ('warrior','arms','PRE','Chest',3,11726,'Savage Gladiator Chain','Gorosh the Dervish (Blackrock Depths)'),
  ('warrior','arms','PRE','Wrist',1,12936,'Battleborn Armbraces','Warchief Rend Blackhand (Blackrock Spire)'),
  ('warrior','arms','PRE','Wrist',2,19578,'Berserker Bracers','Warsong Outriders'),
  ('warrior','arms','PRE','Wrist',3,13400,'Vambraces of the Sadist','Timmy the Cruel (Stratholme)'),
  ('warrior','arms','PRE','Hands',1,272095,'Raider Gauntlets','Darkspear Raiders vendor'),
  ('warrior','arms','PRE','Hands',2,15063,'Devilsaur Gauntlets','Leatherworking'),
  ('warrior','arms','PRE','Hands',3,226861,'Gauntlets of Heroism','Tier 0.5 quest'),
  ('warrior','arms','PRE','Waist',1,272403,'Valiant''s Waistguard','Pix Xizzix (Stranglethorn Vale)'),
  ('warrior','arms','PRE','Waist',2,13959,'Omokk''s Girth Restrainer','Blackrock Spire quest'),
  ('warrior','arms','PRE','Legs',1,15062,'Devilsaur Leggings','Leatherworking'),
  ('warrior','arms','PRE','Legs',2,13498,'Handcrafted Mastersmith Leggings','Goraluk Anvilcrack (Blackrock Spire)'),
  ('warrior','arms','PRE','Feet',1,287033,'Furbolg Berserker''s Boots','Blackmaw Hold'),
  ('warrior','arms','PRE','Feet',2,226857,'Battleboots of Heroism','Tier 0.5 quest'),
  ('warrior','arms','PRE','Feet',3,12555,'Battlechaser''s Greaves','Blackrock Depths'),
  ('warrior','arms','PRE','Neck',1,15411,'Mark of Fordring','In Dreams quest'),
  ('warrior','arms','PRE','Neck',2,19491,'Amulet of the Darkmoon','Darkmoon Faire 1200 tickets'),
  ('warrior','arms','PRE','Neck',3,22150,'Beads of Ogre Might','Falrin''s Vendetta quest'),
  ('warrior','arms','PRE','Ring',1,272408,'Cutthroat''s Signet','Pix Xizzix (Stranglethorn Vale)'),
  ('warrior','arms','PRE','Ring',2,19325,'Don Julio''s Band','Stormpike Guard / Frostwolf Clan (Exalted)'),
  ('warrior','arms','PRE','Ring',3,13098,'Painweaver Band','General Drakkisath (Blackrock Spire)'),
  ('warrior','arms','PRE','Trinket',1,13965,'Blackhand''s Breadth','Blackrock Spire quest'),
  ('warrior','arms','PRE','Trinket',2,22321,'Heart of Wyrmthalak','Overlord Wyrmthalak (Blackrock Spire)'),
  ('warrior','arms','PRE','Trinket',3,13209,'Seal of the Dawn','The Active Agent quest'),
  ('warrior','arms','PRE','Main Hand',1,22384,'Persuader','Blacksmithing'),
  ('warrior','arms','PRE','Main Hand',2,11684,'Ironfoe','Emperor Dagran Thaurissan (Blackrock Depths)'),
  ('warrior','arms','PRE','Main Hand',3,12940,'Dal''Rend''s Sacred Charge','Warchief Rend Blackhand (Blackrock Spire)'),
  ('warrior','arms','PRE','Off Hand',1,22384,'Persuader','Blacksmithing'),
  ('warrior','arms','PRE','Off Hand',2,871,'Flurry Axe','World drop'),
  ('warrior','arms','PRE','Off Hand',3,19104,'Stormstrike Hammer','Alterac Valley (Revered)'),
  ('warrior','arms','PRE','Two-Hand',1,647,'Destiny','World drop'),
  ('warrior','arms','PRE','Two-Hand',2,12592,'Blackblade of Shahram','General Drakkisath (Blackrock Spire)'),
  ('warrior','arms','PRE','Two-Hand',3,19323,'The Unstoppable Force','Alterac Valley (Exalted)'),
  ('warrior','arms','PRE','Ranged',1,19107,'Bloodseeker','Alterac Valley quest'),
  ('warrior','arms','PRE','Ranged',2,12651,'Blackcrow','Shadow Hunter Vosh''gajin (Blackrock Spire)'),
  ('warrior','arms','PRE','Ranged',3,18323,'Satyr''s Bow','Zevrim Thornhoof (Dire Maul)'),
  ('warrior','fury','PRE','Head',1,12640,'Lionheart Helm','Blacksmithing'),
  ('warrior','fury','PRE','Head',2,12587,'Eye of Rend','Warchief Rend Blackhand (Blackrock Spire)'),
  ('warrior','fury','PRE','Head',3,20521,'Fury Visor','Voodoo Feathers quest'),
  ('warrior','fury','PRE','Shoulders',1,22241,'Dark Warder''s Pauldrons','Warder Stilgiss (Blackrock Depths)'),
  ('warrior','fury','PRE','Shoulders',2,12927,'Truestrike Shoulders','Pyroguard Emberseer (Blackrock Spire)'),
  ('warrior','fury','PRE','Shoulders',3,14503,'Death''s Clutch','Ras Frostwhisper (Scholomance)'),
  ('warrior','fury','PRE','Back',1,272414,'Howler''s Furs','Pix Xizzix (Stranglethorn Vale)'),
  ('warrior','fury','PRE','Back',2,13340,'Cape of the Black Baron','Baron Rivendare (Stratholme)'),
  ('warrior','fury','PRE','Chest',1,252484,'Timbermaw Tunic','Leatherworking'),
  ('warrior','fury','PRE','Chest',2,252483,'Dawn Armor','Leatherworking'),
  ('warrior','fury','PRE','Chest',3,11726,'Savage Gladiator Chain','Gorosh the Dervish (Blackrock Depths)'),
  ('warrior','fury','PRE','Wrist',1,12936,'Battleborn Armbraces','Warchief Rend Blackhand (Blackrock Spire)'),
  ('warrior','fury','PRE','Wrist',2,19578,'Berserker Bracers','Warsong Outriders'),
  ('warrior','fury','PRE','Wrist',3,13400,'Vambraces of the Sadist','Timmy the Cruel (Stratholme)'),
  ('warrior','fury','PRE','Hands',1,272095,'Raider Gauntlets','Darkspear Raiders vendor'),
  ('warrior','fury','PRE','Hands',2,15063,'Devilsaur Gauntlets','Leatherworking'),
  ('warrior','fury','PRE','Hands',3,226861,'Gauntlets of Heroism','Tier 0.5 quest'),
  ('warrior','fury','PRE','Waist',1,272403,'Valiant''s Waistguard','Pix Xizzix (Stranglethorn Vale)'),
  ('warrior','fury','PRE','Waist',2,13959,'Omokk''s Girth Restrainer','Blackrock Spire quest'),
  ('warrior','fury','PRE','Legs',1,15062,'Devilsaur Leggings','Leatherworking'),
  ('warrior','fury','PRE','Legs',2,13498,'Handcrafted Mastersmith Leggings','Goraluk Anvilcrack (Blackrock Spire)'),
  ('warrior','fury','PRE','Feet',1,287033,'Furbolg Berserker''s Boots','Blackmaw Hold'),
  ('warrior','fury','PRE','Feet',2,226857,'Battleboots of Heroism','Tier 0.5 quest'),
  ('warrior','fury','PRE','Feet',3,12555,'Battlechaser''s Greaves','Blackrock Depths'),
  ('warrior','fury','PRE','Neck',1,15411,'Mark of Fordring','In Dreams quest'),
  ('warrior','fury','PRE','Neck',2,19491,'Amulet of the Darkmoon','Darkmoon Faire 1200 tickets'),
  ('warrior','fury','PRE','Neck',3,22150,'Beads of Ogre Might','Falrin''s Vendetta quest'),
  ('warrior','fury','PRE','Ring',1,272408,'Cutthroat''s Signet','Pix Xizzix (Stranglethorn Vale)'),
  ('warrior','fury','PRE','Ring',2,19325,'Don Julio''s Band','Stormpike Guard / Frostwolf Clan (Exalted)'),
  ('warrior','fury','PRE','Ring',3,13098,'Painweaver Band','General Drakkisath (Blackrock Spire)'),
  ('warrior','fury','PRE','Trinket',1,13965,'Blackhand''s Breadth','Blackrock Spire quest'),
  ('warrior','fury','PRE','Trinket',2,22321,'Heart of Wyrmthalak','Overlord Wyrmthalak (Blackrock Spire)'),
  ('warrior','fury','PRE','Trinket',3,13209,'Seal of the Dawn','The Active Agent quest'),
  ('warrior','fury','PRE','Main Hand',1,22384,'Persuader','Blacksmithing'),
  ('warrior','fury','PRE','Main Hand',2,11684,'Ironfoe','Emperor Dagran Thaurissan (Blackrock Depths)'),
  ('warrior','fury','PRE','Main Hand',3,12940,'Dal''Rend''s Sacred Charge','Warchief Rend Blackhand (Blackrock Spire)'),
  ('warrior','fury','PRE','Off Hand',1,22384,'Persuader','Blacksmithing'),
  ('warrior','fury','PRE','Off Hand',2,871,'Flurry Axe','World drop'),
  ('warrior','fury','PRE','Off Hand',3,19104,'Stormstrike Hammer','Alterac Valley (Revered)'),
  ('warrior','fury','PRE','Two-Hand',1,647,'Destiny','World drop'),
  ('warrior','fury','PRE','Two-Hand',2,12592,'Blackblade of Shahram','General Drakkisath (Blackrock Spire)'),
  ('warrior','fury','PRE','Two-Hand',3,19323,'The Unstoppable Force','Alterac Valley (Exalted)'),
  ('warrior','fury','PRE','Ranged',1,19107,'Bloodseeker','Alterac Valley quest'),
  ('warrior','fury','PRE','Ranged',2,12651,'Blackcrow','Shadow Hunter Vosh''gajin (Blackrock Spire)'),
  ('warrior','fury','PRE','Ranged',3,18323,'Satyr''s Bow','Zevrim Thornhoof (Dire Maul)'),
  ('warrior','protection','PRE','Head',1,12640,'Lionheart Helm','Blacksmithing'),
  ('warrior','protection','PRE','Head',2,22411,'Helm of the Executioner','Baron Rivendare (Stratholme)'),
  ('warrior','protection','PRE','Head',3,226869,'Faceguard of Heroism','Tier 0.5 quest'),
  ('warrior','protection','PRE','Shoulders',1,226867,'Pauldrons of Heroism','Tier 0.5 quest'),
  ('warrior','protection','PRE','Shoulders',2,287022,'Spaulders of Containment','Alcaz Prison'),
  ('warrior','protection','PRE','Shoulders',3,12557,'Ebonsteel Spaulders','Princess Moira Bronzebeard (Blackrock Depths)'),
  ('warrior','protection','PRE','Back',1,272415,'Stalwart Cloak','Pix Xizzix (Stranglethorn Vale)'),
  ('warrior','protection','PRE','Back',2,272414,'Howler''s Furs','Pix Xizzix (Stranglethorn Vale)'),
  ('warrior','protection','PRE','Back',3,18511,'Shifting Cloak','Leatherworking'),
  ('warrior','protection','PRE','Chest',1,12895,'Breastplate of the Chromatic Flight','Blackrock Spire quest'),
  ('warrior','protection','PRE','Chest',2,226862,'Breastplate of Heroism','Tier 0.5 quest'),
  ('warrior','protection','PRE','Chest',3,11726,'Savage Gladiator Chain','Gorosh the Dervish (Blackrock Depths)'),
  ('warrior','protection','PRE','Wrist',1,226865,'Wristguards of Heroism','Tier 0.5 quest'),
  ('warrior','protection','PRE','Wrist',2,12936,'Battleborn Armbraces','Warchief Rend Blackhand (Blackrock Spire)'),
  ('warrior','protection','PRE','Wrist',3,280010,'Gargantuan Wristguards','Titanosaur'),
  ('warrior','protection','PRE','Hands',1,226870,'Handguards of Heroism','Tier 0.5 quest'),
  ('warrior','protection','PRE','Hands',2,14551,'Edgemaster''s Handguards','World drop'),
  ('warrior','protection','PRE','Waist',1,272403,'Valiant''s Waistguard','Pix Xizzix (Stranglethorn Vale)'),
  ('warrior','protection','PRE','Waist',2,276742,'Girdle of Extracted Answers','The Questioner'),
  ('warrior','protection','PRE','Waist',3,13142,'Brigam Girdle','General Drakkisath (Blackrock Spire)'),
  ('warrior','protection','PRE','Legs',1,13498,'Handcrafted Mastersmith Leggings','Goraluk Anvilcrack (Blackrock Spire)'),
  ('warrior','protection','PRE','Legs',2,226868,'Legguards of Heroism','Tier 0.5 quest'),
  ('warrior','protection','PRE','Feet',1,287033,'Furbolg Berserker''s Boots','Blackmaw Hold'),
  ('warrior','protection','PRE','Feet',2,226871,'Sabatons of Heroism','Tier 0.5 quest'),
  ('warrior','protection','PRE','Feet',3,13259,'Ribsteel Footguards','Urok Doomhowl (Blackrock Spire)'),
  ('warrior','protection','PRE','Neck',1,19491,'Amulet of the Darkmoon','Darkmoon Faire 1200 tickets'),
  ('warrior','protection','PRE','Neck',2,22150,'Beads of Ogre Might','Falrin''s Vendetta quest'),
  ('warrior','protection','PRE','Neck',3,15411,'Mark of Fordring','In Dreams quest'),
  ('warrior','protection','PRE','Ring',1,19325,'Don Julio''s Band','Stormpike Guard / Frostwolf Clan (Exalted)'),
  ('warrior','protection','PRE','Ring',2,272408,'Cutthroat''s Signet','Pix Xizzix (Stranglethorn Vale)'),
  ('warrior','protection','PRE','Ring',3,17713,'Blackstone Ring','Princess Theradras (Maraudon)'),
  ('warrior','protection','PRE','Trinket',1,272437,'Adaptive Combat Assistant','Pix Xizzix (Stranglethorn Vale)'),
  ('warrior','protection','PRE','Trinket',2,18466,'Royal Seal of Eldre''Thalas','Dire Maul quest'),
  ('warrior','protection','PRE','Trinket',3,22321,'Heart of Wyrmthalak','Overlord Wyrmthalak (Blackrock Spire)'),
  ('warrior','protection','PRE','Main Hand',1,11684,'Ironfoe','Emperor Dagran Thaurissan (Blackrock Depths)'),
  ('warrior','protection','PRE','Main Hand',2,13952,'Iceblade Hacker','Ras Frostwhisper (Scholomance)'),
  ('warrior','protection','PRE','Main Hand',3,22384,'Persuader','Blacksmithing'),
  ('warrior','protection','PRE','Off Hand',1,19321,'The Immovable Object','Alterac Valley (Exalted)'),
  ('warrior','protection','PRE','Off Hand',2,1169,'Blackskull Shield','World drop'),
  ('warrior','protection','PRE','Off Hand',3,18696,'Intricately Runed Shield','Ras Frostwhisper (Scholomance)'),
  ('warrior','protection','PRE','Ranged',1,18323,'Satyr''s Bow','Zevrim Thornhoof (Dire Maul)'),
  ('warrior','protection','PRE','Ranged',2,19107,'Bloodseeker','Alterac Valley quest')
) v(class, spec, tier, slot, rank, item_id, name, source)
where not exists (select 1 from public.bis_items b where b.class = v.class and b.spec = v.spec)
on conflict do nothing;

insert into public.bis_enchants (role, slot, name, effect, match, source) values
  ('caster','Head','Arcanum of Focus','+8 Spell Damage and Healing','8 (healing and )?spell|spell damage.*8','Dire Maul libram'),
  ('caster','Legs','Arcanum of Focus','+8 Spell Damage and Healing','8 (healing and )?spell|spell damage.*8','Dire Maul libram'),
  ('caster','Chest','Enchant Chest - Greater Stats','+4 All Stats','all stats','Enchanting'),
  ('caster','Wrist','Enchant Bracer - Greater Intellect','+7 Intellect','\+?7 intellect','Enchanting'),
  ('caster','Feet','Enchant Boots - Minor Speed','Minor run speed','speed|stamina','Enchanting'),
  ('caster','Main Hand','Enchant Weapon - Spell Power','+30 Spell Damage','spell (damage|power)','Enchanting'),
  ('caster','Two-Hand','Enchant Weapon - Spell Power','+30 Spell Damage','spell (damage|power)','Enchanting'),
  ('healer','Head','Arcanum of Focus','+8 Spell Damage and Healing','heal|spell','Dire Maul libram'),
  ('healer','Legs','Arcanum of Focus','+8 Spell Damage and Healing','heal|spell','Dire Maul libram'),
  ('healer','Chest','Enchant Chest - Major Mana','+100 Mana','mana|all stats','Enchanting'),
  ('healer','Wrist','Enchant Bracer - Superior Healing','+24 Healing','heal','Enchanting'),
  ('healer','Feet','Enchant Boots - Minor Speed','Minor run speed','speed|stamina|spirit','Enchanting'),
  ('healer','Main Hand','Enchant Weapon - Healing Power','+55 Healing','heal','Enchanting'),
  ('healer','Two-Hand','Enchant Weapon - Healing Power','+55 Healing','heal','Enchanting'),
  ('melee','Head','Arcanum of Rapidity','+1% Haste','haste|attack speed','Dire Maul libram'),
  ('melee','Legs','Arcanum of Rapidity','+1% Haste','haste|attack speed','Dire Maul libram'),
  ('melee','Back','Enchant Cloak - Lesser Agility','+3 Agility','agility','Enchanting'),
  ('melee','Chest','Enchant Chest - Greater Stats','+4 All Stats','all stats','Enchanting'),
  ('melee','Wrist','Enchant Bracer - Superior Strength','+9 Strength','strength','Enchanting'),
  ('melee','Feet','Enchant Boots - Greater Agility','+7 Agility','agility','Enchanting'),
  ('melee','Main Hand','Enchant Weapon - Crusader','Chance for +100 Strength and a heal','crusader|strength','Enchanting'),
  ('melee','Off Hand','Enchant Weapon - Crusader','Chance for +100 Strength and a heal','crusader|strength','Enchanting'),
  ('melee','Two-Hand','Enchant Weapon - Crusader','Chance for +100 Strength and a heal','crusader|strength|agility','Enchanting'),
  ('hunter','Head','Arcanum of Rapidity','+1% Haste','haste|attack speed','Dire Maul libram'),
  ('hunter','Legs','Arcanum of Rapidity','+1% Haste','haste|attack speed','Dire Maul libram'),
  ('hunter','Back','Enchant Cloak - Lesser Agility','+3 Agility','agility','Enchanting'),
  ('hunter','Chest','Enchant Chest - Greater Stats','+4 All Stats','all stats','Enchanting'),
  ('hunter','Wrist','Enchant Bracer - Superior Strength','+9 Strength','strength|agility','Enchanting'),
  ('hunter','Feet','Enchant Boots - Greater Agility','+7 Agility','agility','Enchanting'),
  ('hunter','Two-Hand','Enchant 2H Weapon - Agility','+25 Agility','agility','Enchanting'),
  ('hunter','Ranged','Sniper Scope','+7 Ranged Damage','scope|ranged|hit','Engineering'),
  ('tank','Head','Arcanum of Protection','+1% Dodge','dodge|defense','Dire Maul libram'),
  ('tank','Legs','Arcanum of Protection','+1% Dodge','dodge|defense','Dire Maul libram'),
  ('tank','Back','Enchant Cloak - Superior Defense','+70 Armor','armor|agility','Enchanting'),
  ('tank','Chest','Enchant Chest - Greater Stats','+4 All Stats','all stats|health','Enchanting'),
  ('tank','Wrist','Enchant Bracer - Superior Stamina','+9 Stamina','stamina','Enchanting'),
  ('tank','Feet','Enchant Boots - Greater Stamina','+7 Stamina','stamina|agility','Enchanting'),
  ('tank','Main Hand','Enchant Weapon - Crusader','Chance for +100 Strength and a heal','crusader|strength|agility','Enchanting'),
  ('tank','Off Hand','Enchant Shield - Greater Stamina','+7 Stamina','stamina','Enchanting')
on conflict (role, slot) do nothing;
-- <<< BIS SEED
