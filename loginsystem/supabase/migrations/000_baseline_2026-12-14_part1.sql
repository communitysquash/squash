-- Baseline part 1 of 4 (2026-12-14).
-- FRESH DATABASES ONLY: run parts 1-4 in order, then numbered migrations
-- from 065 onwards. Do NOT run on the existing production database,
-- which already has these applied. Original files are archived in
-- migrations/archive-001-064/.
-- ===== 001_member_access.sql =====
-- Member access and competition-stat privacy.
-- Apply this in the Supabase SQL Editor before connecting the web app.

create table if not exists public.member_profiles (
  user_id uuid primary key references auth.users (id) on delete cascade,
  display_name text not null,
  share_competition_stats boolean not null default true,
  player_key text unique,
  role text not null default 'member' check (role in ('member', 'admin')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  sharing_consent_at timestamptz
);

create table if not exists public.competition_stats (
  id bigint generated always as identity primary key,
  player_key text not null,
  player_name text not null,
  competition text not null,
  season text not null,
  points numeric,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create index if not exists competition_stats_player_key_idx
  on public.competition_stats (player_key);

create table if not exists public.player_summaries (
  player_key text primary key,
  level integer not null default 1,
  total_points numeric not null default 0,
  rank integer,
  updated_at timestamptz not null default now()
);

alter table public.player_summaries enable row level security;

alter table public.member_profiles enable row level security;
alter table public.competition_stats enable row level security;

revoke all on public.member_profiles from anon, authenticated;
grant select on public.member_profiles to authenticated;
grant update (display_name, share_competition_stats)
  on public.member_profiles to authenticated;

revoke all on public.competition_stats from anon, authenticated;
grant all on public.competition_stats to service_role;
revoke all on public.player_summaries from anon, authenticated;
grant all on public.player_summaries to service_role;

create or replace function public.is_member_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.member_profiles
    where user_id = (select auth.uid())
      and role = 'admin'
  );
$$;

revoke all on function public.is_member_admin() from public, anon;
grant execute on function public.is_member_admin() to authenticated;

drop policy if exists "Members can read their own profile"
  on public.member_profiles;
create policy "Members can read their own profile"
  on public.member_profiles
  for select
  to authenticated
  using (user_id = (select auth.uid()) or (select public.is_member_admin()));

drop policy if exists "Members can update their own profile"
  on public.member_profiles;
create policy "Members can update their own profile"
  on public.member_profiles
  for update
  to authenticated
  using (user_id = (select auth.uid()) or (select public.is_member_admin()))
  with check (user_id = (select auth.uid()) or (select public.is_member_admin()));

create or replace function public.set_member_profile_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at := now();
  if new.share_competition_stats is distinct from old.share_competition_stats then
    new.sharing_consent_at :=
      case when new.share_competition_stats then now() else null end;
  end if;
  return new;
end;
$$;

revoke all on function public.set_member_profile_updated_at()
  from public, anon, authenticated;

drop trigger if exists member_profile_updated_at on public.member_profiles;
create trigger member_profile_updated_at
before update on public.member_profiles
for each row execute function public.set_member_profile_updated_at();

create or replace function public.create_member_profile()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  member_name text;
  sharing_choice boolean;
begin
  member_name := nullif(trim(new.raw_user_meta_data ->> 'display_name'), '');
  if member_name is null then
    member_name := coalesce(split_part(new.email, '@', 1), 'Member');
  end if;

  sharing_choice :=
    coalesce(new.raw_user_meta_data ->> 'share_competition_stats', 'true') = 'true';

  insert into public.member_profiles (
    user_id,
    display_name,
    share_competition_stats,
    sharing_consent_at
  )
  values (
    new.id,
    member_name,
    sharing_choice,
    case when sharing_choice then now() else null end
  );

  return new;
end;
$$;

revoke all on function public.create_member_profile()
  from public, anon, authenticated;

drop trigger if exists on_auth_user_created_member_profile on auth.users;
create trigger on_auth_user_created_member_profile
after insert on auth.users
for each row execute function public.create_member_profile();

create or replace view public.member_competition_stats
with (security_invoker = false)
as
select
  case
    when member.share_competition_stats then stats.player_name
    else 'Anonymous player'
  end as player_name,
  stats.competition,
  stats.season,
  stats.points
from public.competition_stats as stats
left join public.member_profiles as member
  on member.player_key = stats.player_key;

revoke all on public.member_competition_stats from public, anon;
grant select on public.member_competition_stats to authenticated;

create or replace view public.my_player_summary
with (security_invoker = false)
as
select summary.level, summary.total_points, summary.rank
from public.member_profiles as profile
join public.player_summaries as summary
  on summary.player_key = profile.player_key
where profile.user_id = (select auth.uid());

revoke all on public.my_player_summary from public, anon;
grant select on public.my_player_summary to authenticated;

create or replace function public.admin_list_members()
returns table (
  user_id uuid,
  email text,
  display_name text,
  share_competition_stats boolean,
  player_key text,
  player_name text,
  created_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    profile.user_id,
    account.email::text,
    profile.display_name,
    profile.share_competition_stats,
    profile.player_key,
    stats.player_name,
    profile.created_at
  from public.member_profiles as profile
  join auth.users as account on account.id = profile.user_id
  left join lateral (
    select competition_stats.player_name
    from public.competition_stats
    where competition_stats.player_key = profile.player_key
    limit 1
  ) as stats on true
  where public.is_member_admin()
  order by profile.created_at;
$$;

create or replace function public.admin_list_player_keys()
returns table (player_key text, player_name text)
language sql
stable
security definer
set search_path = ''
as $$
  select stats.player_key, min(stats.player_name) as player_name
  from public.competition_stats as stats
  where public.is_member_admin()
  group by stats.player_key
  order by min(stats.player_name);
$$;

create or replace function public.admin_link_member(
  target_user_id uuid,
  target_player_key text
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

  if target_player_key is not null and not exists (
    select 1
    from public.competition_stats
    where player_key = target_player_key
  ) then
    raise exception 'Player record not found';
  end if;

  update public.member_profiles
  set player_key = target_player_key
  where user_id = target_user_id;

  if not found then
    raise exception 'Member account not found';
  end if;
end;
$$;

revoke all on function public.admin_list_members() from public, anon;
revoke all on function public.admin_list_player_keys() from public, anon;
revoke all on function public.admin_link_member(uuid, text) from public, anon;
grant execute on function public.admin_list_members() to authenticated;
grant execute on function public.admin_list_player_keys() to authenticated;
grant execute on function public.admin_link_member(uuid, text) to authenticated;

-- After your first verified account exists, promote it in the SQL Editor:
-- update public.member_profiles
-- set role = 'admin'
-- where user_id = (
--   select id from auth.users where email = 'YOUR-EMAIL-ADDRESS'
-- );

-- ===== 002_member_stats_import.sql =====
-- Publish safely imported historic competition data to signed-in members.
-- Run after 001_member_access.sql in the Supabase SQL Editor.

create or replace function public.admin_replace_competition_data(
  stat_rows jsonb,
  summary_rows jsonb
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

  if jsonb_typeof(stat_rows) is distinct from 'array'
    or jsonb_typeof(summary_rows) is distinct from 'array' then
    raise exception 'Competition data must be supplied as arrays';
  end if;

  if jsonb_array_length(stat_rows) > 50000
    or jsonb_array_length(summary_rows) > 20000 then
    raise exception 'Competition import is larger than the allowed limit';
  end if;

  delete from public.competition_stats
  where id is not null;
  delete from public.player_summaries
  where player_key is not null;

  insert into public.competition_stats (
    player_key,
    player_name,
    competition,
    season,
    points,
    details
  )
  select
    imported.player_key,
    imported.player_name,
    imported.competition,
    imported.season,
    imported.points,
    coalesce(imported.details, '{}'::jsonb)
  from jsonb_to_recordset(stat_rows) as imported(
    player_key text,
    player_name text,
    competition text,
    season text,
    points numeric,
    details jsonb
  );

  insert into public.player_summaries (
    player_key,
    level,
    total_points,
    rank
  )
  select
    imported.player_key,
    imported.level,
    imported.total_points,
    imported.rank
  from jsonb_to_recordset(summary_rows) as imported(
    player_key text,
    level integer,
    total_points numeric,
    rank integer
  );
end;
$$;

revoke all on function public.admin_replace_competition_data(jsonb, jsonb)
  from public, anon;
grant execute on function public.admin_replace_competition_data(jsonb, jsonb)
  to authenticated;

create or replace view public.member_competition_stats
with (security_invoker = false)
as
select
  case
    when coalesce(member.share_competition_stats, true) then stats.player_name
    else 'Anonymous player'
  end as player_name,
  case stats.competition
    when 'peteroberts' then 'Wednesday Handicap'
    when 'sltc' then 'Squash Levels Team Challenge'
    when 'generationcup' then 'Generation Cup'
    when 'juniorclubnight' then 'Junior Handicap'
    when 'racketballclubnight' then 'Racketball Handicap'
    when 'boxleagues' then 'Box Leagues'
    else stats.competition
  end as competition,
  stats.season,
  stats.points,
  stats.competition as competition_id,
  stats.details
from public.competition_stats as stats
left join public.member_profiles as member
  on member.player_key = stats.player_key;

revoke all on public.member_competition_stats from public, anon;
grant select on public.member_competition_stats to authenticated;

create or replace view public.member_leaderboard
with (security_invoker = false)
as
select
  summary.rank,
  case
    when coalesce(member.share_competition_stats, true) then coalesce(
      (
        select min(stats.player_name)
        from public.competition_stats as stats
        where stats.player_key = summary.player_key
      ),
      member.display_name
    )
    else 'Anonymous player'
  end as player_name,
  summary.level,
  summary.total_points
from public.player_summaries as summary
left join public.member_profiles as member
  on member.player_key = summary.player_key;

revoke all on public.member_leaderboard from public, anon;
grant select on public.member_leaderboard to authenticated;

create or replace view public.member_player_profiles
with (security_invoker = false)
as
select
  summary.player_key,
  coalesce(
    (
      select min(stats.player_name)
      from public.competition_stats as stats
      where stats.player_key = summary.player_key
    ),
    member.display_name
  ) as player_name,
  summary.level,
  summary.total_points,
  summary.rank,
  coalesce(
    (
      select jsonb_agg(
        jsonb_build_object(
          'competition_id', stats.competition,
          'competition',
            case stats.competition
              when 'peteroberts' then 'Wednesday Handicap'
              when 'sltc' then 'Squash Levels Team Challenge'
              when 'generationcup' then 'Generation Cup'
              when 'juniorclubnight' then 'Junior Handicap'
              when 'racketballclubnight' then 'Racketball Handicap'
              when 'boxleagues' then 'Box Leagues'
              else stats.competition
            end,
          'season', stats.season,
          'points', stats.points,
          'details', stats.details
        )
        order by stats.season desc
      )
      from public.competition_stats as stats
      where stats.player_key = summary.player_key
    ),
    '[]'::jsonb
  ) as results
from public.player_summaries as summary
left join public.member_profiles as member
  on member.player_key = summary.player_key
where coalesce(member.share_competition_stats, true);

revoke all on public.member_player_profiles from public, anon;
grant select on public.member_player_profiles to authenticated;

-- ===== 003_allow_member_stats_refresh.sql =====
-- Fix the protected import function so Supabase's safe-update rule accepts
-- replacing the complete imported dataset. Run after migrations 001 and 002.

create or replace function public.admin_replace_competition_data(
  stat_rows jsonb,
  summary_rows jsonb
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

  if jsonb_typeof(stat_rows) is distinct from 'array'
    or jsonb_typeof(summary_rows) is distinct from 'array' then
    raise exception 'Competition data must be supplied as arrays';
  end if;

  if jsonb_array_length(stat_rows) > 50000
    or jsonb_array_length(summary_rows) > 20000 then
    raise exception 'Competition import is larger than the allowed limit';
  end if;

  delete from public.competition_stats
  where id is not null;
  delete from public.player_summaries
  where player_key is not null;

  insert into public.competition_stats (
    player_key,
    player_name,
    competition,
    season,
    points,
    details
  )
  select
    imported.player_key,
    imported.player_name,
    imported.competition,
    imported.season,
    imported.points,
    coalesce(imported.details, '{}'::jsonb)
  from jsonb_to_recordset(stat_rows) as imported(
    player_key text,
    player_name text,
    competition text,
    season text,
    points numeric,
    details jsonb
  );

  insert into public.player_summaries (
    player_key,
    level,
    total_points,
    rank
  )
  select
    imported.player_key,
    imported.level,
    imported.total_points,
    imported.rank
  from jsonb_to_recordset(summary_rows) as imported(
    player_key text,
    level integer,
    total_points numeric,
    rank integer
  );
end;
$$;

-- ===== 004_show_names_unless_opted_out.sql =====
-- Names are visible unless a linked player explicitly chooses to hide theirs.
-- Run after migrations 001, 002, and 003.

alter table public.member_profiles
  alter column share_competition_stats set default true;

create or replace function public.create_member_profile()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  member_name text;
  sharing_choice boolean;
begin
  member_name := nullif(trim(new.raw_user_meta_data ->> 'display_name'), '');
  if member_name is null then
    member_name := coalesce(split_part(new.email, '@', 1), 'Member');
  end if;

  sharing_choice :=
    coalesce(new.raw_user_meta_data ->> 'share_competition_stats', 'true') = 'true';

  insert into public.member_profiles (
    user_id,
    display_name,
    share_competition_stats,
    sharing_consent_at
  )
  values (
    new.id,
    member_name,
    sharing_choice,
    case when sharing_choice then now() else null end
  );

  return new;
end;
$$;

create or replace view public.member_competition_stats
with (security_invoker = false)
as
select
  case
    when coalesce(member.share_competition_stats, true)
      then stats.player_name
    else 'Anonymous player'
  end as player_name,
  case stats.competition
    when 'peteroberts' then 'Wednesday Handicap'
    when 'sltc' then 'Squash Levels Team Challenge'
    when 'generationcup' then 'Generation Cup'
    when 'juniorclubnight' then 'Junior Handicap'
    when 'racketballclubnight' then 'Racketball Handicap'
    when 'boxleagues' then 'Box Leagues'
    else stats.competition
  end as competition,
  stats.season,
  stats.points,
  stats.competition as competition_id,
  stats.details
from public.competition_stats as stats
left join public.member_profiles as member
  on member.player_key = stats.player_key;

revoke all on public.member_competition_stats from public, anon;
grant select on public.member_competition_stats to authenticated;

create or replace view public.member_leaderboard
with (security_invoker = false)
as
select
  summary.rank,
  case
    when coalesce(member.share_competition_stats, true) then coalesce(
      (
        select min(stats.player_name)
        from public.competition_stats as stats
        where stats.player_key = summary.player_key
      ),
      member.display_name
    )
    else 'Anonymous player'
  end as player_name,
  summary.level,
  summary.total_points
from public.player_summaries as summary
left join public.member_profiles as member
  on member.player_key = summary.player_key;

revoke all on public.member_leaderboard from public, anon;
grant select on public.member_leaderboard to authenticated;

create or replace view public.member_player_profiles
with (security_invoker = false)
as
select
  summary.player_key,
  coalesce(
    (
      select min(stats.player_name)
      from public.competition_stats as stats
      where stats.player_key = summary.player_key
    ),
    member.display_name
  ) as player_name,
  summary.level,
  summary.total_points,
  summary.rank,
  coalesce(
    (
      select jsonb_agg(
        jsonb_build_object(
          'competition_id', stats.competition,
          'competition',
            case stats.competition
              when 'peteroberts' then 'Wednesday Handicap'
              when 'sltc' then 'Squash Levels Team Challenge'
              when 'generationcup' then 'Generation Cup'
              when 'juniorclubnight' then 'Junior Handicap'
              when 'racketballclubnight' then 'Racketball Handicap'
              when 'boxleagues' then 'Box Leagues'
              else stats.competition
            end,
          'season', stats.season,
          'points', stats.points,
          'details', stats.details
        )
        order by stats.season desc
      )
      from public.competition_stats as stats
      where stats.player_key = summary.player_key
    ),
    '[]'::jsonb
  ) as results
from public.player_summaries as summary
left join public.member_profiles as member
  on member.player_key = summary.player_key
where coalesce(member.share_competition_stats, true);

revoke all on public.member_player_profiles from public, anon;
grant select on public.member_player_profiles to authenticated;

-- ===== 005_my_competition_neighborhoods.sql =====
-- Let members view their own results and the nearby ranked results only.
-- Run after 004_show_names_unless_opted_out.sql.

create or replace function public.my_competition_neighborhoods()
returns table (
  competition_id text,
  competition text,
  season text,
  rank_position bigint,
  place text,
  player_name text,
  points numeric,
  details jsonb,
  is_your_result boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  with my_profile as (
    select profile.player_key
    from public.member_profiles as profile
    where profile.user_id = (select auth.uid())
  ),
  ranked_results as (
    select
      stats.id,
      stats.player_key,
      stats.competition,
      stats.season,
      stats.points,
      stats.details,
      nullif(stats.details ->> 'place', '') as place,
      case
        when coalesce(member.share_competition_stats, true)
          then stats.player_name
        else 'Anonymous player'
      end as visible_player_name,
      row_number() over (
        partition by stats.competition, stats.season
        order by
          case
            when (stats.details ->> 'place') ~ '^[0-9]+([.][0-9]+)?$'
              then (stats.details ->> 'place')::numeric
            else null
          end asc nulls last,
          stats.points desc nulls last,
          stats.id
      ) as rank_position
    from public.competition_stats as stats
    left join public.member_profiles as member
      on member.player_key = stats.player_key
    where stats.points is not null
  ),
  my_positions as (
    select
      ranked_results.competition,
      ranked_results.season,
      ranked_results.rank_position
    from ranked_results
    join my_profile
      on my_profile.player_key = ranked_results.player_key
  )
  select
    ranked_results.competition,
    case ranked_results.competition
      when 'peteroberts' then 'Wednesday Handicap'
      when 'sltc' then 'Squash Levels Team Challenge'
      when 'generationcup' then 'Generation Cup'
      when 'juniorclubnight' then 'Junior Handicap'
      when 'racketballclubnight' then 'Racketball Handicap'
      when 'boxleagues' then 'Box Leagues'
      else ranked_results.competition
    end,
    ranked_results.season,
    ranked_results.rank_position,
    ranked_results.place,
    ranked_results.visible_player_name,
    ranked_results.points,
    ranked_results.details,
    ranked_results.player_key = my_profile.player_key
  from ranked_results
  join my_positions
    on my_positions.competition = ranked_results.competition
    and my_positions.season = ranked_results.season
    and ranked_results.rank_position between
      greatest(my_positions.rank_position - 10, 1)
      and my_positions.rank_position + 10
  cross join my_profile
  order by
    ranked_results.season desc,
    ranked_results.competition,
    ranked_results.rank_position;
$$;

revoke all on function public.my_competition_neighborhoods()
  from public, anon;
grant execute on function public.my_competition_neighborhoods()
  to authenticated;

-- ===== 006_community_forum.sql =====
-- Linked members can browse the forum. Posting powers are enforced by the
-- progression rules in 007_community_progression_rules.sql.

create table if not exists public.community_progression_rules (
  ability_id text primary key,
  minimum_level integer not null check (minimum_level between 1 and 100),
  description text not null,
  is_live boolean not null default false
);

create table if not exists public.community_topics (
  topic_id uuid primary key default gen_random_uuid(),
  title text not null check (char_length(title) between 3 and 120),
  created_by uuid not null references auth.users (id),
  created_at timestamptz not null default now()
);

create table if not exists public.community_posts (
  post_id uuid primary key default gen_random_uuid(),
  topic_id uuid not null references public.community_topics (topic_id) on delete cascade,
  author_user_id uuid not null references auth.users (id),
  body text not null check (char_length(body) between 1 and 10000),
  created_at timestamptz not null default now(),
  edited_at timestamptz,
  is_removed boolean not null default false,
  removed_at timestamptz,
  removed_by uuid references auth.users (id)
);

create index if not exists community_topics_created_at_idx
  on public.community_topics (created_at desc);
create index if not exists community_posts_topic_created_idx
  on public.community_posts (topic_id, created_at, post_id);
create index if not exists community_posts_author_idx
  on public.community_posts (author_user_id);

alter table public.community_progression_rules enable row level security;
alter table public.community_topics enable row level security;
alter table public.community_posts enable row level security;

revoke all on public.community_progression_rules from public, anon, authenticated;
revoke all on public.community_topics from public, anon, authenticated;
revoke all on public.community_posts from public, anon, authenticated;

create or replace function public.community_has_linked_player()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.member_profiles as profile
    where profile.user_id = (select auth.uid())
      and profile.player_key is not null
  );
$$;

create or replace function public.community_is_moderator()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.member_profiles as profile
    where profile.user_id = (select auth.uid())
      and profile.role = 'admin'
  );
$$;

create or replace function public.community_member_name(target_user_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (
      select min(stats.player_name)
      from public.member_profiles as profile
      join public.competition_stats as stats
        on stats.player_key = profile.player_key
      where profile.user_id = target_user_id
    ),
    (
      select profile.display_name
      from public.member_profiles as profile
      where profile.user_id = target_user_id
    ),
    'Community member'
  );
$$;

create or replace function public.community_can_use(ability text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select public.community_has_linked_player()
    and (
      public.community_is_moderator()
      or coalesce(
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
    );
$$;

create or replace function public.community_forum_access()
returns table (
  can_enter boolean,
  member_level integer,
  post_count bigint,
  can_create_topic boolean,
  can_reply boolean,
  can_edit boolean,
  is_moderator boolean,
  posting_level integer,
  reply_level integer,
  edit_level integer
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    public.community_has_linked_player(),
    coalesce(summary.level, 1),
    (
      select count(*)
      from public.community_posts as posts
      where posts.author_user_id = profile.user_id
        and not posts.is_removed
    ),
    public.community_can_use('create_topic'),
    public.community_can_use('reply_to_topic'),
    public.community_can_use('edit_own_post'),
    public.community_is_moderator(),
    coalesce(
      (
        select rules.minimum_level
        from public.community_progression_rules as rules
        where rules.ability_id = 'create_topic'
          and rules.is_live
      ),
      1
    ),
    coalesce(
      (
        select rules.minimum_level
        from public.community_progression_rules as rules
        where rules.ability_id = 'reply_to_topic'
          and rules.is_live
      ),
      1
    ),
    coalesce(
      (
        select rules.minimum_level
        from public.community_progression_rules as rules
        where rules.ability_id = 'edit_own_post'
          and rules.is_live
      ),
      2
    )
  from public.member_profiles as profile
  left join public.player_summaries as summary
    on summary.player_key = profile.player_key
  where profile.user_id = (select auth.uid())
    and profile.player_key is not null;
$$;

create or replace function public.community_list_topics()
returns table (
  topic_id uuid,
  title text,
  author_name text,
  created_at timestamptz,
  post_count bigint,
  latest_post_at timestamptz,
  latest_author_name text
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.community_has_linked_player() then
    raise exception 'A linked player profile is required to enter the forum';
  end if;

  return query
  select
    topic.topic_id,
    topic.title,
    public.community_member_name(topic.created_by),
    topic.created_at,
    (
      select count(*)
      from public.community_posts as posts
      where posts.topic_id = topic.topic_id
        and not posts.is_removed
    ),
    latest.created_at,
    public.community_member_name(latest.author_user_id)
  from public.community_topics as topic
  join lateral (
    select posts.created_at, posts.author_user_id
    from public.community_posts as posts
    where posts.topic_id = topic.topic_id
      and not posts.is_removed
    order by posts.created_at desc, posts.post_id desc
    limit 1
  ) as latest on true
  order by latest.created_at desc, topic.topic_id;
end;
$$;

create or replace function public.community_get_topic(target_topic_id uuid)
returns table (
  topic_title text,
  post_id uuid,
  author_name text,
  profile_title text,
  level integer,
  post_count bigint,
  created_at timestamptz,
  edited_at timestamptz,
  body text,
  is_removed boolean,
  is_own_post boolean,
  is_moderator boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.community_has_linked_player() then
    raise exception 'A linked player profile is required to enter the forum';
  end if;

  if not exists (
    select 1
    from public.community_topics as topic
    where topic.topic_id = target_topic_id
  ) then
    raise exception 'Forum topic not found';
  end if;

  return query
  select
    topic.title,
    posts.post_id,
    public.community_member_name(posts.author_user_id),
    case
      when profile.role = 'admin' then 'Administrator'
      else 'Community member'
    end,
    coalesce(summary.level, 1),
    (
      select count(*)
      from public.community_posts as author_posts
      where author_posts.author_user_id = posts.author_user_id
        and not author_posts.is_removed
    ),
    posts.created_at,
    posts.edited_at,
    case
      when posts.is_removed then ''
      else posts.body
    end,
    posts.is_removed,
    posts.author_user_id = (select auth.uid()),
    profile.role = 'admin'
  from public.community_topics as topic
  join public.community_posts as posts
    on posts.topic_id = topic.topic_id
  join public.member_profiles as profile
    on profile.user_id = posts.author_user_id
  left join public.player_summaries as summary
    on summary.player_key = profile.player_key
  where topic.topic_id = target_topic_id
  order by posts.created_at, posts.post_id;
end;
$$;

create or replace function public.community_create_topic(
  topic_title text,
  first_post text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  new_topic_id uuid;
begin
  if not public.community_can_use('create_topic') then
    raise exception 'A linked player account and the required level are needed to create topics';
  end if;
  if char_length(trim(topic_title)) not between 3 and 120 then
    raise exception 'Topic titles must be between 3 and 120 characters';
  end if;
  if char_length(trim(first_post)) not between 1 and 10000 then
    raise exception 'Posts must be between 1 and 10000 characters';
  end if;

  insert into public.community_topics (title, created_by)
  values (trim(topic_title), (select auth.uid()))
  returning topic_id into new_topic_id;

  insert into public.community_posts (topic_id, author_user_id, body)
  values (new_topic_id, (select auth.uid()), trim(first_post));

  return new_topic_id;
end;
$$;

create or replace function public.community_add_post(
  target_topic_id uuid,
  post_body text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  new_post_id uuid;
begin
  if not public.community_can_use('reply_to_topic') then
    raise exception 'A linked player account and the required level are needed to reply';
  end if;
  if char_length(trim(post_body)) not between 1 and 10000 then
    raise exception 'Posts must be between 1 and 10000 characters';
  end if;
  if not exists (
    select 1
    from public.community_topics as topic
    where topic.topic_id = target_topic_id
  ) then
    raise exception 'Forum topic not found';
  end if;

  insert into public.community_posts (topic_id, author_user_id, body)
  values (target_topic_id, (select auth.uid()), trim(post_body))
  returning post_id into new_post_id;

  return new_post_id;
end;
$$;

create or replace function public.community_edit_post(
  target_post_id uuid,
  post_body text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.community_can_use('edit_own_post') then
    raise exception 'A linked player account and the required level are needed to edit posts';
  end if;
  if char_length(trim(post_body)) not between 1 and 10000 then
    raise exception 'Posts must be between 1 and 10000 characters';
  end if;

  update public.community_posts as posts
  set body = trim(post_body),
      edited_at = now()
  where posts.post_id = target_post_id
    and posts.author_user_id = (select auth.uid())
    and not posts.is_removed;

  if not found then
    raise exception 'You can only edit your own active posts';
  end if;
end;
$$;

create or replace function public.community_remove_post(target_post_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.community_is_moderator() then
    raise exception 'Administrator access is required to remove forum posts';
  end if;

  update public.community_posts as posts
  set is_removed = true,
      removed_at = now(),
      removed_by = (select auth.uid())
  where posts.post_id = target_post_id
    and not posts.is_removed;

  if not found then
    raise exception 'Active forum post not found';
  end if;
end;
$$;

revoke all on function public.community_has_linked_player() from public, anon, authenticated;
revoke all on function public.community_is_moderator() from public, anon, authenticated;
revoke all on function public.community_member_name(uuid) from public, anon, authenticated;
revoke all on function public.community_can_use(text) from public, anon, authenticated;
revoke all on function public.community_forum_access() from public, anon, authenticated;
revoke all on function public.community_list_topics() from public, anon, authenticated;
revoke all on function public.community_get_topic(uuid) from public, anon, authenticated;
revoke all on function public.community_create_topic(text, text) from public, anon, authenticated;
revoke all on function public.community_add_post(uuid, text) from public, anon, authenticated;
revoke all on function public.community_edit_post(uuid, text) from public, anon, authenticated;
revoke all on function public.community_remove_post(uuid) from public, anon, authenticated;

grant execute on function public.community_forum_access() to authenticated;
grant execute on function public.community_list_topics() to authenticated;
grant execute on function public.community_get_topic(uuid) to authenticated;
grant execute on function public.community_create_topic(text, text) to authenticated;
grant execute on function public.community_add_post(uuid, text) to authenticated;
grant execute on function public.community_edit_post(uuid, text) to authenticated;
grant execute on function public.community_remove_post(uuid) to authenticated;

-- ===== 007_community_progression_rules.sql =====
-- Edit minimum_level values here and rerun this file to update level powers.
-- The associated forum feature must also be marked live to be available.

insert into public.community_progression_rules (
  ability_id,
  minimum_level,
  description,
  is_live
)
values
  ('create_topic', 1, 'Start a forum topic', true),
  ('reply_to_topic', 1, 'Reply to a forum topic', true),
  ('add_friend', 1, 'Add a player to your friends list', true),
  ('edit_own_post', 2, 'Edit your own forum posts', true),
  ('leave_profile_shout', 3, 'Leave a message on a player profile', true),
  ('custom_profile_title', 5, 'Choose a custom community title', false),
  ('forum_signature', 8, 'Add a signature to forum posts', false),
  ('create_poll', 10, 'Add polls to forum topics', false),
  ('upload_avatar', 5, 'Upload a profile avatar for moderator approval', true),
  ('feature_topic', 15, 'Nominate a topic to be featured', false),
  ('private_messages', 20, 'Use community private messages', false)
on conflict (ability_id) do update
set minimum_level = excluded.minimum_level,
    description = excluded.description,
    is_live = excluded.is_live;

-- ===== 008_community_moderation.sql =====
-- Add moderator accounts and topic moderation controls.

alter table public.member_profiles
  add column if not exists is_moderator boolean not null default false;

alter table public.community_topics
  add column if not exists is_locked boolean not null default false,
  add column if not exists is_sticky boolean not null default false,
  add column if not exists updated_at timestamptz not null default now();

create index if not exists community_topics_sticky_activity_idx
  on public.community_topics (is_sticky desc, updated_at desc);

create or replace function public.community_is_moderator()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.member_profiles as profile
    where profile.user_id = (select auth.uid())
      and (profile.role = 'admin' or profile.is_moderator)
  );
$$;

create or replace function public.community_forum_access()
returns table (
  can_enter boolean,
  member_level integer,
  post_count bigint,
  can_create_topic boolean,
  can_reply boolean,
  can_edit boolean,
  is_moderator boolean,
  posting_level integer,
  reply_level integer,
  edit_level integer
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    public.community_has_linked_player(),
    coalesce(summary.level, 1),
    (
      select count(*)
      from public.community_posts as posts
      where posts.author_user_id = profile.user_id
        and not posts.is_removed
    ),
    public.community_can_use('create_topic'),
    public.community_can_use('reply_to_topic'),
    public.community_can_use('edit_own_post'),
    public.community_is_moderator(),
    coalesce((
      select rules.minimum_level
      from public.community_progression_rules as rules
      where rules.ability_id = 'create_topic' and rules.is_live
    ), 1),
    coalesce((
      select rules.minimum_level
      from public.community_progression_rules as rules
      where rules.ability_id = 'reply_to_topic' and rules.is_live
    ), 1),
    coalesce((
      select rules.minimum_level
      from public.community_progression_rules as rules
      where rules.ability_id = 'edit_own_post' and rules.is_live
    ), 2)
  from public.member_profiles as profile
  left join public.player_summaries as summary
    on summary.player_key = profile.player_key
  where profile.user_id = (select auth.uid())
    and profile.player_key is not null;
$$;

drop function if exists public.community_list_topics();
create function public.community_list_topics()
returns table (
  topic_id uuid,
  title text,
  author_name text,
  created_at timestamptz,
  post_count bigint,
  latest_post_at timestamptz,
  latest_author_name text,
  is_locked boolean,
  is_sticky boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.community_has_linked_player() then
    raise exception 'A linked player profile is required to enter the forum';
  end if;

  return query
  select
    topic.topic_id,
    topic.title,
    public.community_member_name(topic.created_by),
    topic.created_at,
    (
      select count(*)
      from public.community_posts as posts
      where posts.topic_id = topic.topic_id
        and not posts.is_removed
    ),
    latest.created_at,
    public.community_member_name(latest.author_user_id),
    topic.is_locked,
    topic.is_sticky
  from public.community_topics as topic
  join lateral (
    select posts.created_at, posts.author_user_id
    from public.community_posts as posts
    where posts.topic_id = topic.topic_id
      and not posts.is_removed
    order by posts.created_at desc, posts.post_id desc
    limit 1
  ) as latest on true
  order by topic.is_sticky desc, topic.updated_at desc, topic.topic_id;
end;
$$;

drop function if exists public.community_get_topic(uuid);
create function public.community_get_topic(target_topic_id uuid)
returns table (
  topic_title text,
  post_id uuid,
  author_name text,
  profile_title text,
  level integer,
  post_count bigint,
  created_at timestamptz,
  edited_at timestamptz,
  body text,
  is_removed boolean,
  is_own_post boolean,
  is_moderator boolean,
  is_locked boolean,
  is_sticky boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.community_has_linked_player() then
    raise exception 'A linked player profile is required to enter the forum';
  end if;

  if not exists (
    select 1
    from public.community_topics as topic
    where topic.topic_id = target_topic_id
  ) then
    raise exception 'Forum topic not found';
  end if;

  return query
  select
    topic.title,
    posts.post_id,
    public.community_member_name(posts.author_user_id),
    case
      when profile.role = 'admin' then 'Administrator'
      when profile.is_moderator then 'Moderator'
      else 'Community member'
    end,
    coalesce(summary.level, 1),
    (
      select count(*)
      from public.community_posts as author_posts
      where author_posts.author_user_id = posts.author_user_id
        and not author_posts.is_removed
    ),
    posts.created_at,
    posts.edited_at,
    case when posts.is_removed then '' else posts.body end,
    posts.is_removed,
    posts.author_user_id = (select auth.uid()),
    profile.role = 'admin' or profile.is_moderator,
    topic.is_locked,
    topic.is_sticky
  from public.community_topics as topic
  join public.community_posts as posts
    on posts.topic_id = topic.topic_id
  join public.member_profiles as profile
    on profile.user_id = posts.author_user_id
  left join public.player_summaries as summary
    on summary.player_key = profile.player_key
  where topic.topic_id = target_topic_id
  order by posts.created_at, posts.post_id;
end;
$$;

create or replace function public.community_add_post(
  target_topic_id uuid,
  post_body text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  new_post_id uuid;
begin
  if not public.community_can_use('reply_to_topic') then
    raise exception 'A linked player account and the required level are needed to reply';
  end if;
  if char_length(trim(post_body)) not between 1 and 10000 then
    raise exception 'Posts must be between 1 and 10000 characters';
  end if;
  if not exists (
    select 1
    from public.community_topics as topic
    where topic.topic_id = target_topic_id
      and not topic.is_locked
  ) then
    raise exception 'This topic is locked or could not be found';
  end if;

  insert into public.community_posts (topic_id, author_user_id, body)
  values (target_topic_id, (select auth.uid()), trim(post_body))
  returning post_id into new_post_id;

  update public.community_topics
  set updated_at = now()
  where topic_id = target_topic_id;

  return new_post_id;
end;
$$;

create or replace function public.community_create_topic(
  topic_title text,
  first_post text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  new_topic_id uuid;
begin
  if not public.community_can_use('create_topic') then
    raise exception 'A linked player account and the required level are needed to create topics';
  end if;
  if char_length(trim(topic_title)) not between 3 and 120 then
    raise exception 'Topic titles must be between 3 and 120 characters';
  end if;
  if char_length(trim(first_post)) not between 1 and 10000 then
    raise exception 'Posts must be between 1 and 10000 characters';
  end if;

  insert into public.community_topics (title, created_by)
  values (trim(topic_title), (select auth.uid()))
  returning topic_id into new_topic_id;

  insert into public.community_posts (topic_id, author_user_id, body)
  values (new_topic_id, (select auth.uid()), trim(first_post));

  return new_topic_id;
end;
$$;

create or replace function public.community_edit_post(
  target_post_id uuid,
  post_body text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.community_can_use('edit_own_post') then
    raise exception 'A linked player account and the required level are needed to edit posts';
  end if;
  if char_length(trim(post_body)) not between 1 and 10000 then
    raise exception 'Posts must be between 1 and 10000 characters';
  end if;

  update public.community_posts as posts
  set body = trim(post_body),
      edited_at = now()
  where posts.post_id = target_post_id
    and posts.author_user_id = (select auth.uid())
    and not posts.is_removed;

  if not found then
    raise exception 'You can only edit your own active posts';
  end if;
end;
$$;

create or replace function public.community_set_topic_locked(
  target_topic_id uuid,
  lock_topic boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.community_is_moderator() then
    raise exception 'Moderator access is required to lock topics';
  end if;

  update public.community_topics
  set is_locked = lock_topic,
      updated_at = now()
  where topic_id = target_topic_id;

  if not found then
    raise exception 'Forum topic not found';
  end if;
end;
$$;

create or replace function public.community_set_topic_sticky(
  target_topic_id uuid,
  make_sticky boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.community_is_moderator() then
    raise exception 'Moderator access is required to sticky topics';
  end if;

  update public.community_topics
  set is_sticky = make_sticky,
      updated_at = now()
  where topic_id = target_topic_id;

  if not found then
    raise exception 'Forum topic not found';
  end if;
end;
$$;

create or replace function public.community_remove_post(target_post_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.community_is_moderator() then
    raise exception 'Moderator access is required to remove forum posts';
  end if;

  update public.community_posts as posts
  set is_removed = true,
      removed_at = now(),
      removed_by = (select auth.uid())
  where posts.post_id = target_post_id
    and not posts.is_removed;

  if not found then
    raise exception 'Active forum post not found';
  end if;
end;
$$;

create or replace function public.admin_list_community_members()
returns table (
  user_id uuid,
  player_name text,
  member_level integer,
  is_moderator boolean,
  is_admin boolean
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
    public.community_member_name(profile.user_id),
    coalesce(summary.level, 1),
    profile.is_moderator,
    profile.role = 'admin'
  from public.member_profiles as profile
  left join public.player_summaries as summary
    on summary.player_key = profile.player_key
  where profile.player_key is not null
  order by profile.role = 'admin' desc, profile.is_moderator desc,
    public.community_member_name(profile.user_id);
end;
$$;

create or replace function public.admin_set_community_moderator(
  target_user_id uuid,
  make_moderator boolean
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
  if exists (
    select 1
    from public.member_profiles as profile
    where profile.user_id = target_user_id
      and profile.role = 'admin'
  ) then
    raise exception 'Administrator accounts cannot be changed through moderator management';
  end if;

  update public.member_profiles as profile
  set is_moderator = make_moderator
  where profile.user_id = target_user_id
    and profile.player_key is not null;

  if not found then
    raise exception 'Linked member account not found';
  end if;
end;
$$;

revoke all on function public.community_is_moderator() from public, anon, authenticated;
revoke all on function public.community_forum_access() from public, anon, authenticated;
revoke all on function public.community_list_topics() from public, anon, authenticated;
revoke all on function public.community_get_topic(uuid) from public, anon, authenticated;
revoke all on function public.community_create_topic(text, text) from public, anon, authenticated;
revoke all on function public.community_add_post(uuid, text) from public, anon, authenticated;
revoke all on function public.community_edit_post(uuid, text) from public, anon, authenticated;
revoke all on function public.community_remove_post(uuid) from public, anon, authenticated;
revoke all on function public.community_set_topic_locked(uuid, boolean) from public, anon, authenticated;
revoke all on function public.community_set_topic_sticky(uuid, boolean) from public, anon, authenticated;
revoke all on function public.admin_list_community_members() from public, anon, authenticated;
revoke all on function public.admin_set_community_moderator(uuid, boolean) from public, anon, authenticated;

grant execute on function public.community_forum_access() to authenticated;
grant execute on function public.community_list_topics() to authenticated;
grant execute on function public.community_get_topic(uuid) to authenticated;
grant execute on function public.community_create_topic(text, text) to authenticated;
grant execute on function public.community_add_post(uuid, text) to authenticated;
grant execute on function public.community_edit_post(uuid, text) to authenticated;
grant execute on function public.community_remove_post(uuid) to authenticated;
grant execute on function public.community_set_topic_locked(uuid, boolean) to authenticated;
grant execute on function public.community_set_topic_sticky(uuid, boolean) to authenticated;
grant execute on function public.admin_list_community_members() to authenticated;
grant execute on function public.admin_set_community_moderator(uuid, boolean) to authenticated;

-- ===== 009_account_guardians_avatars.sql =====
-- Account settings, administrator-approved parent/junior links, and moderated avatars.

alter table public.member_profiles
  add column if not exists forum_enabled boolean not null default true;

create or replace function public.community_is_moderator()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.member_profiles as profile
    where profile.user_id = (select auth.uid())
      and (
        profile.role = 'admin'
        or (
          profile.is_moderator
          and profile.player_key is not null
          and profile.forum_enabled
        )
      )
  );
$$;

create table if not exists public.community_guardian_requests (
  request_id uuid primary key default gen_random_uuid(),
  guardian_user_id uuid not null references auth.users(id) on delete cascade,
  requested_junior_email text not null,
  status text not null default 'pending'
    check (status in ('pending', 'linked', 'declined')),
  junior_user_id uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  resolved_at timestamptz,
  resolved_by uuid references auth.users(id) on delete set null
);

create unique index if not exists community_guardian_requests_pending_idx
  on public.community_guardian_requests (guardian_user_id, requested_junior_email)
  where status = 'pending';

create table if not exists public.community_guardian_links (
  guardian_user_id uuid not null references auth.users(id) on delete cascade,
  junior_user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (guardian_user_id, junior_user_id),
  check (guardian_user_id <> junior_user_id)
);

create table if not exists public.community_avatars (
  avatar_id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  object_path text not null unique,
  status text not null default 'pending'
    check (status in ('pending', 'approved', 'rejected', 'replaced')),
  submitted_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reviewed_by uuid references auth.users(id) on delete set null
);

create index if not exists community_avatars_user_status_idx
  on public.community_avatars (user_id, status, submitted_at desc);

create unique index if not exists community_avatars_one_pending_idx
  on public.community_avatars (user_id)
  where status = 'pending';

alter table public.community_guardian_requests enable row level security;
alter table public.community_guardian_links enable row level security;
alter table public.community_avatars enable row level security;

revoke all on public.community_guardian_requests from public, anon, authenticated;
revoke all on public.community_guardian_links from public, anon, authenticated;
revoke all on public.community_avatars from public, anon, authenticated;

create or replace function public.community_avatar_upload_allowed()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.member_profiles as profile
    left join public.player_summaries as summary
      on summary.player_key = profile.player_key
    join public.community_progression_rules as rule
      on rule.ability_id = 'upload_avatar'
      and rule.is_live
    where profile.user_id = (select auth.uid())
      and profile.player_key is not null
      and coalesce(summary.level, 1) >= rule.minimum_level
  );
$$;

create or replace function public.community_avatar_is_unsubmitted(target_object_path text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select not exists (
    select 1
    from public.community_avatars as avatar
    where avatar.object_path = target_object_path
  );
$$;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'community-avatars',
  'community-avatars',
  false,
  5242880,
  array['image/jpeg', 'image/png', 'image/webp', 'image/gif']
)
on conflict (id) do update
set public = false,
    file_size_limit = 5242880,
    allowed_mime_types = excluded.allowed_mime_types;

create or replace function public.community_can_manage_avatar_path(target_user_id text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.community_guardian_links as links
    where links.guardian_user_id = (select auth.uid())
      and links.junior_user_id::text = target_user_id
  )
  or (
    target_user_id = (select auth.uid())::text
    and public.community_avatar_upload_allowed()
  );
$$;

create or replace function public.community_can_read_avatar_path(target_object_path text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.community_avatars as avatar
    where avatar.object_path = target_object_path
      and (
        (avatar.status = 'approved' and public.community_has_linked_player())
        or avatar.user_id = (select auth.uid())
        or exists (
          select 1
          from public.community_guardian_links as links
          where links.guardian_user_id = (select auth.uid())
            and links.junior_user_id = avatar.user_id
        )
        or public.community_is_moderator()
      )
  );
$$;

revoke all on function public.community_can_manage_avatar_path(text) from public, anon, authenticated;
revoke all on function public.community_can_read_avatar_path(text) from public, anon, authenticated;
revoke all on function public.community_avatar_upload_allowed() from public, anon, authenticated;
revoke all on function public.community_avatar_is_unsubmitted(text) from public, anon, authenticated;
grant execute on function public.community_can_manage_avatar_path(text) to authenticated;
grant execute on function public.community_can_read_avatar_path(text) to authenticated;
grant execute on function public.community_avatar_is_unsubmitted(text) to authenticated;

drop policy if exists community_avatar_upload on storage.objects;
create policy community_avatar_upload
on storage.objects for insert to authenticated
with check (
  bucket_id = 'community-avatars'
  and public.community_can_manage_avatar_path((storage.foldername(name))[1])
);

drop policy if exists community_avatar_read on storage.objects;
create policy community_avatar_read
on storage.objects for select to authenticated
using (
  bucket_id = 'community-avatars'
  and public.community_can_read_avatar_path(name)
);

drop policy if exists community_avatar_cleanup_unsubmitted on storage.objects;
create policy community_avatar_cleanup_unsubmitted
on storage.objects for delete to authenticated
using (
  bucket_id = 'community-avatars'
  and public.community_can_manage_avatar_path((storage.foldername(name))[1])
  and public.community_avatar_is_unsubmitted(name)
);

create or replace function public.community_request_guardian_link(junior_email text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  normalized_email text := lower(trim(junior_email));
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required to request an account link';
  end if;
  if normalized_email is null
     or normalized_email = ''
     or normalized_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    raise exception 'Enter a valid junior account email address';
  end if;
  if exists (
    select 1 from auth.users as account
    where account.id = (select auth.uid())
      and lower(account.email) = normalized_email
  ) then
    raise exception 'You cannot link your account to itself';
  end if;

  insert into public.community_guardian_requests (
    guardian_user_id, requested_junior_email
  )
  values ((select auth.uid()), normalized_email)
  on conflict (guardian_user_id, requested_junior_email)
    where status = 'pending'
  do nothing;
end;
$$;

create or replace function public.community_list_guardian_requests()
returns table (
  request_id uuid,
  requested_junior_email text,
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
    request.status,
    request.created_at,
    public.community_member_name(request.junior_user_id)
  from public.community_guardian_requests as request
  where request.guardian_user_id = (select auth.uid())
  order by request.created_at desc;
$$;

create or replace function public.admin_list_guardian_link_requests()
returns table (
  request_id uuid,
  guardian_user_id uuid,
  guardian_name text,
  guardian_email text,
  requested_junior_email text,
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
    request.status,
    request.created_at
  from public.community_guardian_requests as request
  join auth.users as account on account.id = request.guardian_user_id
  left join public.member_profiles as profile on profile.user_id = request.guardian_user_id
  where request.status = 'pending'
  order by request.created_at;
end;
$$;

create or replace function public.admin_resolve_guardian_link_request(
  target_request_id uuid,
  target_junior_user_id uuid,
  approve_request boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  guardian_id uuid;
  requested_email text;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;

  select request.guardian_user_id, request.requested_junior_email
  into guardian_id, requested_email
  from public.community_guardian_requests as request
  where request.request_id = target_request_id
    and request.status = 'pending'
  for update;
  if not found then
    raise exception 'Pending guardian link request not found';
  end if;

  if approve_request then
    if target_junior_user_id is null or target_junior_user_id = guardian_id then
      raise exception 'Choose a different junior member account';
    end if;
    if not exists (
      select 1
      from public.member_profiles as profile
      join auth.users as account on account.id = profile.user_id
      where profile.user_id = target_junior_user_id
        and lower(account.email) = requested_email
    ) then
      raise exception 'Select the junior member account matching the requested email';
    end if;
    insert into public.community_guardian_links (guardian_user_id, junior_user_id)
    values (guardian_id, target_junior_user_id)
    on conflict do nothing;
  end if;

  update public.community_guardian_requests
  set status = case when approve_request then 'linked' else 'declined' end,
      junior_user_id = case when approve_request then target_junior_user_id else null end,
      resolved_at = now(),
      resolved_by = (select auth.uid())
  where request_id = target_request_id;
end;
$$;

create or replace function public.community_list_guardian_children()
returns table (
  junior_user_id uuid,
  junior_name text,
  player_linked boolean,
  member_level integer,
  forum_enabled boolean,
  avatar_status text,
  approved_avatar_path text
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    profile.user_id,
    coalesce(profile.display_name, account.email),
    profile.player_key is not null,
    coalesce(summary.level, 1),
    profile.forum_enabled,
    latest.status,
    approved.object_path
  from public.community_guardian_links as links
  join public.member_profiles as profile on profile.user_id = links.junior_user_id
  join auth.users as account on account.id = profile.user_id
  left join public.player_summaries as summary on summary.player_key = profile.player_key
  left join lateral (
    select avatar.status
    from public.community_avatars as avatar
    where avatar.user_id = profile.user_id
    order by avatar.submitted_at desc
    limit 1
  ) as latest on true
  left join lateral (
    select avatar.object_path
    from public.community_avatars as avatar
    where avatar.user_id = profile.user_id
      and avatar.status = 'approved'
    order by avatar.reviewed_at desc nulls last
    limit 1
  ) as approved on true
  where links.guardian_user_id = (select auth.uid())
  order by profile.display_name, account.email;
$$;

create or replace function public.community_set_junior_forum_enabled(
  target_junior_user_id uuid,
  enable_forum boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (
    select 1 from public.community_guardian_links as links
    where links.guardian_user_id = (select auth.uid())
      and links.junior_user_id = target_junior_user_id
  ) then
    raise exception 'You do not manage this junior account';
  end if;

  update public.member_profiles
  set forum_enabled = enable_forum
  where user_id = target_junior_user_id;
end;
$$;

drop function if exists public.community_account_settings();
create function public.community_account_settings()
returns table (
  member_level integer,
  can_upload_avatar boolean,
  avatar_status text,
  approved_avatar_path text,
  forum_enabled boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    coalesce(summary.level, 1),
    public.community_avatar_upload_allowed(),
    latest.status,
    approved.object_path,
    profile.forum_enabled
  from public.member_profiles as profile
  left join public.player_summaries as summary on summary.player_key = profile.player_key
  left join lateral (
    select avatar.status
    from public.community_avatars as avatar
    where avatar.user_id = profile.user_id
    order by avatar.submitted_at desc
    limit 1
  ) as latest on true
  left join lateral (
    select avatar.object_path
    from public.community_avatars as avatar
    where avatar.user_id = profile.user_id
      and avatar.status = 'approved'
    order by avatar.reviewed_at desc nulls last
    limit 1
  ) as approved on true
  where profile.user_id = (select auth.uid());
$$;

create or replace function public.community_submit_avatar(
  target_user_id uuid,
  target_object_path text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if target_object_path not like target_user_id::text || '/%' then
    raise exception 'Avatar file path does not match the account';
  end if;
  if target_user_id <> (select auth.uid())
     and not exists (
       select 1 from public.community_guardian_links as links
       where links.guardian_user_id = (select auth.uid())
         and links.junior_user_id = target_user_id
     ) then
    raise exception 'You do not manage this account';
  end if;
  if target_user_id = (select auth.uid())
     and not public.community_avatar_upload_allowed() then
    raise exception 'Avatar uploads unlock at level 5 for linked player accounts';
  end if;
  if not exists (
    select 1 from storage.objects as object
    where object.bucket_id = 'community-avatars'
      and object.name = target_object_path
  ) then
    raise exception 'Avatar image upload was not found';
  end if;
  if exists (
    select 1 from public.community_avatars as avatar
    where avatar.user_id = target_user_id and avatar.status = 'pending'
  ) then
    raise exception 'An avatar is already waiting for review';
  end if;

  insert into public.community_avatars (user_id, object_path)
  values (target_user_id, target_object_path);
end;
$$;

create or replace function public.community_list_pending_avatars()
returns table (
  avatar_id uuid,
  user_id uuid,
  member_name text,
  object_path text,
  submitted_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.community_is_moderator() then
    raise exception 'Moderator access required';
  end if;
  return query
  select
    avatar.avatar_id,
    avatar.user_id,
    public.community_member_name(avatar.user_id),
    avatar.object_path,
    avatar.submitted_at
  from public.community_avatars as avatar
  where avatar.status = 'pending'
  order by avatar.submitted_at;
end;
$$;

create or replace function public.community_review_avatar(
  target_avatar_id uuid,
  approve_avatar boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_user_id uuid;
begin
  if not public.community_is_moderator() then
    raise exception 'Moderator access required';
  end if;
  select avatar.user_id into target_user_id
  from public.community_avatars as avatar
  where avatar.avatar_id = target_avatar_id
    and avatar.status = 'pending'
  for update;
  if not found then
    raise exception 'Pending avatar not found';
  end if;

  if approve_avatar then
    update public.community_avatars
    set status = 'replaced'
    where user_id = target_user_id and status = 'approved';
  end if;
  update public.community_avatars
  set status = case when approve_avatar then 'approved' else 'rejected' end,
      reviewed_at = now(),
      reviewed_by = (select auth.uid())
  where avatar_id = target_avatar_id;
end;
$$;

drop function if exists public.community_get_topic(uuid);
create function public.community_get_topic(target_topic_id uuid)
returns table (
  topic_title text,
  post_id uuid,
  author_user_id uuid,
  author_name text,
  profile_title text,
  level integer,
  post_count bigint,
  created_at timestamptz,
  edited_at timestamptz,
  body text,
  is_removed boolean,
  is_own_post boolean,
  is_moderator boolean,
  is_locked boolean,
  is_sticky boolean,
  approved_avatar_path text
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.community_has_linked_player() then
    raise exception 'A linked player profile is required to enter the forum';
  end if;
  if not exists (
    select 1 from public.community_topics as topic
    where topic.topic_id = target_topic_id
  ) then
    raise exception 'Forum topic not found';
  end if;

  return query
  select
    topic.title,
    posts.post_id,
    posts.author_user_id,
    public.community_member_name(posts.author_user_id),
    case
      when profile.role = 'admin' then 'Administrator'
      when profile.is_moderator then 'Moderator'
      else 'Community member'
    end,
    coalesce(summary.level, 1),
    (
      select count(*)
      from public.community_posts as author_posts
      where author_posts.author_user_id = posts.author_user_id
        and not author_posts.is_removed
    ),
    posts.created_at,
    posts.edited_at,
    case when posts.is_removed then '' else posts.body end,
    posts.is_removed,
    posts.author_user_id = (select auth.uid()),
    profile.role = 'admin' or profile.is_moderator,
    topic.is_locked,
    topic.is_sticky,
    avatar.object_path
  from public.community_topics as topic
  join public.community_posts as posts on posts.topic_id = topic.topic_id
  join public.member_profiles as profile on profile.user_id = posts.author_user_id
  left join public.player_summaries as summary on summary.player_key = profile.player_key
  left join lateral (
    select approved.object_path
    from public.community_avatars as approved
    where approved.user_id = posts.author_user_id and approved.status = 'approved'
    order by approved.reviewed_at desc nulls last
    limit 1
  ) as avatar on true
  where topic.topic_id = target_topic_id
  order by posts.created_at, posts.post_id;
end;
$$;

create or replace function public.community_has_linked_player()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.member_profiles as profile
    where profile.user_id = (select auth.uid())
      and profile.player_key is not null
      and profile.forum_enabled
  );
$$;

revoke all on function public.community_request_guardian_link(text) from public, anon, authenticated;
revoke all on function public.community_list_guardian_requests() from public, anon, authenticated;
revoke all on function public.admin_list_guardian_link_requests() from public, anon, authenticated;
revoke all on function public.admin_resolve_guardian_link_request(uuid, uuid, boolean) from public, anon, authenticated;
revoke all on function public.community_list_guardian_children() from public, anon, authenticated;
revoke all on function public.community_set_junior_forum_enabled(uuid, boolean) from public, anon, authenticated;
revoke all on function public.community_account_settings() from public, anon, authenticated;
revoke all on function public.community_submit_avatar(uuid, text) from public, anon, authenticated;
revoke all on function public.community_list_pending_avatars() from public, anon, authenticated;
revoke all on function public.community_review_avatar(uuid, boolean) from public, anon, authenticated;
revoke all on function public.community_get_topic(uuid) from public, anon, authenticated;
grant execute on function public.community_request_guardian_link(text) to authenticated;
grant execute on function public.community_list_guardian_requests() to authenticated;
grant execute on function public.admin_list_guardian_link_requests() to authenticated;
grant execute on function public.admin_resolve_guardian_link_request(uuid, uuid, boolean) to authenticated;
grant execute on function public.community_list_guardian_children() to authenticated;
grant execute on function public.community_set_junior_forum_enabled(uuid, boolean) to authenticated;
grant execute on function public.community_account_settings() to authenticated;
grant execute on function public.community_submit_avatar(uuid, text) to authenticated;
grant execute on function public.community_list_pending_avatars() to authenticated;
grant execute on function public.community_review_avatar(uuid, boolean) to authenticated;
grant execute on function public.community_get_topic(uuid) to authenticated;

insert into public.community_progression_rules (
  ability_id, minimum_level, description, is_live
)
values (
  'upload_avatar', 5, 'Upload a profile avatar for moderator approval', true
)
on conflict (ability_id) do update
set minimum_level = excluded.minimum_level,
    description = excluded.description,
    is_live = excluded.is_live;

-- ===== 010_member_points_summary.sql =====
-- Return a member's own points breakdown and level powers already unlocked.

create or replace function public.community_points_summary()
returns table (
  player_linked boolean,
  member_level integer,
  total_points numeric,
  member_rank integer,
  next_level_total_points numeric,
  points_to_next_level numeric,
  competition_breakdown jsonb,
  unlocked_powers jsonb
)
language sql
stable
security definer
set search_path = ''
as $$
  with account_summary as (
    select
      profile.player_key,
      profile.player_key is not null as player_linked,
      coalesce(summary.level, 1)::integer as member_level,
      coalesce(summary.total_points, 0)::numeric as total_points,
      summary.rank as member_rank,
      (
        coalesce(summary.level, 1)::numeric * 100
        + 10 * (coalesce(summary.level, 1) - 1) * coalesce(summary.level, 1) / 2
      )::numeric as next_level_total_points
    from public.member_profiles as profile
    left join public.player_summaries as summary
      on summary.player_key = profile.player_key
    where profile.user_id = (select auth.uid())
  )
  select
    account.player_linked,
    account.member_level,
    account.total_points,
    account.member_rank,
    account.next_level_total_points,
    case
      when account.player_linked
        then greatest(0, account.next_level_total_points - account.total_points)
      else 0
    end,
    coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'competition_id', grouped.competition_id,
          'competition', grouped.competition_name,
          'total_points', grouped.total_points,
          'seasons', grouped.seasons
        )
        order by grouped.competition_name
      )
      from (
        select
          season_totals.competition_id,
          case season_totals.competition_id
            when 'peteroberts' then 'Wednesday Handicap'
            when 'sltc' then 'Squash Levels Team Challenge'
            when 'generationcup' then 'Generation Cup'
            when 'juniorclubnight' then 'Junior Handicap'
            when 'racketballclubnight' then 'Racketball Handicap'
            when 'boxleagues' then 'Box Leagues'
            else season_totals.competition_id
          end as competition_name,
          sum(season_totals.season_points) as total_points,
          jsonb_agg(
            jsonb_build_object(
              'season', season_totals.season,
              'points', season_totals.season_points
            )
            order by season_totals.season desc
          ) as seasons
        from (
          select
            stats.competition as competition_id,
            stats.season,
            sum(coalesce(stats.points, 0)) as season_points
          from public.competition_stats as stats
          where account.player_linked
            and stats.player_key = account.player_key
          group by stats.competition, stats.season
        ) as season_totals
        group by season_totals.competition_id
      ) as grouped
    ), '[]'::jsonb),
    coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'ability_id', rules.ability_id,
          'description', rules.description,
          'minimum_level', rules.minimum_level
        )
        order by rules.minimum_level, rules.ability_id
      )
      from public.community_progression_rules as rules
      where account.player_linked
        and rules.is_live
        and rules.minimum_level <= account.member_level
    ), '[]'::jsonb)
  from account_summary as account;
$$;

revoke all on function public.community_points_summary()
  from public, anon, authenticated;
grant execute on function public.community_points_summary()
  to authenticated;

-- ===== 011_player_profiles_social.sql =====
-- Link public scoreboard names to player profiles and add profile shouts/friends.

create or replace view public.member_competition_stats
with (security_invoker = false)
as
select
  case
    when coalesce(member.share_competition_stats, true) then stats.player_name
    else 'Anonymous player'
  end as player_name,
  case stats.competition
    when 'peteroberts' then 'Wednesday Handicap'
    when 'sltc' then 'Squash Levels Team Challenge'
    when 'generationcup' then 'Generation Cup'
    when 'juniorclubnight' then 'Junior Handicap'
    when 'racketballclubnight' then 'Racketball Handicap'
    when 'boxleagues' then 'Box Leagues'
    else stats.competition
  end as competition,
  stats.season,
  stats.points,
  stats.competition as competition_id,
  stats.details,
  case
    when coalesce(member.share_competition_stats, true) then stats.player_key
    else null
  end as player_key
from public.competition_stats as stats
left join public.member_profiles as member
  on member.player_key = stats.player_key;

revoke all on public.member_competition_stats from public, anon;
grant select on public.member_competition_stats to authenticated;

create or replace view public.member_leaderboard
with (security_invoker = false)
as
select
  summary.rank,
  case
    when coalesce(member.share_competition_stats, true) then coalesce(
      (
        select min(stats.player_name)
        from public.competition_stats as stats
        where stats.player_key = summary.player_key
      ),
      member.display_name
    )
    else 'Anonymous player'
  end as player_name,
  summary.level,
  summary.total_points,
  case
    when coalesce(member.share_competition_stats, true) then summary.player_key
    else null
  end as player_key
from public.player_summaries as summary
left join public.member_profiles as member
  on member.player_key = summary.player_key;

revoke all on public.member_leaderboard from public, anon;
grant select on public.member_leaderboard to authenticated;

insert into public.community_progression_rules (
  ability_id, minimum_level, description, is_live
)
values
  ('add_friend', 1, 'Add a player to your friends list', true),
  ('leave_profile_shout', 3, 'Leave a message on a player profile', true)
on conflict (ability_id) do update
set minimum_level = excluded.minimum_level,
    description = excluded.description,
    is_live = excluded.is_live;

create table if not exists public.community_profile_shouts (
  shout_id uuid primary key default gen_random_uuid(),
  profile_user_id uuid not null references auth.users(id) on delete cascade,
  author_user_id uuid not null references auth.users(id) on delete cascade,
  body text not null check (char_length(body) between 1 and 500),
  created_at timestamptz not null default now()
);

create index if not exists community_profile_shouts_recent_idx
  on public.community_profile_shouts (profile_user_id, created_at desc, shout_id desc);

create table if not exists public.community_friends (
  user_id uuid not null references auth.users(id) on delete cascade,
  friend_user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, friend_user_id),
  check (user_id <> friend_user_id)
);

create index if not exists community_friends_friend_idx
  on public.community_friends (friend_user_id);

alter table public.community_profile_shouts enable row level security;
alter table public.community_friends enable row level security;
revoke all on public.community_profile_shouts from public, anon, authenticated;
revoke all on public.community_friends from public, anon, authenticated;

create or replace function public.community_can_read_avatar_path(target_object_path text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.community_avatars as avatar
    where avatar.object_path = target_object_path
      and (
        (avatar.status = 'approved' and (select auth.uid()) is not null)
        or avatar.user_id = (select auth.uid())
        or exists (
          select 1
          from public.community_guardian_links as links
          where links.guardian_user_id = (select auth.uid())
            and links.junior_user_id = avatar.user_id
        )
        or public.community_is_moderator()
      )
  );
$$;

revoke all on function public.community_can_read_avatar_path(text)
  from public, anon, authenticated;
grant execute on function public.community_can_read_avatar_path(text)
  to authenticated;

create or replace function public.community_player_profile(
  target_player_key text,
  include_all_shouts boolean default false
)
returns table (
  profile_user_id uuid,
  player_key text,
  player_name text,
  member_level integer,
  total_points numeric,
  player_rank integer,
  approved_avatar_path text,
  is_member boolean,
  shout_count bigint,
  shouts jsonb,
  friend_count bigint,
  friend_limit integer,
  can_add_friend boolean,
  is_friend boolean,
  can_shout boolean,
  viewer_user_id uuid,
  viewer_level integer,
  viewer_friends_used bigint,
  viewer_friend_limit integer,
  viewer_linked boolean,
  viewer_can_add_friend boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_viewer_user_id uuid := (select auth.uid());
  viewer_player_key text;
  v_viewer_level integer := 1;
  viewer_friend_count bigint := 0;
  target_user_id uuid;
  target_name text;
  target_level integer := 1;
  target_points numeric := 0;
  target_rank integer;
  target_avatar text;
  target_shout_count bigint := 0;
  target_shouts jsonb := '[]'::jsonb;
  target_friend_count bigint := 0;
  friend_cap integer;
  friend_exists boolean := false;
begin
  if v_viewer_user_id is null then
    raise exception 'Sign in is required to view player profiles';
  end if;

  select profile.player_key, coalesce(summary.level, 1)
  into viewer_player_key, v_viewer_level
  from public.member_profiles as profile
  left join public.player_summaries as summary
    on summary.player_key = profile.player_key
  where profile.user_id = v_viewer_user_id;

  select profile.user_id, coalesce(summary.level, 1),
    coalesce(summary.total_points, 0), summary.rank
  into target_user_id, target_level, target_points, target_rank
  from public.member_profiles as profile
  left join public.player_summaries as summary
    on summary.player_key = profile.player_key
  where profile.player_key = target_player_key
    and profile.share_competition_stats;

  if not found then
    if exists (
      select 1
      from public.member_profiles as profile
      where profile.player_key = target_player_key
        and not profile.share_competition_stats
    ) then
      raise exception 'This player profile is not available';
    end if;
    select min(stats.player_name)
    into target_name
    from public.competition_stats as stats
    where stats.player_key = target_player_key;
    if target_name is null then
      raise exception 'Player profile not found';
    end if;
    select coalesce(summary.level, 1), coalesce(summary.total_points, 0), summary.rank
    into target_level, target_points, target_rank
    from public.player_summaries as summary
    where summary.player_key = target_player_key;
    target_level := coalesce(target_level, 1);
    target_points := coalesce(target_points, 0);
  else
    select coalesce(
      (
        select min(stats.player_name)
        from public.competition_stats as stats
        where stats.player_key = target_player_key
      ),
      profile.display_name
    )
    into target_name
    from public.member_profiles as profile
    where profile.user_id = target_user_id;

    select avatar.object_path
    into target_avatar
    from public.community_avatars as avatar
    where avatar.user_id = target_user_id
      and avatar.status = 'approved'
    order by avatar.reviewed_at desc nulls last
    limit 1;

    select count(*) into target_shout_count
    from public.community_profile_shouts as shout
    where shout.profile_user_id = target_user_id;

    select coalesce(jsonb_agg(to_jsonb(recent) order by recent.created_at, recent.shout_id), '[]'::jsonb)
    into target_shouts
    from (
      select
        shout.shout_id,
        shout.body,
        shout.created_at,
        shout.author_user_id,
        public.community_member_name(shout.author_user_id) as author_name,
        author_avatar.object_path as author_avatar_path
      from public.community_profile_shouts as shout
      left join lateral (
        select avatar.object_path
        from public.community_avatars as avatar
        where avatar.user_id = shout.author_user_id
          and avatar.status = 'approved'
        order by avatar.reviewed_at desc nulls last
        limit 1
      ) as author_avatar on true
      where shout.profile_user_id = target_user_id
      order by shout.created_at desc, shout.shout_id desc
      limit case when include_all_shouts then null else 5 end
    ) as recent;

    select count(*) into target_friend_count
    from public.community_friends as friend
    where friend.user_id = target_user_id;
  end if;

  if viewer_player_key is not null then
    select count(*) into viewer_friend_count
    from public.community_friends as friend
    where friend.user_id = viewer_user_id;
  end if;

  friend_cap := target_level * 2 + 5;
  if target_user_id is not null and target_user_id <> v_viewer_user_id then
    select exists (
      select 1 from public.community_friends as friend
      where friend.user_id = v_viewer_user_id
        and friend.friend_user_id = target_user_id
    ) into friend_exists;
  end if;

  return query select
    target_user_id,
    target_player_key,
    target_name,
    target_level,
    target_points,
    target_rank,
    target_avatar,
    target_user_id is not null,
    target_shout_count,
    target_shouts,
    target_friend_count,
    friend_cap,
    target_user_id is not null
      and target_user_id <> v_viewer_user_id
      and public.community_can_use('add_friend')
      and not friend_exists
      and viewer_friend_count < v_viewer_level * 2 + 5,
    friend_exists,
    target_user_id is not null
      and target_user_id <> v_viewer_user_id
      and public.community_can_use('leave_profile_shout'),
    v_viewer_user_id,
    v_viewer_level,
    viewer_friend_count,
    v_viewer_level * 2 + 5,
    viewer_player_key is not null,
    public.community_can_use('add_friend');
end;
$$;

create or replace function public.community_add_profile_shout(
  target_player_key text,
  shout_body text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_user_id uuid;
  new_shout_id uuid;
begin
  if not public.community_can_use('leave_profile_shout') then
    raise exception 'A linked player profile and level 3 are required to leave profile messages';
  end if;
  if char_length(trim(shout_body)) not between 1 and 500 then
    raise exception 'Profile messages must be between 1 and 500 characters';
  end if;

  select profile.user_id into target_user_id
  from public.member_profiles as profile
  where profile.player_key = target_player_key
    and profile.share_competition_stats;
  if not found then
    raise exception 'This player does not have an available member profile';
  end if;
  if target_user_id = (select auth.uid()) then
    raise exception 'You cannot leave a message on your own profile';
  end if;

  insert into public.community_profile_shouts (
    profile_user_id, author_user_id, body
  )
  values (target_user_id, (select auth.uid()), trim(shout_body))
  returning shout_id into new_shout_id;
  return new_shout_id;
end;
$$;

create or replace function public.community_add_friend(target_player_key text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_user_id uuid;
  viewer_level integer;
  current_friend_count bigint;
  friend_cap integer;
begin
  if not public.community_can_use('add_friend') then
    raise exception 'A linked player profile and level 1 are required to add friends';
  end if;

  select profile.user_id into target_user_id
  from public.member_profiles as profile
  where profile.player_key = target_player_key
    and profile.share_competition_stats;
  if not found then
    raise exception 'This player does not have an available member profile';
  end if;
  if target_user_id = (select auth.uid()) then
    raise exception 'You cannot add yourself as a friend';
  end if;

  select coalesce(summary.level, 1)
  into viewer_level
  from public.member_profiles as profile
  left join public.player_summaries as summary on summary.player_key = profile.player_key
  where profile.user_id = (select auth.uid())
  for update of profile;
  friend_cap := coalesce(viewer_level, 1) * 2 + 5;

  if exists (
    select 1 from public.community_friends as friend
    where friend.user_id = (select auth.uid())
      and friend.friend_user_id = target_user_id
  ) then
    return;
  end if;

  select count(*) into current_friend_count
  from public.community_friends as friend
  where friend.user_id = (select auth.uid());
  if current_friend_count >= friend_cap then
    raise exception 'Your friends list is full for your current level';
  end if;

  insert into public.community_friends (user_id, friend_user_id)
  values ((select auth.uid()), target_user_id)
  on conflict do nothing;
end;
$$;

create or replace function public.community_remove_friend(target_user_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.community_friends as friend
  where friend.user_id = (select auth.uid())
    and friend.friend_user_id = target_user_id;
  if not found then
    raise exception 'Friend was not found in your list';
  end if;
end;
$$;

revoke all on function public.community_player_profile(text, boolean)
  from public, anon, authenticated;
revoke all on function public.community_add_profile_shout(text, text)
  from public, anon, authenticated;
revoke all on function public.community_add_friend(text)
  from public, anon, authenticated;
revoke all on function public.community_remove_friend(uuid)
  from public, anon, authenticated;
grant execute on function public.community_player_profile(text, boolean)
  to authenticated;
grant execute on function public.community_add_profile_shout(text, text)
  to authenticated;
grant execute on function public.community_add_friend(text)
  to authenticated;
grant execute on function public.community_remove_friend(uuid)
  to authenticated;

-- ===== 012_shout_notifications_and_moderation.sql =====
-- Enable shout boxes for all player profiles and add opt-in email notifications.

alter table public.community_profile_shouts
  alter column profile_user_id drop not null,
  add column if not exists target_player_key text;

update public.community_profile_shouts as shout
set target_player_key = profile.player_key
from public.member_profiles as profile
where shout.profile_user_id = profile.user_id
  and shout.target_player_key is null;

alter table public.community_profile_shouts
  alter column target_player_key set not null;

create index if not exists community_profile_shouts_player_recent_idx
  on public.community_profile_shouts (target_player_key, created_at desc, shout_id desc);

alter table public.member_profiles
  add column if not exists shout_email_notifications boolean not null default false;

create table if not exists public.community_shout_email_queue (
  notification_id uuid primary key default gen_random_uuid(),
  shout_id uuid not null unique references public.community_profile_shouts(shout_id) on delete cascade,
  recipient_user_id uuid not null references auth.users(id) on delete cascade,
  status text not null default 'pending'
    check (status in ('pending', 'processing', 'sent', 'failed')),
  created_at timestamptz not null default now(),
  sent_at timestamptz,
  last_error text
);

create index if not exists community_shout_email_queue_pending_idx
  on public.community_shout_email_queue (created_at)
  where status = 'pending';

alter table public.community_shout_email_queue enable row level security;
revoke all on public.community_shout_email_queue from public, anon, authenticated;

create or replace function public.community_queue_shout_email_notification()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_user_id uuid;
begin
  select profile.user_id
  into target_user_id
  from public.member_profiles as profile
  where profile.player_key = new.target_player_key
    and profile.shout_email_notifications;

  if target_user_id is not null then
    insert into public.community_shout_email_queue (
      shout_id, recipient_user_id
    )
    values (new.shout_id, target_user_id)
    on conflict (shout_id) do nothing;
  end if;
  return new;
end;
$$;

revoke all on function public.community_queue_shout_email_notification()
  from public, anon, authenticated;

drop trigger if exists community_profile_shout_email_notification
  on public.community_profile_shouts;
create trigger community_profile_shout_email_notification
after insert on public.community_profile_shouts
for each row execute function public.community_queue_shout_email_notification();

drop function if exists public.community_account_settings();
create function public.community_account_settings()
returns table (
  member_level integer,
  can_upload_avatar boolean,
  avatar_status text,
  approved_avatar_path text,
  forum_enabled boolean,
  shout_email_notifications boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    coalesce(summary.level, 1),
    public.community_avatar_upload_allowed(),
    latest.status,
    approved.object_path,
    profile.forum_enabled,
    profile.shout_email_notifications
  from public.member_profiles as profile
  left join public.player_summaries as summary
    on summary.player_key = profile.player_key
  left join lateral (
    select avatar.status
    from public.community_avatars as avatar
    where avatar.user_id = profile.user_id
    order by avatar.submitted_at desc
    limit 1
  ) as latest on true
  left join lateral (
    select avatar.object_path
    from public.community_avatars as avatar
    where avatar.user_id = profile.user_id
      and avatar.status = 'approved'
    order by avatar.reviewed_at desc nulls last
    limit 1
  ) as approved on true
  where profile.user_id = (select auth.uid());
$$;

create or replace function public.community_set_shout_email_notifications(
  enable_notifications boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.member_profiles
  set shout_email_notifications = enable_notifications
  where user_id = (select auth.uid());

  if not found then
    raise exception 'Member account not found';
  end if;
end;
$$;

drop function public.community_player_profile(text, boolean);
create function public.community_player_profile(
  target_player_key text,
  include_all_shouts boolean default false
)
returns table (
  profile_user_id uuid,
  player_key text,
  player_name text,
  member_level integer,
  total_points numeric,
  player_rank integer,
  approved_avatar_path text,
  is_member boolean,
  shout_count bigint,
  shouts jsonb,
  friend_count bigint,
  friend_limit integer,
  can_add_friend boolean,
  is_friend boolean,
  can_shout boolean,
  viewer_user_id uuid,
  viewer_level integer,
  viewer_friends_used bigint,
  viewer_friend_limit integer,
  viewer_linked boolean,
  viewer_can_add_friend boolean,
  viewer_player_key text,
  viewer_is_admin boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_viewer_user_id uuid := (select auth.uid());
  v_viewer_player_key text;
  v_viewer_level integer := 1;
  viewer_friend_count bigint := 0;
  target_user_id uuid;
  target_name text;
  target_level integer := 1;
  target_points numeric := 0;
  target_rank integer;
  target_avatar text;
  target_shout_count bigint := 0;
  target_shouts jsonb := '[]'::jsonb;
  target_friend_count bigint := 0;
  friend_cap integer;
  friend_exists boolean := false;
begin
  if v_viewer_user_id is null then
    raise exception 'Sign in is required to view player profiles';
  end if;

  select profile.player_key, coalesce(summary.level, 1)
  into v_viewer_player_key, v_viewer_level
  from public.member_profiles as profile
  left join public.player_summaries as summary
    on summary.player_key = profile.player_key
  where profile.user_id = v_viewer_user_id;

  select profile.user_id, coalesce(summary.level, 1),
    coalesce(summary.total_points, 0), summary.rank
  into target_user_id, target_level, target_points, target_rank
  from public.member_profiles as profile
  left join public.player_summaries as summary
    on summary.player_key = profile.player_key
  where profile.player_key = $1
    and profile.share_competition_stats;

  if not found then
    if exists (
      select 1
      from public.member_profiles as profile
      where profile.player_key = $1
        and not profile.share_competition_stats
    ) then
      raise exception 'This player profile is not available';
    end if;

    select min(stats.player_name)
    into target_name
    from public.competition_stats as stats
    where stats.player_key = $1;
    if target_name is null then
      raise exception 'Player profile not found';
    end if;
    select coalesce(summary.level, 1), coalesce(summary.total_points, 0), summary.rank
    into target_level, target_points, target_rank
    from public.player_summaries as summary
    where summary.player_key = $1;
    target_level := coalesce(target_level, 1);
    target_points := coalesce(target_points, 0);
  else
    select coalesce(
      (
        select min(stats.player_name)
        from public.competition_stats as stats
        where stats.player_key = $1
      ),
      profile.display_name
    )
    into target_name
    from public.member_profiles as profile
    where profile.user_id = target_user_id;

    select avatar.object_path
    into target_avatar
    from public.community_avatars as avatar
    where avatar.user_id = target_user_id
      and avatar.status = 'approved'
    order by avatar.reviewed_at desc nulls last
    limit 1;

    select count(*) into target_friend_count
    from public.community_friends as friend
    where friend.user_id = target_user_id;
  end if;

  select count(*) into target_shout_count
  from public.community_profile_shouts as shout
  where shout.target_player_key = $1;

  select coalesce(
    jsonb_agg(to_jsonb(recent) order by recent.created_at, recent.shout_id),
    '[]'::jsonb
  )
  into target_shouts
  from (
    select
      shout.shout_id,
      shout.body,
      shout.created_at,
      shout.author_user_id,
      public.community_member_name(shout.author_user_id) as author_name,
      author_avatar.object_path as author_avatar_path
    from public.community_profile_shouts as shout
    left join lateral (
      select avatar.object_path
      from public.community_avatars as avatar
      where avatar.user_id = shout.author_user_id
        and avatar.status = 'approved'
      order by avatar.reviewed_at desc nulls last
      limit 1
    ) as author_avatar on true
    where shout.target_player_key = $1
    order by shout.created_at desc, shout.shout_id desc
    limit case when include_all_shouts then null else 5 end
  ) as recent;

  if v_viewer_player_key is not null then
    select count(*) into viewer_friend_count
    from public.community_friends as friend
    where friend.user_id = v_viewer_user_id;
  end if;

  friend_cap := target_level * 2 + 5;
  if target_user_id is not null and target_user_id <> v_viewer_user_id then
    select exists (
      select 1
      from public.community_friends as friend
      where friend.user_id = v_viewer_user_id
        and friend.friend_user_id = target_user_id
    ) into friend_exists;
  end if;

  return query select
    target_user_id,
    target_player_key,
    target_name,
    target_level,
    target_points,
    target_rank,
    target_avatar,
    target_user_id is not null,
    target_shout_count,
    target_shouts,
    target_friend_count,
    friend_cap,
    target_user_id is not null
      and target_user_id <> v_viewer_user_id
      and public.community_can_use('add_friend')
      and not friend_exists
      and viewer_friend_count < v_viewer_level * 2 + 5,
    friend_exists,
    $1 is distinct from v_viewer_player_key
      and public.community_can_use('leave_profile_shout'),
    v_viewer_user_id,
    v_viewer_level,
    viewer_friend_count,
    v_viewer_level * 2 + 5,
    v_viewer_player_key is not null,
    public.community_can_use('add_friend'),
    v_viewer_player_key,
    public.is_member_admin();
end;
$$;

create or replace function public.community_add_profile_shout(
  target_player_key text,
  shout_body text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_user_id uuid;
  new_shout_id uuid;
begin
  if not public.community_can_use('leave_profile_shout') then
    raise exception 'A linked player profile and level 3 are required to leave profile messages';
  end if;
  if char_length(trim(shout_body)) not between 1 and 500 then
    raise exception 'Profile messages must be between 1 and 500 characters';
  end if;

  if not exists (
    select 1
    from public.competition_stats as stats
    where stats.player_key = $1
  ) then
    raise exception 'Player profile not found';
  end if;
  if exists (
    select 1
    from public.member_profiles as profile
    where profile.player_key = $1
      and not profile.share_competition_stats
  ) then
    raise exception 'This player profile is not available';
  end if;

  select profile.user_id
  into target_user_id
  from public.member_profiles as profile
  where profile.player_key = $1;
  if target_user_id = (select auth.uid()) then
    raise exception 'You cannot leave a message on your own profile';
  end if;

  insert into public.community_profile_shouts (
    profile_user_id, target_player_key, author_user_id, body
  )
  values (
    target_user_id, $1, (select auth.uid()), trim($2)
  )
  returning shout_id into new_shout_id;
  return new_shout_id;
end;
$$;

create or replace function public.admin_delete_profile_shout(target_shout_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;

  delete from public.community_profile_shouts
  where shout_id = target_shout_id;
  if not found then
    raise exception 'Profile message not found';
  end if;
end;
$$;

revoke all on function public.community_account_settings()
  from public, anon, authenticated;
revoke all on function public.community_set_shout_email_notifications(boolean)
  from public, anon, authenticated;
revoke all on function public.community_player_profile(text, boolean)
  from public, anon, authenticated;
revoke all on function public.community_add_profile_shout(text, text)
  from public, anon, authenticated;
revoke all on function public.admin_delete_profile_shout(uuid)
  from public, anon, authenticated;
grant execute on function public.community_account_settings()
  to authenticated;
grant execute on function public.community_set_shout_email_notifications(boolean)
  to authenticated;
grant execute on function public.community_player_profile(text, boolean)
  to authenticated;
grant execute on function public.community_add_profile_shout(text, text)
  to authenticated;
grant execute on function public.admin_delete_profile_shout(uuid)
  to authenticated;

-- ===== 013_admin_progression_powers.sql =====
-- Administrators bypass level thresholds for every live progression power.

create or replace function public.community_has_linked_player()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select public.is_member_admin()
    or exists (
      select 1
      from public.member_profiles as profile
      where profile.user_id = (select auth.uid())
        and profile.player_key is not null
    );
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

revoke all on function public.community_can_use(text)
  from public, anon, authenticated;
grant execute on function public.community_can_use(text)
  to authenticated;

create or replace function public.community_forum_access()
returns table (
  can_enter boolean,
  member_level integer,
  post_count bigint,
  can_create_topic boolean,
  can_reply boolean,
  can_edit boolean,
  is_moderator boolean,
  posting_level integer,
  reply_level integer,
  edit_level integer
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    public.community_has_linked_player(),
    coalesce(summary.level, 1),
    (
      select count(*)
      from public.community_posts as posts
      where posts.author_user_id = profile.user_id
        and not posts.is_removed
    ),
    public.community_can_use('create_topic'),
    public.community_can_use('reply_to_topic'),
    public.community_can_use('edit_own_post'),
    public.community_is_moderator(),
    coalesce(
      (
        select rules.minimum_level
        from public.community_progression_rules as rules
        where rules.ability_id = 'create_topic'
          and rules.is_live
      ),
      1
    ),
    coalesce(
      (
        select rules.minimum_level
        from public.community_progression_rules as rules
        where rules.ability_id = 'reply_to_topic'
          and rules.is_live
      ),
      1
    ),
    coalesce(
      (
        select rules.minimum_level
        from public.community_progression_rules as rules
        where rules.ability_id = 'edit_own_post'
          and rules.is_live
      ),
      2
    )
  from public.member_profiles as profile
  left join public.player_summaries as summary
    on summary.player_key = profile.player_key
  where profile.user_id = (select auth.uid());
$$;

revoke all on function public.community_has_linked_player()
  from public, anon, authenticated;
revoke all on function public.community_forum_access()
  from public, anon, authenticated;
grant execute on function public.community_forum_access()
  to authenticated;

create or replace function public.community_avatar_upload_allowed()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when public.is_member_admin() then exists (
      select 1
      from public.community_progression_rules as rule
      where rule.ability_id = 'upload_avatar'
        and rule.is_live
    )
    else exists (
      select 1
      from public.member_profiles as profile
      left join public.player_summaries as summary
        on summary.player_key = profile.player_key
      join public.community_progression_rules as rule
        on rule.ability_id = 'upload_avatar'
        and rule.is_live
      where profile.user_id = (select auth.uid())
        and profile.player_key is not null
        and coalesce(summary.level, 1) >= rule.minimum_level
    )
  end;
$$;

drop function public.community_points_summary();
create function public.community_points_summary()
returns table (
  player_linked boolean,
  member_level integer,
  total_points numeric,
  member_rank integer,
  next_level_total_points numeric,
  points_to_next_level numeric,
  competition_breakdown jsonb,
  unlocked_powers jsonb,
  is_admin boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  with account_summary as (
    select
      profile.player_key,
      profile.player_key is not null as player_linked,
      coalesce(summary.level, 1)::integer as member_level,
      coalesce(summary.total_points, 0)::numeric as total_points,
      summary.rank as member_rank,
      profile.role = 'admin' as is_admin,
      (
        coalesce(summary.level, 1)::numeric * 100
        + 10 * (coalesce(summary.level, 1) - 1) * coalesce(summary.level, 1) / 2
      )::numeric as next_level_total_points
    from public.member_profiles as profile
    left join public.player_summaries as summary
      on summary.player_key = profile.player_key
    where profile.user_id = (select auth.uid())
  )
  select
    account.player_linked,
    account.member_level,
    account.total_points,
    account.member_rank,
    account.next_level_total_points,
    case
      when account.player_linked
        then greatest(0, account.next_level_total_points - account.total_points)
      else 0
    end,
    coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'competition_id', grouped.competition_id,
          'competition', grouped.competition_name,
          'total_points', grouped.total_points,
          'seasons', grouped.seasons
        )
        order by grouped.competition_name
      )
      from (
        select
          season_totals.competition_id,
          case season_totals.competition_id
            when 'peteroberts' then 'Wednesday Handicap'
            when 'sltc' then 'Squash Levels Team Challenge'
            when 'generationcup' then 'Generation Cup'
            when 'juniorclubnight' then 'Junior Handicap'
            when 'racketballclubnight' then 'Racketball Handicap'
            when 'boxleagues' then 'Box Leagues'
            else season_totals.competition_id
          end as competition_name,
          sum(season_totals.season_points) as total_points,
          jsonb_agg(
            jsonb_build_object(
              'season', season_totals.season,
              'points', season_totals.season_points
            )
            order by season_totals.season desc
          ) as seasons
        from (
          select
            stats.competition as competition_id,
            stats.season,
            sum(coalesce(stats.points, 0)) as season_points
          from public.competition_stats as stats
          where account.player_linked
            and stats.player_key = account.player_key
          group by stats.competition, stats.season
        ) as season_totals
        group by season_totals.competition_id
      ) as grouped
    ), '[]'::jsonb),
    coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'ability_id', rules.ability_id,
          'description', rules.description,
          'minimum_level', rules.minimum_level
        )
        order by rules.minimum_level, rules.ability_id
      )
      from public.community_progression_rules as rules
      where rules.is_live
        and (
          account.is_admin
          or (
            account.player_linked
            and rules.minimum_level <= account.member_level
          )
        )
    ), '[]'::jsonb),
    account.is_admin
  from account_summary as account;
$$;

revoke all on function public.community_points_summary()
  from public, anon, authenticated;
grant execute on function public.community_points_summary()
  to authenticated;

-- ===== 014_stats_activity_feed.sql =====
-- Record leaderboard movements and level-ups when competition data is refreshed.

create table if not exists public.stats_activity (
  activity_id bigint generated always as identity primary key,
  player_key text not null,
  activity_type text not null
    check (activity_type in ('level_up', 'rank_change')),
  previous_value integer not null,
  new_value integer not null,
  created_at timestamptz not null default now()
);

create index if not exists stats_activity_recent_idx
  on public.stats_activity (created_at desc, activity_id desc);

alter table public.stats_activity enable row level security;
revoke all on public.stats_activity from public, anon, authenticated;

create or replace function public.admin_replace_competition_data(
  stat_rows jsonb,
  summary_rows jsonb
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

  if jsonb_typeof(stat_rows) is distinct from 'array'
    or jsonb_typeof(summary_rows) is distinct from 'array' then
    raise exception 'Competition data must be supplied as arrays';
  end if;

  if jsonb_array_length(stat_rows) > 50000
    or jsonb_array_length(summary_rows) > 20000 then
    raise exception 'Competition import is larger than the allowed limit';
  end if;

  create temporary table previous_player_summaries
  on commit drop
  as
  select player_key, level, rank
  from public.player_summaries;

  delete from public.competition_stats
  where id is not null;
  delete from public.player_summaries
  where player_key is not null;

  insert into public.competition_stats (
    player_key,
    player_name,
    competition,
    season,
    points,
    details
  )
  select
    imported.player_key,
    imported.player_name,
    imported.competition,
    imported.season,
    imported.points,
    coalesce(imported.details, '{}'::jsonb)
  from jsonb_to_recordset(stat_rows) as imported(
    player_key text,
    player_name text,
    competition text,
    season text,
    points numeric,
    details jsonb
  );

  insert into public.player_summaries (
    player_key,
    level,
    total_points,
    rank
  )
  select
    imported.player_key,
    imported.level,
    imported.total_points,
    imported.rank
  from jsonb_to_recordset(summary_rows) as imported(
    player_key text,
    level integer,
    total_points numeric,
    rank integer
  );

  insert into public.stats_activity (
    player_key, activity_type, previous_value, new_value
  )
  select
    previous.player_key,
    'level_up',
    previous.level,
    current.level
  from pg_temp.previous_player_summaries as previous
  join public.player_summaries as current
    on current.player_key = previous.player_key
  where current.level > previous.level;

  insert into public.stats_activity (
    player_key, activity_type, previous_value, new_value
  )
  select
    previous.player_key,
    'rank_change',
    previous.rank,
    current.rank
  from pg_temp.previous_player_summaries as previous
  join public.player_summaries as current
    on current.player_key = previous.player_key
  where previous.rank is not null
    and current.rank is not null
    and current.rank <> previous.rank;
end;
$$;

revoke all on function public.admin_replace_competition_data(jsonb, jsonb)
  from public, anon;
grant execute on function public.admin_replace_competition_data(jsonb, jsonb)
  to authenticated;

create or replace function public.community_recent_stats_activity(
  limit_count integer default 12
)
returns table (
  activity_id bigint,
  activity_type text,
  player_name text,
  player_key text,
  previous_value integer,
  new_value integer,
  created_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    activity.activity_id,
    activity.activity_type,
    case
      when coalesce(member.share_competition_stats, true) then coalesce(
        (
          select min(stats.player_name)
          from public.competition_stats as stats
          where stats.player_key = activity.player_key
        ),
        member.display_name,
        'Community player'
      )
      else 'Anonymous player'
    end,
    case
      when coalesce(member.share_competition_stats, true)
        then activity.player_key
      else null
    end,
    activity.previous_value,
    activity.new_value,
    activity.created_at
  from public.stats_activity as activity
  left join public.member_profiles as member
    on member.player_key = activity.player_key
  where (select auth.uid()) is not null
  order by activity.created_at desc, activity.activity_id desc
  limit greatest(1, least(coalesce(limit_count, 12), 50));
$$;

revoke all on function public.community_recent_stats_activity(integer)
  from public, anon, authenticated;
grant execute on function public.community_recent_stats_activity(integer)
  to authenticated;

-- ===== 015_member_friends_list.sql =====
-- Return the signed-in member's friends with profile and approved avatar data.

create or replace function public.community_list_friends()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with viewer as (
    select
      coalesce(summary.level, 1)::integer as member_level,
      (
        select count(*)
        from public.community_friends as friendship
        where friendship.user_id = profile.user_id
      )::integer as friends_used
    from public.member_profiles as profile
    left join public.player_summaries as summary
      on summary.player_key = profile.player_key
    where profile.user_id = (select auth.uid())
  ),
  friend_rows as (
    select
      friendship.friend_user_id,
      profile.player_key,
      profile.share_competition_stats,
      coalesce(summary.level, 1)::integer as member_level,
      coalesce(summary.total_points, 0)::numeric as total_points,
      summary.rank as member_rank,
      coalesce(
        case
          when profile.share_competition_stats then (
            select min(stats.player_name)
            from public.competition_stats as stats
            where stats.player_key = profile.player_key
          )
        end,
        profile.display_name,
        'Community member'
      ) as friend_name,
      case
        when profile.share_competition_stats then profile.player_key
        else null
      end as public_player_key,
      avatar.object_path as approved_avatar_path,
      friendship.created_at as friendship_created_at
    from public.community_friends as friendship
    join public.member_profiles as profile
      on profile.user_id = friendship.friend_user_id
    left join public.player_summaries as summary
      on summary.player_key = profile.player_key
    left join lateral (
      select community_avatar.object_path
      from public.community_avatars as community_avatar
      where community_avatar.user_id = profile.user_id
        and community_avatar.status = 'approved'
      order by community_avatar.reviewed_at desc nulls last
      limit 1
    ) as avatar on true
    where friendship.user_id = (select auth.uid())
  )
  select jsonb_build_object(
    'member_level', coalesce((select viewer.member_level from viewer), 1),
    'friends_used', coalesce((select viewer.friends_used from viewer), 0),
    'friend_limit', coalesce((select viewer.member_level from viewer), 1) * 2 + 5,
    'friends', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'friend_user_id', friend.friend_user_id,
            'player_key', friend.public_player_key,
            'profile_available',
              friend.share_competition_stats and friend.player_key is not null,
            'friend_name', friend.friend_name,
            'member_level', friend.member_level,
            'total_points', friend.total_points,
            'member_rank', friend.member_rank,
            'approved_avatar_path', friend.approved_avatar_path,
            'friendship_created_at', friend.friendship_created_at
          )
          order by lower(friend.friend_name), friend.friend_user_id
        )
        from friend_rows as friend
      ),
      '[]'::jsonb
    )
  )
  where (select auth.uid()) is not null;
$$;

revoke all on function public.community_list_friends()
  from public, anon, authenticated;
grant execute on function public.community_list_friends()
  to authenticated;

-- ===== 016_social_profiles_and_progress_history.sql =====
-- Let members friend any public player and expose import-to-import progress.

alter table public.community_friends
  drop constraint if exists community_friends_pkey;

alter table public.community_friends
  alter column friend_user_id drop not null,
  add column if not exists friend_player_key text;

update public.community_friends as friendship
set friend_player_key = profile.player_key
from public.member_profiles as profile
where profile.user_id = friendship.friend_user_id
  and friendship.friend_player_key is null;

-- Preserve older friendships with member accounts that are not linked to a player profile.

with duplicate_friendships as (
  select
    ctid,
    row_number() over (
      partition by user_id, friend_player_key
      order by created_at, ctid
    ) as duplicate_number
  from public.community_friends
  where friend_player_key is not null
)
delete from public.community_friends as friendship
using duplicate_friendships as duplicate
where friendship.ctid = duplicate.ctid
  and duplicate.duplicate_number > 1;

create unique index if not exists community_friends_owner_player_unique
  on public.community_friends (user_id, friend_player_key);
create unique index if not exists community_friends_owner_unlinked_user_unique
  on public.community_friends (user_id, friend_user_id)
  where friend_player_key is null and friend_user_id is not null;
create index if not exists community_friends_player_idx
  on public.community_friends (friend_player_key);

alter table public.stats_activity
  add column if not exists previous_points numeric,
  add column if not exists new_points numeric,
  add column if not exists points_gained numeric,
  add column if not exists previous_rank integer,
  add column if not exists new_rank integer,
  add column if not exists previous_level integer,
  add column if not exists new_level integer;

update public.stats_activity
set previous_level = previous_value,
    new_level = new_value
where activity_type = 'level_up'
  and previous_level is null;

update public.stats_activity
set previous_rank = previous_value,
    new_rank = new_value
where activity_type = 'rank_change'
  and previous_rank is null;

alter table public.stats_activity
  drop constraint if exists stats_activity_activity_type_check;
alter table public.stats_activity
  add constraint stats_activity_activity_type_check
  check (activity_type in ('level_up', 'rank_change', 'stats_update'));

create or replace function public.community_add_friend(target_player_key text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_user_id uuid;
  viewer_player_key text;
  viewer_level integer := 1;
  current_friend_count bigint;
  friend_cap integer;
begin
  if not public.community_can_use('add_friend') then
    raise exception 'A linked player profile and level 1 are required to add friends';
  end if;

  if not exists (
    select 1
    from public.competition_stats as stats
    where stats.player_key = $1
  ) then
    raise exception 'Player profile not found';
  end if;

  if exists (
    select 1
    from public.member_profiles as profile
    where profile.player_key = $1
      and not profile.share_competition_stats
  ) then
    raise exception 'This player profile is not available';
  end if;

  select profile.user_id
  into target_user_id
  from public.member_profiles as profile
  where profile.player_key = $1
    and profile.share_competition_stats;

  select profile.player_key, coalesce(summary.level, 1)
  into viewer_player_key, viewer_level
  from public.member_profiles as profile
  left join public.player_summaries as summary
    on summary.player_key = profile.player_key
  where profile.user_id = (select auth.uid())
  for update of profile;

  if $1 = viewer_player_key then
    raise exception 'You cannot add yourself as a friend';
  end if;

  update public.community_friends as friendship
  set friend_player_key = $1
  where friendship.user_id = (select auth.uid())
    and friendship.friend_user_id = target_user_id
    and friendship.friend_player_key is null;
  if found then
    return;
  end if;

  if exists (
    select 1
    from public.community_friends as friendship
    where friendship.user_id = (select auth.uid())
      and friendship.friend_player_key = $1
  ) then
    return;
  end if;

  friend_cap := coalesce(viewer_level, 1) * 2 + 5;
  select count(*)
  into current_friend_count
  from public.community_friends as friendship
  where friendship.user_id = (select auth.uid());
  if current_friend_count >= friend_cap then
    raise exception 'Your friends list is full for your current level';
  end if;

  insert into public.community_friends (
    user_id, friend_user_id, friend_player_key
  )
  values ((select auth.uid()), target_user_id, $1)
  on conflict (user_id, friend_player_key) do nothing;
end;
$$;

create or replace function public.community_remove_friend_by_player_key(
  target_player_key text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.community_friends as friendship
  where friendship.user_id = (select auth.uid())
    and (
      friendship.friend_player_key = target_player_key
      or (
        friendship.friend_player_key is null
        and exists (
          select 1
          from public.member_profiles as profile
          where profile.user_id = friendship.friend_user_id
            and profile.player_key = target_player_key
        )
      )
    );
  if not found then
    raise exception 'Friend was not found in your list';
  end if;
end;
$$;

drop function public.community_list_friends();
create function public.community_list_friends()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with viewer as (
    select
      coalesce(summary.level, 1)::integer as member_level,
      (
        select count(*)
        from public.community_friends as friendship
        where friendship.user_id = profile.user_id
      )::integer as friends_used
    from public.member_profiles as profile
    left join public.player_summaries as summary
      on summary.player_key = profile.player_key
    where profile.user_id = (select auth.uid())
  ),
  friend_rows as (
    select
      friendship.friend_user_id,
      coalesce(friendship.friend_player_key, profile.player_key) as friend_player_key,
      profile.user_id is null as is_unregistered,
      coalesce(profile.share_competition_stats, true) as share_competition_stats,
      coalesce(summary.level, 1)::integer as member_level,
      coalesce(summary.total_points, 0)::numeric as total_points,
      summary.rank as member_rank,
      case
        when profile.user_id is null or profile.share_competition_stats then
          coalesce(
            (
              select min(stats.player_name)
              from public.competition_stats as stats
              where stats.player_key = coalesce(
                friendship.friend_player_key,
                profile.player_key
              )
            ),
            profile.display_name,
            'Community player'
          )
        else coalesce(profile.display_name, 'Community member')
      end as friend_name,
      avatar.object_path as approved_avatar_path,
      friendship.created_at as friendship_created_at
    from public.community_friends as friendship
    left join public.member_profiles as profile
      on profile.user_id = friendship.friend_user_id
    left join public.player_summaries as summary
      on summary.player_key = coalesce(friendship.friend_player_key, profile.player_key)
    left join lateral (
      select community_avatar.object_path
      from public.community_avatars as community_avatar
      where community_avatar.user_id = friendship.friend_user_id
        and community_avatar.status = 'approved'
      order by community_avatar.reviewed_at desc nulls last
      limit 1
    ) as avatar on true
    where friendship.user_id = (select auth.uid())
      and (
        exists (
          select 1
          from public.competition_stats as stats
          where stats.player_key = friendship.friend_player_key
        )
        or (
        friendship.user_id = (select auth.uid())
        and friendship.friend_player_key is null
        and friendship.friend_user_id is not null
        )
      )
  )
  select jsonb_build_object(
    'member_level', coalesce((select viewer.member_level from viewer), 1),
    'friends_used', coalesce((select viewer.friends_used from viewer), 0),
    'friend_limit', coalesce((select viewer.member_level from viewer), 1) * 2 + 5,
    'friends', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'friend_user_id', friend.friend_user_id,
            'friend_key', friend.friend_player_key,
            'player_key', case
              when friend.friend_player_key is not null
                and (friend.is_unregistered or friend.share_competition_stats)
                then friend.friend_player_key
              else null
            end,
            'profile_available',
              friend.friend_player_key is not null
                and (friend.is_unregistered or friend.share_competition_stats),
            'friend_name', friend.friend_name,
            'member_level', friend.member_level,
            'total_points', friend.total_points,
            'member_rank', friend.member_rank,
            'approved_avatar_path', friend.approved_avatar_path,
            'friendship_created_at', friend.friendship_created_at
          )
          order by lower(friend.friend_name), friend.friend_player_key
        )
        from friend_rows as friend
      ),
      '[]'::jsonb
    )
  )
  where (select auth.uid()) is not null;
$$;

drop function public.community_player_profile(text, boolean);
create function public.community_player_profile(
  target_player_key text,
  include_all_shouts boolean default false
)
returns table (
  profile_user_id uuid,
  player_key text,
  player_name text,
  member_level integer,
  total_points numeric,
  player_rank integer,
  approved_avatar_path text,
  is_member boolean,
  member_role text,
  shout_count bigint,
  shouts jsonb,
  friend_count bigint,
  friend_limit integer,
  can_add_friend boolean,
  is_friend boolean,
  can_shout boolean,
  viewer_user_id uuid,
  viewer_level integer,
  viewer_friends_used bigint,
  viewer_friend_limit integer,
  viewer_linked boolean,
  viewer_can_add_friend boolean,
  viewer_player_key text,
  viewer_is_admin boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_viewer_user_id uuid := (select auth.uid());
  v_viewer_player_key text;
  v_viewer_level integer := 1;
  viewer_friend_count bigint := 0;
  target_user_id uuid;
  target_name text;
  target_role text := 'Competition player';
  target_level integer := 1;
  target_points numeric := 0;
  target_rank integer;
  target_avatar text;
  target_shout_count bigint := 0;
  target_shouts jsonb := '[]'::jsonb;
  target_friend_count bigint := 0;
  friend_cap integer;
  friend_exists boolean := false;
begin
  if v_viewer_user_id is null then
    raise exception 'Sign in is required to view player profiles';
  end if;

  select profile.player_key, coalesce(summary.level, 1)
  into v_viewer_player_key, v_viewer_level
  from public.member_profiles as profile
  left join public.player_summaries as summary
    on summary.player_key = profile.player_key
  where profile.user_id = v_viewer_user_id;

  if not exists (
    select 1
    from public.competition_stats as stats
    where stats.player_key = $1
  ) then
    raise exception 'Player profile not found';
  end if;
  if exists (
    select 1
    from public.member_profiles as profile
    where profile.player_key = $1
      and not profile.share_competition_stats
  ) then
    raise exception 'This player profile is not available';
  end if;

  select
    profile.user_id,
    coalesce(summary.level, 1),
    coalesce(summary.total_points, 0),
    summary.rank,
    case
      when profile.role = 'admin' then 'Administrator'
      when profile.is_moderator then 'Moderator'
      when profile.user_id is not null then 'Community member'
      else 'Competition player'
    end
  into target_user_id, target_level, target_points, target_rank, target_role
  from public.competition_stats as stats
  left join public.member_profiles as profile
    on profile.player_key = stats.player_key
  left join public.player_summaries as summary
    on summary.player_key = stats.player_key
  where stats.player_key = $1
  limit 1;

  select min(stats.player_name)
  into target_name
  from public.competition_stats as stats
  where stats.player_key = $1;

  if target_user_id is not null then
    select avatar.object_path
    into target_avatar
    from public.community_avatars as avatar
    where avatar.user_id = target_user_id
      and avatar.status = 'approved'
    order by avatar.reviewed_at desc nulls last
    limit 1;

    select count(*)
    into target_friend_count
    from public.community_friends as friendship
    where friendship.user_id = target_user_id;
  end if;

  select count(*)
  into target_shout_count
  from public.community_profile_shouts as shout
  where shout.target_player_key = $1;

  select coalesce(
    jsonb_agg(to_jsonb(recent) order by recent.created_at, recent.shout_id),
    '[]'::jsonb
  )
  into target_shouts
  from (
    select
      shout.shout_id,
      shout.body,
      shout.created_at,
      shout.author_user_id,
      public.community_member_name(shout.author_user_id) as author_name,
      author_avatar.object_path as author_avatar_path
    from public.community_profile_shouts as shout
    left join lateral (
      select avatar.object_path
      from public.community_avatars as avatar
      where avatar.user_id = shout.author_user_id
        and avatar.status = 'approved'
      order by avatar.reviewed_at desc nulls last
      limit 1
    ) as author_avatar on true
    where shout.target_player_key = $1
    order by shout.created_at desc, shout.shout_id desc
    limit case when include_all_shouts then null else 5 end
  ) as recent;

  select count(*)
  into viewer_friend_count
  from public.community_friends as friendship
  where friendship.user_id = v_viewer_user_id;

  friend_cap := target_level * 2 + 5;
  select exists (
    select 1
    from public.community_friends as friendship
    where friendship.user_id = v_viewer_user_id
      and (
        friendship.friend_player_key = $1
        or (
          friendship.friend_player_key is null
          and friendship.friend_user_id = target_user_id
        )
      )
  )
  into friend_exists;

  return query select
    target_user_id,
    $1,
    target_name,
    target_level,
    target_points,
    target_rank,
    target_avatar,
    target_user_id is not null,
    target_role,
    target_shout_count,
    target_shouts,
    target_friend_count,
    friend_cap,
    $1 is distinct from v_viewer_player_key
      and public.community_can_use('add_friend')
      and not friend_exists
      and viewer_friend_count < v_viewer_level * 2 + 5,
    friend_exists,
    $1 is distinct from v_viewer_player_key
      and public.community_can_use('leave_profile_shout'),
    v_viewer_user_id,
    v_viewer_level,
    viewer_friend_count,
    v_viewer_level * 2 + 5,
    v_viewer_player_key is not null,
    public.community_can_use('add_friend'),
    v_viewer_player_key,
    public.is_member_admin();
end;
$$;

create or replace function public.community_player_activity(
  target_player_key text,
  limit_count integer default 10
)
returns table (
  activity_id bigint,
  activity_type text,
  points_gained numeric,
  previous_points numeric,
  new_points numeric,
  previous_rank integer,
  new_rank integer,
  previous_level integer,
  new_level integer,
  created_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required to view player activity';
  end if;
  if not exists (
    select 1
    from public.competition_stats as stats
    where stats.player_key = $1
  ) then
    raise exception 'Player profile not found';
  end if;
  if exists (
    select 1
    from public.member_profiles as profile
    where profile.player_key = $1
      and not profile.share_competition_stats
  ) then
    raise exception 'This player profile is not available';
  end if;

  return query
  select
    activity.activity_id,
    activity.activity_type,
    activity.points_gained,
    activity.previous_points,
    activity.new_points,
    coalesce(activity.previous_rank,
      case when activity.activity_type = 'rank_change' then activity.previous_value end),
    coalesce(activity.new_rank,
      case when activity.activity_type = 'rank_change' then activity.new_value end),
    coalesce(activity.previous_level,
      case when activity.activity_type = 'level_up' then activity.previous_value end),
    coalesce(activity.new_level,
      case when activity.activity_type = 'level_up' then activity.new_value end),
    activity.created_at
  from public.stats_activity as activity
  where activity.player_key = $1
  order by activity.created_at desc, activity.activity_id desc
  limit greatest(1, least(coalesce(limit_count, 10), 50));
end;
$$;

create or replace function public.community_my_points_activity(
  limit_count integer default 10
)
returns table (
  activity_id bigint,
  points_gained numeric,
  created_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    activity.activity_id,
    activity.points_gained,
    activity.created_at
  from public.stats_activity as activity
  join public.member_profiles as profile
    on profile.player_key = activity.player_key
  where profile.user_id = (select auth.uid())
    and activity.points_gained is not null
    and activity.points_gained <> 0
  order by activity.created_at desc, activity.activity_id desc
  limit greatest(1, least(coalesce(limit_count, 10), 50));
$$;

drop function public.community_recent_stats_activity(integer);
create function public.community_recent_stats_activity(
  limit_count integer default 12
)
returns table (
  activity_id bigint,
  activity_type text,
  player_name text,
  player_key text,
  points_gained numeric,
  previous_rank integer,
  new_rank integer,
  previous_level integer,
  new_level integer,
  created_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    activity.activity_id,
    activity.activity_type,
    case
      when coalesce(member.share_competition_stats, true) then coalesce(
        (
          select min(stats.player_name)
          from public.competition_stats as stats
          where stats.player_key = activity.player_key
        ),
        member.display_name,
        'Community player'
      )
      else 'Anonymous player'
    end,
    case
      when coalesce(member.share_competition_stats, true)
        then activity.player_key
      else null
    end,
    activity.points_gained,
    coalesce(activity.previous_rank,
      case when activity.activity_type = 'rank_change' then activity.previous_value end),
    coalesce(activity.new_rank,
      case when activity.activity_type = 'rank_change' then activity.new_value end),
    coalesce(activity.previous_level,
      case when activity.activity_type = 'level_up' then activity.previous_value end),
    coalesce(activity.new_level,
      case when activity.activity_type = 'level_up' then activity.new_value end),
    activity.created_at
  from public.stats_activity as activity
  left join public.member_profiles as member
    on member.player_key = activity.player_key
  where (select auth.uid()) is not null
  order by activity.created_at desc, activity.activity_id desc
  limit greatest(1, least(coalesce(limit_count, 12), 50));
$$;

create or replace function public.admin_replace_competition_data(
  stat_rows jsonb,
  summary_rows jsonb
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
  if jsonb_typeof(stat_rows) is distinct from 'array'
    or jsonb_typeof(summary_rows) is distinct from 'array' then
    raise exception 'Competition data must be supplied as arrays';
  end if;
  if jsonb_array_length(stat_rows) > 50000
    or jsonb_array_length(summary_rows) > 20000 then
    raise exception 'Competition import is larger than the allowed limit';
  end if;

  create temporary table previous_player_summaries
  on commit drop
  as
  select player_key, level, total_points, rank
  from public.player_summaries;

  delete from public.competition_stats where id is not null;
  delete from public.player_summaries where player_key is not null;

  insert into public.competition_stats (
    player_key, player_name, competition, season, points, details
  )
  select
    imported.player_key, imported.player_name, imported.competition,
    imported.season, imported.points, coalesce(imported.details, '{}'::jsonb)
  from jsonb_to_recordset(stat_rows) as imported(
    player_key text,
    player_name text,
    competition text,
    season text,
    points numeric,
    details jsonb
  );

  insert into public.player_summaries (
    player_key, level, total_points, rank
  )
  select imported.player_key, imported.level, imported.total_points, imported.rank
  from jsonb_to_recordset(summary_rows) as imported(
    player_key text,
    level integer,
    total_points numeric,
    rank integer
  );

  insert into public.stats_activity (
    player_key,
    activity_type,
    previous_value,
    new_value,
    previous_points,
    new_points,
    points_gained,
    previous_rank,
    new_rank,
    previous_level,
    new_level
  )
  select
    previous.player_key,
    'stats_update',
    coalesce(previous.rank, 0),
    coalesce(current.rank, 0),
    previous.total_points,
    current.total_points,
    current.total_points - previous.total_points,
    previous.rank,
    current.rank,
    previous.level,
    current.level
  from pg_temp.previous_player_summaries as previous
  join public.player_summaries as current
    on current.player_key = previous.player_key
  where current.total_points is distinct from previous.total_points
     or current.rank is distinct from previous.rank
     or current.level is distinct from previous.level;
end;
$$;

create or replace function public.community_player_profile_role(
  target_player_key text
)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when profile.role = 'admin' then 'Administrator'
    when profile.is_moderator then 'Moderator'
    when profile.user_id is not null then 'Community member'
    else 'Competition player'
  end
  from public.member_profiles as profile
  where profile.player_key = target_player_key
    and profile.share_competition_stats
  union all
  select 'Competition player'
  where not exists (
    select 1
    from public.member_profiles as profile
    where profile.player_key = target_player_key
      and profile.share_competition_stats
  )
    and exists (
      select 1
      from public.competition_stats as stats
      where stats.player_key = target_player_key
    )
  limit 1;
$$;

revoke all on function public.community_add_friend(text)
  from public, anon, authenticated;
revoke all on function public.community_remove_friend_by_player_key(text)
  from public, anon, authenticated;
revoke all on function public.community_list_friends()
  from public, anon, authenticated;
revoke all on function public.community_player_profile(text, boolean)
  from public, anon, authenticated;
revoke all on function public.community_player_activity(text, integer)
  from public, anon, authenticated;
revoke all on function public.community_my_points_activity(integer)
  from public, anon, authenticated;
revoke all on function public.community_recent_stats_activity(integer)
  from public, anon, authenticated;
revoke all on function public.admin_replace_competition_data(jsonb, jsonb)
  from public, anon;
revoke all on function public.community_player_profile_role(text)
  from public, anon, authenticated;
grant execute on function public.community_add_friend(text)
  to authenticated;
grant execute on function public.community_remove_friend_by_player_key(text)
  to authenticated;
grant execute on function public.community_list_friends()
  to authenticated;
grant execute on function public.community_player_profile(text, boolean)
  to authenticated;
grant execute on function public.community_player_activity(text, integer)
  to authenticated;
grant execute on function public.community_my_points_activity(integer)
  to authenticated;
grant execute on function public.community_recent_stats_activity(integer)
  to authenticated;
grant execute on function public.admin_replace_competition_data(jsonb, jsonb)
  to authenticated;
grant execute on function public.community_player_profile_role(text)
  to authenticated;
