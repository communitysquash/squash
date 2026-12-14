-- Non-player parent/helper accounts and player-key guardian links (migration 079).
-- See docs/architecture.md (identity) and docs/groups.md (messages).
--
-- A. Non-player accounts: member_profiles.account_kind is 'player',
--    'parent' or 'helper'. Parent/helper accounts get a synthetic
--    player_key ('member-<user id>') and a zero-points 'helper' stats row,
--    so the whole points/level/profile machinery includes them without
--    them having a playing profile. Helper roles are granted by admins;
--    helper points are awarded by admins (admin_award_helper_points) and
--    flow through the normal rebuild.
--
-- B. Guardian links by player: community_guardian_links/ requests can
--    target a junior *player* (junior_player_key) with no account yet.
--    When that player later gets a linked account, a trigger fills in
--    junior_user_id automatically.
--
-- C. Guardian power controls: a linked guardian can switch individual
--    powers off for their junior (e.g. private_messages). Deny wins in
--    community_can_use for non-admins. Controls govern *use*, never
--    content: there is no RPC giving a guardian read access to a
--    junior's messages or posts.

alter table public.member_profiles
  add column if not exists account_kind text not null default 'player'
    check (account_kind in ('player', 'parent', 'helper'));

create or replace function public.create_member_profile()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  member_name text;
  sharing_choice boolean;
  chosen_kind text;
  synthetic_key text;
begin
  member_name := nullif(trim(new.raw_user_meta_data ->> 'display_name'), '');
  if member_name is null then
    member_name := coalesce(split_part(new.email, '@', 1), 'Member');
  end if;

  sharing_choice :=
    coalesce(new.raw_user_meta_data ->> 'share_competition_stats', 'true') = 'true';

  chosen_kind := lower(coalesce(new.raw_user_meta_data ->> 'account_kind', 'player'));
  if chosen_kind not in ('player', 'parent', 'helper') then
    chosen_kind := 'player';
  end if;

  synthetic_key := case
    when chosen_kind <> 'player' then 'member-' || new.id::text
  end;

  insert into public.member_profiles (
    user_id,
    display_name,
    share_competition_stats,
    sharing_consent_at,
    account_kind,
    player_key
  )
  values (
    new.id,
    member_name,
    sharing_choice,
    case when sharing_choice then now() else null end,
    chosen_kind,
    synthetic_key
  );

  if synthetic_key is not null then
    insert into public.competition_stats (
      player_key,
      player_name,
      club_id,
      competition,
      season,
      points,
      details
    ) values (
      synthetic_key,
      member_name,
      'general',
      'helper',
      'alltime',
      0,
      jsonb_build_object('source', 'signup')
    );
  end if;

  return new;
end;
$$;

revoke all on function public.create_member_profile()
  from public, anon, authenticated;

create or replace function public.community_set_non_player_account(
  target_kind text default 'parent'
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  assigned_key text;
  profile_record record;
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required';
  end if;
  if lower(coalesce(target_kind, '')) not in ('parent', 'helper') then
    raise exception 'Account kind must be parent or helper';
  end if;

  select * into profile_record
  from public.member_profiles as profile
  where profile.user_id = (select auth.uid())
  for update;
  if not found then
    raise exception 'Member account not found';
  end if;

  assigned_key := profile_record.player_key;
  if assigned_key is null then
    assigned_key := 'member-' || (select auth.uid())::text;
    if not exists (
      select 1
      from public.competition_stats as stats
      where stats.player_key = assigned_key
        and stats.competition = 'helper'
        and stats.season = 'alltime'
    ) then
      insert into public.competition_stats (
        player_key,
        player_name,
        club_id,
        competition,
        season,
        points,
        details
      ) values (
        assigned_key,
        profile_record.display_name,
        'general',
        'helper',
        'alltime',
        0,
        jsonb_build_object('source', 'non_player_signup')
      );
    end if;
  end if;

  update public.member_profiles
  set
    account_kind = lower(target_kind),
    player_key = coalesce(player_key, assigned_key)
  where user_id = (select auth.uid());

  return assigned_key;
end;
$$;

create table if not exists public.community_member_helper_roles (
  user_id uuid not null references auth.users (id) on delete cascade,
  role text not null check (role in (
    'parent_guardian',
    'coach',
    'organiser',
    'welcome_host',
    'scorer',
    'photographer',
    'fixture_secretary',
    'team_captain'
  )),
  granted_by uuid references auth.users (id) on delete set null,
  granted_at timestamptz not null default now(),
  primary key (user_id, role)
);

alter table public.community_member_helper_roles enable row level security;
revoke all on public.community_member_helper_roles from public, anon, authenticated;

create or replace function public.community_user_helper_roles(
  target_user_id uuid
)
returns table (role text, granted_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select roles.role, roles.granted_at
  from public.community_member_helper_roles as roles
  where roles.user_id = target_user_id
  order by roles.role
$$;

create or replace function public.admin_set_helper_role(
  target_user_id uuid,
  role_name text,
  grant_role boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;
  if role_name not in (
    'parent_guardian',
    'coach',
    'organiser',
    'welcome_host',
    'scorer',
    'photographer',
    'fixture_secretary',
    'team_captain'
  ) then
    raise exception 'Unknown helper role';
  end if;
  if not exists (select 1 from public.member_profiles where user_id = target_user_id) then
    raise exception 'Member account not found';
  end if;

  if grant_role then
    insert into public.community_member_helper_roles (user_id, role, granted_by)
    values (target_user_id, role_name, (select auth.uid()))
    on conflict (user_id, role) do nothing;
  else
    delete from public.community_member_helper_roles
    where user_id = target_user_id
      and role = role_name;
  end if;
end;
$$;

create or replace function public.admin_search_helper_members(
  search_text text default ''
)
returns table (
  user_id uuid,
  display_name text,
  player_key text,
  account_kind text,
  roles text[]
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;

  return query
  select
    profile.user_id,
    profile.display_name,
    profile.player_key,
    profile.account_kind,
    coalesce(
      array_agg(roles.role order by roles.role) filter (where roles.role is not null),
      '{}'::text[]
    )
  from public.member_profiles as profile
  left join auth.users as account on account.id = profile.user_id
  left join public.community_member_helper_roles as roles
    on roles.user_id = profile.user_id
  where coalesce(search_text, '') = ''
     or profile.display_name ilike '%' || search_text || '%'
     or account.email ilike '%' || search_text || '%'
     or profile.player_key ilike '%' || search_text || '%'
  group by profile.user_id, profile.display_name, profile.player_key, profile.account_kind
  order by lower(profile.display_name)
  limit 20;
end;
$$;

create or replace function public.admin_award_helper_points(
  target_user_id uuid,
  points_amount integer,
  reason_text text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_profile record;
  assigned_key text;
  configured_rules jsonb;
  old_summaries jsonb;
  old_competition_totals jsonb;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;
  if points_amount is null or points_amount not between 1 and 10000 then
    raise exception 'Helper points must be between 1 and 10000';
  end if;
  if char_length(trim(coalesce(reason_text, ''))) not between 1 and 200 then
    raise exception 'Give a short reason for the award';
  end if;

  select * into target_profile
  from public.member_profiles as profile
  where profile.user_id = target_user_id
  for update;
  if not found then
    raise exception 'Member account not found';
  end if;

  assigned_key := target_profile.player_key;
  if assigned_key is null then
    assigned_key := 'member-' || target_user_id::text;
    update public.member_profiles
    set
      player_key = assigned_key,
      account_kind = case when account_kind = 'player' then 'helper' else account_kind end
    where user_id = target_user_id;
  end if;

  select rules into configured_rules
  from public.community_points_rules
  where singleton = true;
  if configured_rules is null then
    raise exception 'Community Points rules have not been loaded';
  end if;

  select coalesce(jsonb_agg(to_jsonb(summary)), '[]'::jsonb)
  into old_summaries
  from public.player_summaries as summary;
  select coalesce(jsonb_agg(to_jsonb(totals)), '[]'::jsonb)
  into old_competition_totals
  from (
    select player_key, competition, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key, competition
  ) as totals;

  insert into public.competition_stats (
    player_key,
    player_name,
    club_id,
    competition,
    season,
    points,
    details
  ) values (
    assigned_key,
    target_profile.display_name,
    'general',
    'helper',
    'alltime',
    points_amount,
    jsonb_build_object(
      'source', 'helper_award',
      'reason', trim(reason_text),
      'awarded_by', (select auth.uid())::text
    )
  );

  perform public.community_points_rebuild(
    configured_rules,
    old_summaries,
    old_competition_totals
  );
end;
$$;

alter table public.community_guardian_requests
  add column if not exists requested_junior_player_key text;

alter table public.community_guardian_requests
  alter column requested_junior_email drop not null;

do $$
begin
  alter table public.community_guardian_requests
    add constraint community_guardian_requests_target_check
    check (
      requested_junior_email is not null
      or requested_junior_player_key is not null
    );
exception
  when duplicate_object then null;
end;
$$;

create unique index if not exists community_guardian_requests_pending_player_idx
  on public.community_guardian_requests (guardian_user_id, requested_junior_player_key)
  where status = 'pending' and requested_junior_player_key is not null;

alter table public.community_guardian_links
  add column if not exists junior_player_key text;

alter table public.community_guardian_links
  add column if not exists link_id uuid not null default gen_random_uuid();

alter table public.community_guardian_links
  drop constraint if exists community_guardian_links_pkey;

alter table public.community_guardian_links
  add primary key (link_id);

alter table public.community_guardian_links
  alter column junior_user_id drop not null;

update public.community_guardian_links as links
set junior_player_key = profile.player_key
from public.member_profiles as profile
where profile.user_id = links.junior_user_id
  and links.junior_player_key is null
  and profile.player_key is not null;

do $$
begin
  alter table public.community_guardian_links
    add constraint community_guardian_links_target_check
    check (junior_user_id is not null or junior_player_key is not null);
exception
  when duplicate_object then null;
end;
$$;

create unique index if not exists community_guardian_links_user_unique
  on public.community_guardian_links (guardian_user_id, junior_user_id)
  where junior_user_id is not null;

create unique index if not exists community_guardian_links_player_unique
  on public.community_guardian_links (guardian_user_id, junior_player_key)
  where junior_player_key is not null;

create or replace function public.community_guardian_link_backfill_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.community_guardian_links as links
  set junior_user_id = new.user_id
  where links.junior_user_id is null
    and links.junior_player_key is not null
    and public.community_resolve_player_key(links.junior_player_key)
      = public.community_resolve_player_key(new.player_key);
  return new;
end;
$$;

drop trigger if exists community_guardian_link_backfill_user
  on public.member_profiles;
create trigger community_guardian_link_backfill_user
after update of player_key on public.member_profiles
for each row
when (new.player_key is not null)
execute function public.community_guardian_link_backfill_user();

create or replace function public.community_request_guardian_link_to_player(
  junior_player_name text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  resolved_target text := public.community_resolve_player_key(
    lower(trim(coalesce(junior_player_name, '')))
  );
  viewer_key text;
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required to request an account link';
  end if;
  if resolved_target is null or resolved_target = '' then
    raise exception 'Enter the junior player’s name as it appears in the stats';
  end if;
  if not exists (
    select 1 from public.competition_stats as stats
    where public.community_resolve_player_key(stats.player_key) = resolved_target
  ) and not exists (
    select 1 from public.team_match_stats as team
    where public.community_resolve_player_key(team.player_key) = resolved_target
  ) then
    raise exception 'Player profile not found';
  end if;

  select public.community_resolve_player_key(profile.player_key)
  into viewer_key
  from public.member_profiles as profile
  where profile.user_id = (select auth.uid());

  if viewer_key is not null and viewer_key = resolved_target then
    raise exception 'You cannot link your account to yourself';
  end if;

  insert into public.community_guardian_requests (
    guardian_user_id,
    requested_junior_email,
    requested_junior_player_key
  )
  values ((select auth.uid()), null, resolved_target)
  on conflict (guardian_user_id, requested_junior_player_key)
    where status = 'pending' and requested_junior_player_key is not null
  do nothing;
end;
$$;

drop function if exists public.admin_list_guardian_link_requests();
create function public.admin_list_guardian_link_requests()
returns table (
  request_id uuid,
  guardian_user_id uuid,
  guardian_name text,
  guardian_email text,
  requested_junior_email text,
  requested_junior_player_key text,
  junior_name text,
  status text,
  created_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;

  return query
  select
    request.request_id,
    request.guardian_user_id,
    coalesce(profile.display_name, account.email::text)::text,
    account.email::text,
    request.requested_junior_email,
    request.requested_junior_player_key,
    coalesce(
      (
        select min(stats.player_name)
        from public.competition_stats as stats
        where public.community_resolve_player_key(stats.player_key)
          = request.requested_junior_player_key
      ),
      public.community_member_name(request.junior_user_id)
    )::text,
    request.status,
    request.created_at
  from public.community_guardian_requests as request
  join auth.users as account on account.id = request.guardian_user_id
  left join public.member_profiles as profile on profile.user_id = request.guardian_user_id
  where request.status = 'pending'
  order by request.created_at;
end;
$$;

create or replace function public.admin_resolve_guardian_link_to_player(
  target_request_id uuid,
  approve_request boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  request_record record;
  target_user_id uuid;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;

  select * into request_record
  from public.community_guardian_requests as request
  where request.request_id = target_request_id
    and request.status = 'pending'
    and request.requested_junior_player_key is not null
  for update;
  if not found then
    raise exception 'Pending player guardian link request not found';
  end if;

  if not approve_request then
    update public.community_guardian_requests
    set status = 'declined', resolved_at = now(), resolved_by = (select auth.uid())
    where request_id = target_request_id;
    return;
  end if;

  select profile.user_id into target_user_id
  from public.member_profiles as profile
  where public.community_resolve_player_key(profile.player_key)
    = request_record.requested_junior_player_key
  limit 1;

  if target_user_id = request_record.guardian_user_id then
    raise exception 'Choose a different junior player';
  end if;

  insert into public.community_guardian_links (
    guardian_user_id,
    junior_user_id,
    junior_player_key
  ) values (
    request_record.guardian_user_id,
    target_user_id,
    request_record.requested_junior_player_key
  )
  on conflict (guardian_user_id, junior_player_key)
    where junior_player_key is not null
  do update
  set junior_user_id = coalesce(
    public.community_guardian_links.junior_user_id,
    excluded.junior_user_id
  );

  update public.community_guardian_requests
  set
    status = 'linked',
    junior_user_id = target_user_id,
    resolved_at = now(),
    resolved_by = (select auth.uid())
  where request_id = target_request_id;
end;
$$;

create table public.community_guardian_power_controls (
  guardian_user_id uuid not null references auth.users (id) on delete cascade,
  junior_user_id uuid references auth.users (id) on delete cascade,
  junior_player_key text,
  ability_id text not null references public.community_progression_rules (ability_id),
  allowed boolean not null,
  updated_at timestamptz not null default now(),
  check (junior_user_id is not null or junior_player_key is not null)
);

create unique index if not exists community_guardian_power_user_unique
  on public.community_guardian_power_controls (guardian_user_id, junior_user_id, ability_id)
  where junior_user_id is not null;

create unique index if not exists community_guardian_power_player_unique
  on public.community_guardian_power_controls (guardian_user_id, junior_player_key, ability_id)
  where junior_player_key is not null;

alter table public.community_guardian_power_controls enable row level security;
revoke all on public.community_guardian_power_controls from public, anon, authenticated;

create or replace function public.community_set_junior_power(
  target_junior_user_id uuid default null,
  target_junior_player_key text default null,
  ability_id text default null,
  allowed boolean default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  resolved_target text;
  stored_user_id uuid := target_junior_user_id;
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required';
  end if;
  if ability_id is null or not exists (
    select 1 from public.community_progression_rules as rules
    where rules.ability_id = ability_id
  ) then
    raise exception 'Unknown power';
  end if;
  if allowed is null then
    raise exception 'Say whether the power is allowed';
  end if;

  if target_junior_player_key is not null and btrim(target_junior_player_key) <> '' then
    resolved_target := public.community_resolve_player_key(
      lower(trim(target_junior_player_key))
    );
  end if;

  if stored_user_id is not null then
    select public.community_resolve_player_key(profile.player_key)
    into resolved_target
    from public.member_profiles as profile
    where profile.user_id = stored_user_id;
  end if;

  if stored_user_id is null and resolved_target is not null then
    select profile.user_id into stored_user_id
    from public.member_profiles as profile
    where public.community_resolve_player_key(profile.player_key) = resolved_target
    limit 1;
  end if;

  if stored_user_id is null and resolved_target is null then
    raise exception 'Choose a junior account or player';
  end if;

  if not exists (
    select 1
    from public.community_guardian_links as links
    left join public.member_profiles as junior_profile
      on junior_profile.user_id = links.junior_user_id
    where links.guardian_user_id = (select auth.uid())
      and (
        (stored_user_id is not null and links.junior_user_id = stored_user_id)
        or (
          resolved_target is not null
          and (
            links.junior_player_key = resolved_target
            or public.community_resolve_player_key(
                 coalesce(links.junior_player_key, junior_profile.player_key)
               ) = resolved_target
          )
        )
      )
  ) then
    raise exception 'You do not manage this junior';
  end if;

  delete from public.community_guardian_power_controls as controls
  where controls.guardian_user_id = (select auth.uid())
    and controls.ability_id = ability_id
    and (
      (stored_user_id is not null and controls.junior_user_id = stored_user_id)
      or (resolved_target is not null and controls.junior_player_key = resolved_target)
    );

  insert into public.community_guardian_power_controls (
    guardian_user_id,
    junior_user_id,
    junior_player_key,
    ability_id,
    allowed,
    updated_at
  ) values (
    (select auth.uid()),
    stored_user_id,
    resolved_target,
    ability_id,
    allowed,
    now()
  );
end;
$$;

drop function if exists public.community_list_guardian_children();
create function public.community_list_guardian_children()
returns table (
  junior_user_id uuid,
  junior_player_key text,
  junior_name text,
  player_linked boolean,
  has_account boolean,
  member_level integer,
  forum_enabled boolean,
  avatar_status text,
  approved_avatar_path text,
  powers jsonb
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  viewer_id uuid := (select auth.uid());
begin
  if viewer_id is null then
    raise exception 'Sign in is required';
  end if;

  return query
  with linked_children as (
    select
      links.junior_user_id,
      public.community_resolve_player_key(
        coalesce(links.junior_player_key, junior_profile.player_key)
      ) as resolved_key,
      junior_profile.display_name,
      junior_profile.player_key is not null
        or links.junior_player_key is not null as player_linked,
      junior_profile.user_id is not null as has_account,
      coalesce(summary.level, 1)::integer as member_level,
      coalesce(junior_profile.forum_enabled, true) as forum_enabled
    from public.community_guardian_links as links
    left join public.member_profiles as junior_profile
      on junior_profile.user_id = links.junior_user_id
    left join public.player_summaries as summary
      on summary.player_key = public.community_resolve_player_key(
           coalesce(links.junior_player_key, junior_profile.player_key)
         )
    where links.guardian_user_id = viewer_id
  ),
  powers_by_child as (
    select
      child.resolved_key,
      child.junior_user_id,
      jsonb_agg(
        jsonb_build_object(
          'ability_id', rules.ability_id,
          'description', rules.description,
          'minimum_level', rules.minimum_level,
          'unlocked', child.member_level >= rules.minimum_level,
          'allowed', child.member_level >= rules.minimum_level and not exists (
            select 1
            from public.community_guardian_power_controls as controls
            where controls.guardian_user_id = viewer_id
              and controls.ability_id = rules.ability_id
              and not controls.allowed
              and (
                controls.junior_user_id = child.junior_user_id
                or (
                  child.resolved_key is not null
                  and controls.junior_player_key = child.resolved_key
                )
              )
          )
        )
        order by rules.minimum_level, rules.ability_id
      ) as powers
    from linked_children as child
    cross join public.community_progression_rules as rules
    where rules.is_live
    group by child.resolved_key, child.junior_user_id
  )
  select
    child.junior_user_id,
    child.resolved_key,
    coalesce(
      child.display_name,
      (
        select min(stats.player_name)
        from public.competition_stats as stats
        where stats.player_key = child.resolved_key
      ),
      (
        select min(team.player_name)
        from public.team_match_stats as team
        where team.player_key = child.resolved_key
      ),
      'Community player'
    ),
    child.player_linked,
    child.has_account,
    child.member_level,
    child.forum_enabled,
    latest.status,
    approved.object_path,
    coalesce(powers.powers, '[]'::jsonb)
  from linked_children as child
  left join powers_by_child as powers
    on powers.resolved_key is not distinct from child.resolved_key
   and powers.junior_user_id is not distinct from child.junior_user_id
  left join lateral (
    select avatar.status
    from public.community_avatars as avatar
    where avatar.user_id = child.junior_user_id
    order by avatar.submitted_at desc
    limit 1
  ) as latest on true
  left join lateral (
    select avatar.object_path
    from public.community_avatars as avatar
    where avatar.user_id = child.junior_user_id
      and avatar.status = 'approved'
    order by avatar.reviewed_at desc nulls last
    limit 1
  ) as approved on true
  order by lower(coalesce(child.display_name, ''));
end;
$$;

create or replace function public.community_can_use(ability text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when public.is_member_admin() then exists (
      select 1
      from public.community_progression_rules as rules
      where rules.ability_id = ability
        and rules.is_live
    )
    else public.community_has_linked_player()
      and not exists (
        select 1
        from public.community_guardian_power_controls as controls
        where controls.ability_id = ability
          and not controls.allowed
          and (
            controls.junior_user_id = (select auth.uid())
            or (
              controls.junior_player_key is not null
              and controls.junior_player_key = (
                select public.community_resolve_player_key(profile.player_key)
                from public.member_profiles as profile
                where profile.user_id = (select auth.uid())
                  and profile.player_key is not null
              )
            )
          )
      )
      and coalesce(
        (
          select summary.level
          from public.member_profiles as profile
          left join public.player_summaries as summary
            on summary.player_key = profile.player_key
          where profile.user_id = (select auth.uid())
        ),
        1
      ) >= coalesce(
        (
          select rules.minimum_level
          from public.community_progression_rules as rules
          where rules.ability_id = ability
            and rules.is_live
        ),
        2147483647
      )
  end;
$$;

revoke all on function public.community_set_non_player_account(text) from public, anon, authenticated;
revoke all on function public.community_user_helper_roles(uuid) from public, anon, authenticated;
revoke all on function public.admin_set_helper_role(uuid, text, boolean) from public, anon, authenticated;
revoke all on function public.admin_search_helper_members(text) from public, anon, authenticated;
revoke all on function public.admin_award_helper_points(uuid, integer, text) from public, anon, authenticated;
revoke all on function public.community_request_guardian_link_to_player(text) from public, anon, authenticated;
revoke all on function public.admin_list_guardian_link_requests() from public, anon, authenticated;
revoke all on function public.admin_resolve_guardian_link_to_player(uuid, boolean) from public, anon, authenticated;
revoke all on function public.community_list_guardian_children() from public, anon, authenticated;
revoke all on function public.community_set_junior_power(uuid, text, text, boolean) from public, anon, authenticated;
revoke all on function public.community_can_use(text) from public, anon, authenticated;

grant execute on function public.community_set_non_player_account(text) to authenticated;
grant execute on function public.community_user_helper_roles(uuid) to authenticated;
grant execute on function public.admin_set_helper_role(uuid, text, boolean) to authenticated;
grant execute on function public.admin_search_helper_members(text) to authenticated;
grant execute on function public.admin_award_helper_points(uuid, integer, text) to authenticated;
grant execute on function public.community_request_guardian_link_to_player(text) to authenticated;
grant execute on function public.admin_list_guardian_link_requests() to authenticated;
grant execute on function public.admin_resolve_guardian_link_to_player(uuid, boolean) to authenticated;
grant execute on function public.community_list_guardian_children() to authenticated;
grant execute on function public.community_set_junior_power(uuid, text, text, boolean) to authenticated;
grant execute on function public.community_can_use(text) to authenticated;

drop function if exists public.community_list_guardian_requests();
create function public.community_list_guardian_requests()
returns table (
  request_id uuid,
  requested_junior_email text,
  requested_junior_player_key text,
  status text,
  created_at timestamptz,
  junior_name text
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    request.request_id,
    request.requested_junior_email,
    request.requested_junior_player_key,
    request.status,
    request.created_at,
    coalesce(
      (
        select min(stats.player_name)
        from public.competition_stats as stats
        where public.community_resolve_player_key(stats.player_key)
          = request.requested_junior_player_key
      ),
      public.community_member_name(request.junior_user_id)
    ) as junior_name
  from public.community_guardian_requests as request
  where request.guardian_user_id = (select auth.uid())
  order by request.created_at desc;
$$;

revoke all on function public.community_list_guardian_requests()
  from public, anon, authenticated;
grant execute on function public.community_list_guardian_requests()
  to authenticated;
