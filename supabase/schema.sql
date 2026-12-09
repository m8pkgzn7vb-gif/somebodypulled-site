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

-- Failed username sign-ins (for lockout); no policies = only server functions can touch it
create table if not exists public.login_attempts (
  username text not null,
  at       timestamptz not null default now()
);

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
on conflict (key) do update set value = excluded.value;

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
begin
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
  select value #>> '{}' into super_email from private_settings where key = 'super_admin_email';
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
-- Username sign-in
-- ---------------------------------------------------------------------
create or replace function public.username_available(u text) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(u ~ '^[A-Za-z0-9_.-]{3,20}$', false)
     and not exists (select 1 from profiles where lower(username) = lower(u));
$$;

-- Returns the account's e-mail ONLY when the username + password are correct,
-- so the browser can then sign in normally. 5 wrong tries = 15 minute lockout.
create or replace function public.email_for_login(u text, pw text) returns text
language plpgsql volatile security definer set search_path = public, extensions, auth as $$
declare em text; hash text; fails int;
begin
  if u is null or pw is null or length(u) > 40 or length(pw) > 200 then return null; end if;
  delete from login_attempts where at < now() - interval '1 day';
  select count(*) into fails from login_attempts
    where username = lower(u) and at > now() - interval '15 minutes';
  if fails >= 5 then
    raise exception 'Too many sign-in attempts for this username. Try again in 15 minutes.';
  end if;
  select au.email, au.encrypted_password into em, hash
    from profiles p join auth.users au on au.id = p.id
   where lower(p.username) = lower(u) and p.active;
  if hash is null or hash = '' then
    perform crypt(pw, gen_salt('bf'));        -- same work either way (no timing hints)
    insert into login_attempts(username) values (lower(u));
    return null;
  end if;
  if crypt(pw, hash) <> hash then
    insert into login_attempts(username) values (lower(u));
    return null;
  end if;
  return em;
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
declare recent int; same int;
begin
  select count(*) into recent from applications where created_at > now() - interval '10 minutes';
  if recent >= 15 then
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
alter table public.login_attempts   enable row level security;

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
