-- VCSAR Team 1 — Member info (clothing sizes and other details)
--
-- WHAT THIS DOES
--   * Adds a private "member_info" list: one row per team member or recruit,
--     keyed by their email address. Officers add people to it; each person
--     signs in at vcsar1.org/members with an emailed code and fills in their
--     own sizes. Officers and website admins see everyone's answers.
--   * Nobody can read or change the list directly from a browser. Every read
--     and write goes through the functions below, and each one checks who is
--     asking first.
--   * Tightens three existing rules so that the members page's new logins
--     can't touch anything that belongs to the admin page (see step 6).
--
-- BEFORE YOU RUN IT
--   SUPABASE-ADMINS.sql must already have been run (the admin page's
--   "Admins" panel needs it too). This script stops with a message if not.
--
-- HOW TO RUN IT
--   Supabase -> SQL Editor -> New query -> paste this whole file -> Run.
--   Safe to run again later (for example after an update to this file).
--
-- Then finish the steps in MEMBER-INFO-SETUP.txt (email sending, the
-- sign-in email wording, and the sign-up gate).


-- 0. Prerequisites ---------------------------------------------------------
do $$
begin
  if to_regclass('public.admins') is null
     or to_regprocedure('public.is_admin()') is null then
    raise exception 'Run SUPABASE-ADMINS.sql first: the admins list is missing.';
  end if;
end $$;


-- 1. The list ----------------------------------------------------------------
create table if not exists public.member_info (
  email           text primary key,
  name            text not null,
  status          text not null default 'Member',
  is_officer      boolean not null default false,
  info            jsonb not null default '{}'::jsonb,   -- the answers (sizes etc.)
  info_updated_at timestamptz,
  info_updated_by text,
  created_at      timestamptz not null default now(),
  created_by      text,
  constraint member_info_email_format
    check (email = lower(btrim(email)) and email ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'),
  constraint member_info_name_length
    check (char_length(btrim(name)) between 1 and 120),
  constraint member_info_status
    check (status in ('Member', 'Recruit')),
  constraint member_info_info_shape
    check (jsonb_typeof(info) = 'object' and pg_column_size(info) <= 20000)
);

-- Row Level Security on, with no policies: browsers get no direct access.
alter table public.member_info enable row level security;
revoke all on table public.member_info from public, anon, authenticated;


-- 2. Who is asking? ------------------------------------------------------------

-- The signed-in person's email, lower-cased ('' when nobody is signed in).
create or replace function public.session_email()
returns text
language sql
stable
set search_path = ''
as $$
  select lower(btrim(coalesce(auth.jwt() ->> 'email', '')));
$$;

-- True only when this login was made with a code (or link) emailed to that
-- address. That proves the person can read that inbox. A password login does
-- not count here: with "Confirm email" turned off, anyone could create a
-- password login for someone else's address.
create or replace function public.signed_in_with_code()
returns boolean
language sql
stable
set search_path = ''
as $$
  select exists (
    select 1
    from jsonb_array_elements(
      case when jsonb_typeof(auth.jwt() -> 'amr') = 'array'
           then auth.jwt() -> 'amr' else '[]'::jsonb end
    ) as m
    where coalesce(m ->> 'method', m #>> '{}') in ('otp', 'magiclink')
  );
$$;

-- Officers (ticked on the list) and website admins can see everyone.
create or replace function public.can_see_team_info()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select public.signed_in_with_code()
     and public.session_email() <> ''
     and (
       public.is_admin()
       or exists (
         select 1 from public.member_info m
         where m.email = public.session_email() and m.is_officer
       )
     );
$$;

-- Checks and tidies a set of answers sent from the page:
-- short simple values only, blanks become "remove this answer".
create or replace function public.clean_member_answers(p jsonb)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  k   text;
  v   jsonb;
  n   int := 0;
  out jsonb := '{}'::jsonb;
begin
  if p is null then return '{}'::jsonb; end if;
  if jsonb_typeof(p) <> 'object' then
    raise exception 'The answers were not in the expected format.';
  end if;
  for k, v in select * from jsonb_each(p) loop
    n := n + 1;
    if n > 60 then raise exception 'Too many answers in one save.'; end if;
    if k !~ '^[a-z][a-z0-9_]{0,39}$' then
      raise exception 'Unknown question name: %', left(k, 40);
    end if;
    if jsonb_typeof(v) = 'string' then
      v := to_jsonb(btrim(v #>> '{}'));
      if v = '""'::jsonb then v := 'null'::jsonb; end if;
      if char_length(v #>> '{}') > 1000 then
        raise exception 'The answer for % is too long.', k;
      end if;
    elsif jsonb_typeof(v) not in ('number', 'boolean', 'null') then
      raise exception 'The answer for % is not a simple value.', k;
    end if;
    out := out || jsonb_build_object(k, v);
  end loop;
  return out;
end;
$$;


-- 3. For everyone on the list: read and save your own answers ----------------

create or replace function public.my_info()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  me text := public.session_email();
  r  public.member_info;
begin
  if me = '' then
    raise exception 'Please sign in first.';
  end if;
  if not public.signed_in_with_code() then
    return jsonb_build_object('code_required', true, 'email', me);
  end if;
  select * into r from public.member_info where email = me;
  return jsonb_build_object(
    'email',           me,
    'on_list',         r.email is not null,
    'name',            r.name,
    'status',          r.status,
    'is_officer',      coalesce(r.is_officer, false),
    'info',            coalesce(r.info, '{}'::jsonb),
    'info_updated_at', r.info_updated_at,
    'can_see_team',    public.can_see_team_info()
  );
end;
$$;

create or replace function public.save_my_info(p_info jsonb)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  me       text := public.session_email();
  old_info jsonb;
  new_info jsonb;
begin
  if me = '' or not public.signed_in_with_code() then
    raise exception 'Please sign in again with an emailed code.';
  end if;
  select info into old_info from public.member_info where email = me for update;
  if not found then
    raise exception 'Your email is not on the team list yet. Ask an officer to add you.';
  end if;
  new_info := jsonb_strip_nulls(old_info || public.clean_member_answers(p_info));
  update public.member_info
     set info            = new_info,
         info_updated_at = case when new_info is distinct from old_info then now() else info_updated_at end,
         info_updated_by = case when new_info is distinct from old_info then me    else info_updated_by end
   where email = me;
  return new_info;
end;
$$;


-- 4. For officers and website admins: the team report and the list itself ----

create or replace function public.team_info()
returns setof public.member_info
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.can_see_team_info() then
    raise exception 'Only officers and website admins can see the team list.';
  end if;
  return query
    select * from public.member_info order by lower(name);
end;
$$;

-- Add a person (p_original_email empty) or change one (p_original_email =
-- their current email). p_info is optional: leave it null to keep answers.
create or replace function public.team_info_save(
  p_email          text,
  p_name           text,
  p_status         text,
  p_is_officer     boolean,
  p_info           jsonb default null,
  p_original_email text  default null
)
returns public.member_info
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  me       text := public.session_email();
  e        text := lower(btrim(coalesce(p_email, '')));
  orig     text := lower(btrim(coalesce(p_original_email, '')));
  nm       text := btrim(coalesce(p_name, ''));
  st       text := coalesce(nullif(btrim(p_status), ''), 'Member');
  r        public.member_info;
  new_info jsonb;
begin
  if not public.can_see_team_info() then
    raise exception 'Only officers and website admins can change the team list.';
  end if;
  if e !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    raise exception 'Enter a valid email address.';
  end if;
  if nm = '' then raise exception 'Enter a name.'; end if;
  if st not in ('Member', 'Recruit') then
    raise exception 'Status must be Member or Recruit.';
  end if;

  begin
    if orig = '' then
      new_info := jsonb_strip_nulls(public.clean_member_answers(p_info));
      insert into public.member_info
        (email, name, status, is_officer, info, info_updated_at, info_updated_by, created_by)
      values
        (e, nm, st, coalesce(p_is_officer, false), new_info,
         case when new_info <> '{}'::jsonb then now() end,
         case when new_info <> '{}'::jsonb then me end,
         me)
      returning * into r;
    else
      select * into r from public.member_info where email = orig for update;
      if not found then
        raise exception 'That person is no longer on the list. Reload the page.';
      end if;
      new_info := case when p_info is null then r.info
                       else jsonb_strip_nulls(r.info || public.clean_member_answers(p_info)) end;
      update public.member_info
         set email           = e,
             name            = nm,
             status          = st,
             is_officer      = coalesce(p_is_officer, r.is_officer),
             info            = new_info,
             info_updated_at = case when new_info is distinct from r.info then now() else r.info_updated_at end,
             info_updated_by = case when new_info is distinct from r.info then me    else r.info_updated_by end
       where email = orig
      returning * into r;
    end if;
  exception when unique_violation then
    raise exception '% is already on the list.', e;
  end;
  return r;
end;
$$;

create or replace function public.team_info_remove(p_email text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  if not public.can_see_team_info() then
    raise exception 'Only officers and website admins can change the team list.';
  end if;
  delete from public.member_info where email = lower(btrim(coalesce(p_email, '')));
  if not found then
    raise exception 'That person is no longer on the list. Reload the page.';
  end if;
end;
$$;


-- 5. Sign-up gate (connect it in Authentication -> Auth Hooks) ---------------
-- Only people on the list (or on the admins list) can get a login. Anyone
-- else who types their email on the members page is turned away before an
-- account is made or an email is sent.
create or replace function public.member_signup_gate(event jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  e text := lower(btrim(coalesce(event -> 'user' ->> 'email', '')));
begin
  if e <> '' and (
       exists (select 1 from public.member_info where email = e)
    or exists (select 1 from public.admins where lower(email) = e)
  ) then
    return '{}'::jsonb;
  end if;
  return jsonb_build_object('error', jsonb_build_object(
    'http_code', 403,
    'message',   'This email is not on the VCSAR Team 1 list. Ask an officer to add you, then try again.'
  ));
end;
$$;


-- Who may call what ------------------------------------------------------------
revoke execute on function public.session_email()                   from public, anon, authenticated;
revoke execute on function public.signed_in_with_code()             from public, anon, authenticated;
revoke execute on function public.can_see_team_info()               from public, anon, authenticated;
revoke execute on function public.clean_member_answers(jsonb)       from public, anon, authenticated;
revoke execute on function public.member_signup_gate(jsonb)         from public, anon, authenticated;
revoke execute on function public.my_info()                         from public, anon;
revoke execute on function public.save_my_info(jsonb)               from public, anon;
revoke execute on function public.team_info()                       from public, anon;
revoke execute on function public.team_info_save(text, text, text, boolean, jsonb, text) from public, anon;
revoke execute on function public.team_info_remove(text)            from public, anon;

grant execute on function public.my_info()                          to authenticated;
grant execute on function public.save_my_info(jsonb)                to authenticated;
grant execute on function public.team_info()                        to authenticated;
grant execute on function public.team_info_save(text, text, text, boolean, jsonb, text) to authenticated;
grant execute on function public.team_info_remove(text)             to authenticated;
grant execute on function public.member_signup_gate(jsonb)          to supabase_auth_admin;


-- 6. Keep new logins away from the admin page's data ---------------------------
-- Until now, everyone who could log in was an admin. Members and recruits
-- will now have logins too, so these extra rules make sure that only people
-- on the admins list can change the public Team roster, change team photos,
-- or read the candidate-email key. ("Restrictive" rules are added on top of
-- whatever rules already exist, so nothing else needs to change.)

drop policy if exists "guard: admins write roster (insert)" on public.members;
drop policy if exists "guard: admins write roster (update)" on public.members;
drop policy if exists "guard: admins write roster (delete)" on public.members;
create policy "guard: admins write roster (insert)" on public.members
  as restrictive for insert to authenticated with check (public.is_admin());
create policy "guard: admins write roster (update)" on public.members
  as restrictive for update to authenticated using (public.is_admin()) with check (public.is_admin());
create policy "guard: admins write roster (delete)" on public.members
  as restrictive for delete to authenticated using (public.is_admin());

do $$
begin
  if to_regclass('public.app_secrets') is not null then
    execute 'drop policy if exists "guard: admins read key" on public.app_secrets';
    execute 'create policy "guard: admins read key" on public.app_secrets
               as restrictive for select to authenticated using (public.is_admin())';
  end if;
end $$;

do $$
begin
  execute 'drop policy if exists "guard: admins write team photos (insert)" on storage.objects';
  execute 'drop policy if exists "guard: admins write team photos (update)" on storage.objects';
  execute 'drop policy if exists "guard: admins write team photos (delete)" on storage.objects';
  execute $p$create policy "guard: admins write team photos (insert)" on storage.objects
    as restrictive for insert to authenticated
    with check (bucket_id <> 'member-photos' or public.is_admin())$p$;
  execute $p$create policy "guard: admins write team photos (update)" on storage.objects
    as restrictive for update to authenticated
    using (bucket_id <> 'member-photos' or public.is_admin())
    with check (bucket_id <> 'member-photos' or public.is_admin())$p$;
  execute $p$create policy "guard: admins write team photos (delete)" on storage.objects
    as restrictive for delete to authenticated
    using (bucket_id <> 'member-photos' or public.is_admin())$p$;
exception when insufficient_privilege then
  raise warning 'Could not add the team-photo rules (no permission on storage). '
    'Add them by hand: see step 6 in MEMBER-INFO-SETUP.txt.';
end $$;


-- Handy checks --------------------------------------------------------------------
-- Everyone on the list:      select email, name, status, is_officer, info from public.member_info order by name;
-- Make someone an officer:   update public.member_info set is_officer = true where email = 'name@example.com';
