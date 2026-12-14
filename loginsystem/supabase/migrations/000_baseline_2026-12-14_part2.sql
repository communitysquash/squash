-- Baseline part 2 of 4 (2026-12-14).
-- FRESH DATABASES ONLY: run parts 1-4 in order, then numbered migrations
-- from 065 onwards. Do NOT run on the existing production database,
-- which already has these applied. Original files are archived in
-- migrations/archive-001-064/.
-- ===== 017_permanent_player_progress_history.sql =====
-- Keep import history permanently and connect each progress update to its competitions.

alter table public.stats_activity
  add column if not exists changed_competitions jsonb not null default '[]'::jsonb;

drop function public.community_player_activity(text, integer);
create function public.community_player_activity(
  target_player_key text,
  include_all_history boolean default false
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
  changed_competitions jsonb,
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
    coalesce(activity.changed_competitions, '[]'::jsonb),
    activity.created_at
  from public.stats_activity as activity
  where activity.player_key = $1
  order by activity.created_at desc, activity.activity_id desc
  limit case when include_all_history then null else 5 end;
end;
$$;

drop function public.community_my_points_activity(integer);
create function public.community_my_points_activity(
  include_all_history boolean default false
)
returns table (
  activity_id bigint,
  activity_type text,
  points_gained numeric,
  previous_points numeric,
  new_points numeric,
  previous_level integer,
  new_level integer,
  changed_competitions jsonb,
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
    activity.points_gained,
    activity.previous_points,
    activity.new_points,
    coalesce(activity.previous_level,
      case when activity.activity_type = 'level_up' then activity.previous_value end),
    coalesce(activity.new_level,
      case when activity.activity_type = 'level_up' then activity.new_value end),
    coalesce(activity.changed_competitions, '[]'::jsonb),
    activity.created_at
  from public.stats_activity as activity
  join public.member_profiles as profile
    on profile.player_key = activity.player_key
  where profile.user_id = (select auth.uid())
    and (
      (
        activity.points_gained is not null
        and (
          activity.points_gained <> 0
          or activity.changed_competitions <> '[]'::jsonb
        )
      )
      or activity.activity_type = 'level_up'
      or activity.previous_level is distinct from activity.new_level
    )
  order by activity.created_at desc, activity.activity_id desc
  limit case when include_all_history then null else 5 end;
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

  create temporary table previous_competition_totals
  on commit drop
  as
  select player_key, competition, sum(points) as total_points
  from public.competition_stats
  group by player_key, competition;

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

  create temporary table current_competition_totals
  on commit drop
  as
  select player_key, competition, sum(points) as total_points
  from public.competition_stats
  group by player_key, competition;

  with competition_changes as (
    select
      coalesce(previous.player_key, current.player_key) as player_key,
      coalesce(previous.competition, current.competition) as competition,
      coalesce(previous.total_points, 0) as previous_points,
      coalesce(current.total_points, 0) as new_points
    from pg_temp.previous_competition_totals as previous
    full join pg_temp.current_competition_totals as current
      on current.player_key = previous.player_key
      and current.competition = previous.competition
    where previous.total_points is distinct from current.total_points
  ),
  event_changes as (
    select
      changes.player_key,
      jsonb_agg(
        jsonb_build_object(
          'competition', changes.competition,
          'previous_points', changes.previous_points,
          'new_points', changes.new_points,
          'points_gained', changes.new_points - changes.previous_points
        )
        order by changes.competition
      ) as changed_competitions
    from competition_changes as changes
    group by changes.player_key
  )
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
    new_level,
    changed_competitions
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
    current.level,
    coalesce(events.changed_competitions, '[]'::jsonb)
  from pg_temp.previous_player_summaries as previous
  join public.player_summaries as current
    on current.player_key = previous.player_key
  left join event_changes as events
    on events.player_key = previous.player_key
  where current.total_points is distinct from previous.total_points
     or current.rank is distinct from previous.rank
     or current.level is distinct from previous.level
     or events.player_key is not null;
end;
$$;

revoke all on function public.community_player_activity(text, boolean)
  from public, anon, authenticated;
revoke all on function public.community_my_points_activity(boolean)
  from public, anon, authenticated;
revoke all on function public.admin_replace_competition_data(jsonb, jsonb)
  from public, anon;
grant execute on function public.community_player_activity(text, boolean)
  to authenticated;
grant execute on function public.community_my_points_activity(boolean)
  to authenticated;
grant execute on function public.admin_replace_competition_data(jsonb, jsonb)
  to authenticated;

-- ===== 018_admin_unlimited_friends.sql =====
-- Administrators can maintain friend lists without the member-level capacity cap.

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

  if not public.is_member_admin() then
    friend_cap := coalesce(viewer_level, 1) * 2 + 5;
    select count(*)
    into current_friend_count
    from public.community_friends as friendship
    where friendship.user_id = (select auth.uid());
    if current_friend_count >= friend_cap then
      raise exception 'Your friends list is full for your current level';
    end if;
  end if;

  insert into public.community_friends (
    user_id, friend_user_id, friend_player_key
  )
  values ((select auth.uid()), target_user_id, $1)
  on conflict (user_id, friend_player_key) do nothing;
end;
$$;

revoke all on function public.community_add_friend(text)
  from public, anon, authenticated;
grant execute on function public.community_add_friend(text)
  to authenticated;

-- ===== 019_fix_guardian_request_email_types.sql =====
-- Cast auth email values to text to match the guardian request RPC return type.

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
  join auth.users as account
    on account.id = request.guardian_user_id
  left join public.member_profiles as profile
    on profile.user_id = request.guardian_user_id
  where request.status = 'pending'
  order by request.created_at;
end;
$$;

revoke all on function public.admin_list_guardian_link_requests()
  from public, anon, authenticated;
grant execute on function public.admin_list_guardian_link_requests()
  to authenticated;

-- ===== 020_positive_progress_events.sql =====
-- Record and show only positive progress: points gained, ranks climbed, and levels gained.

drop function public.community_player_activity(text, boolean);
create function public.community_player_activity(
  target_player_key text,
  include_all_history boolean default false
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
  changed_competitions jsonb,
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
  with activity_progress as (
    select
      activity.*,
      coalesce(activity.previous_rank,
        case when activity.activity_type = 'rank_change' then activity.previous_value end) as progress_previous_rank,
      coalesce(activity.new_rank,
        case when activity.activity_type = 'rank_change' then activity.new_value end) as progress_new_rank,
      coalesce(activity.previous_level,
        case when activity.activity_type = 'level_up' then activity.previous_value end) as progress_previous_level,
      coalesce(activity.new_level,
        case when activity.activity_type = 'level_up' then activity.new_value end) as progress_new_level
    from public.stats_activity as activity
    where activity.player_key = $1
  )
  select
    activity.activity_id,
    activity.activity_type,
    case when activity.points_gained > 0 then activity.points_gained end,
    activity.previous_points,
    activity.new_points,
    activity.progress_previous_rank,
    activity.progress_new_rank,
    activity.progress_previous_level,
    activity.progress_new_level,
    coalesce(
      (
        select jsonb_agg(event.value order by event.ordinality)
        from jsonb_array_elements(activity.changed_competitions)
          with ordinality as event(value, ordinality)
        where coalesce((event.value ->> 'points_gained')::numeric, 0) > 0
      ),
      '[]'::jsonb
    ),
    activity.created_at
  from activity_progress as activity
  where coalesce(activity.points_gained, 0) > 0
     or (
       activity.progress_previous_rank is not null
       and activity.progress_new_rank is not null
       and activity.progress_new_rank < activity.progress_previous_rank
     )
     or (
       activity.progress_previous_level is not null
       and activity.progress_new_level > activity.progress_previous_level
     )
     or exists (
       select 1
       from jsonb_array_elements(activity.changed_competitions) as event(value)
       where coalesce((event.value ->> 'points_gained')::numeric, 0) > 0
     )
  order by activity.created_at desc, activity.activity_id desc
  limit case when include_all_history then null else 5 end;
end;
$$;

drop function public.community_my_points_activity(boolean);
create function public.community_my_points_activity(
  include_all_history boolean default false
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
  changed_competitions jsonb,
  created_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  with activity_progress as (
    select
      activity.*,
      coalesce(activity.previous_rank,
        case when activity.activity_type = 'rank_change' then activity.previous_value end) as progress_previous_rank,
      coalesce(activity.new_rank,
        case when activity.activity_type = 'rank_change' then activity.new_value end) as progress_new_rank,
      coalesce(activity.previous_level,
        case when activity.activity_type = 'level_up' then activity.previous_value end) as progress_previous_level,
      coalesce(activity.new_level,
        case when activity.activity_type = 'level_up' then activity.new_value end) as progress_new_level
    from public.stats_activity as activity
    join public.member_profiles as profile
      on profile.player_key = activity.player_key
    where profile.user_id = (select auth.uid())
  )
  select
    activity.activity_id,
    activity.activity_type,
    case when activity.points_gained > 0 then activity.points_gained end,
    activity.previous_points,
    activity.new_points,
    activity.progress_previous_rank,
    activity.progress_new_rank,
    activity.progress_previous_level,
    activity.progress_new_level,
    coalesce(
      (
        select jsonb_agg(event.value order by event.ordinality)
        from jsonb_array_elements(activity.changed_competitions)
          with ordinality as event(value, ordinality)
        where coalesce((event.value ->> 'points_gained')::numeric, 0) > 0
      ),
      '[]'::jsonb
    ),
    activity.created_at
  from activity_progress as activity
  where coalesce(activity.points_gained, 0) > 0
     or (
       activity.progress_previous_rank is not null
       and activity.progress_new_rank is not null
       and activity.progress_new_rank < activity.progress_previous_rank
     )
     or (
       activity.progress_previous_level is not null
       and activity.progress_new_level > activity.progress_previous_level
     )
     or exists (
       select 1
       from jsonb_array_elements(activity.changed_competitions) as event(value)
       where coalesce((event.value ->> 'points_gained')::numeric, 0) > 0
     )
  order by activity.created_at desc, activity.activity_id desc
  limit case when include_all_history then null else 5 end;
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
  changed_competitions jsonb,
  created_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  with activity_progress as (
    select
      activity.*,
      coalesce(activity.previous_rank,
        case when activity.activity_type = 'rank_change' then activity.previous_value end) as progress_previous_rank,
      coalesce(activity.new_rank,
        case when activity.activity_type = 'rank_change' then activity.new_value end) as progress_new_rank,
      coalesce(activity.previous_level,
        case when activity.activity_type = 'level_up' then activity.previous_value end) as progress_previous_level,
      coalesce(activity.new_level,
        case when activity.activity_type = 'level_up' then activity.new_value end) as progress_new_level
    from public.stats_activity as activity
  )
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
    case when activity.points_gained > 0 then activity.points_gained end,
    activity.progress_previous_rank,
    activity.progress_new_rank,
    activity.progress_previous_level,
    activity.progress_new_level,
    coalesce(
      (
        select jsonb_agg(event.value order by event.ordinality)
        from jsonb_array_elements(activity.changed_competitions)
          with ordinality as event(value, ordinality)
        where coalesce((event.value ->> 'points_gained')::numeric, 0) > 0
      ),
      '[]'::jsonb
    ),
    activity.created_at
  from activity_progress as activity
  left join public.member_profiles as member
    on member.player_key = activity.player_key
  where (select auth.uid()) is not null
    and (
      coalesce(activity.points_gained, 0) > 0
      or (
        activity.progress_previous_rank is not null
        and activity.progress_new_rank is not null
        and activity.progress_new_rank < activity.progress_previous_rank
      )
      or (
        activity.progress_previous_level is not null
        and activity.progress_new_level > activity.progress_previous_level
      )
      or exists (
        select 1
        from jsonb_array_elements(activity.changed_competitions) as event(value)
        where coalesce((event.value ->> 'points_gained')::numeric, 0) > 0
      )
    )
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

  create temporary table previous_competition_totals
  on commit drop
  as
  select player_key, competition, sum(points) as total_points
  from public.competition_stats
  group by player_key, competition;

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

  create temporary table current_competition_totals
  on commit drop
  as
  select player_key, competition, sum(points) as total_points
  from public.competition_stats
  group by player_key, competition;

  with competition_changes as (
    select
      coalesce(previous.player_key, current.player_key) as player_key,
      coalesce(previous.competition, current.competition) as competition,
      coalesce(previous.total_points, 0) as previous_points,
      coalesce(current.total_points, 0) as new_points
    from pg_temp.previous_competition_totals as previous
    full join pg_temp.current_competition_totals as current
      on current.player_key = previous.player_key
      and current.competition = previous.competition
    where coalesce(current.total_points, 0) > coalesce(previous.total_points, 0)
  ),
  event_changes as (
    select
      changes.player_key,
      jsonb_agg(
        jsonb_build_object(
          'competition', changes.competition,
          'previous_points', changes.previous_points,
          'new_points', changes.new_points,
          'points_gained', changes.new_points - changes.previous_points
        )
        order by changes.competition
      ) as changed_competitions
    from competition_changes as changes
    group by changes.player_key
  )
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
    new_level,
    changed_competitions
  )
  select
    previous.player_key,
    'stats_update',
    coalesce(previous.rank, 0),
    coalesce(current.rank, 0),
    previous.total_points,
    current.total_points,
    case
      when current.total_points > previous.total_points
        then current.total_points - previous.total_points
      else null
    end,
    previous.rank,
    current.rank,
    previous.level,
    current.level,
    coalesce(events.changed_competitions, '[]'::jsonb)
  from pg_temp.previous_player_summaries as previous
  join public.player_summaries as current
    on current.player_key = previous.player_key
  left join event_changes as events
    on events.player_key = previous.player_key
  where current.total_points > previous.total_points
     or (
       previous.rank is not null
       and current.rank is not null
       and current.rank < previous.rank
     )
     or current.level > previous.level
     or events.player_key is not null;
end;
$$;

revoke all on function public.community_player_activity(text, boolean)
  from public, anon, authenticated;
revoke all on function public.community_my_points_activity(boolean)
  from public, anon, authenticated;
revoke all on function public.community_recent_stats_activity(integer)
  from public, anon, authenticated;
revoke all on function public.admin_replace_competition_data(jsonb, jsonb)
  from public, anon;
grant execute on function public.community_player_activity(text, boolean)
  to authenticated;
grant execute on function public.community_my_points_activity(boolean)
  to authenticated;
grant execute on function public.community_recent_stats_activity(integer)
  to authenticated;
grant execute on function public.admin_replace_competition_data(jsonb, jsonb)
  to authenticated;

-- ===== 021_stats_activity_pagination.sql =====
-- Page through the complete positive progress history from the Stats overview.

drop function public.community_recent_stats_activity(integer);
create function public.community_recent_stats_activity(
  limit_count integer default 101,
  offset_count integer default 0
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
  changed_competitions jsonb,
  created_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  with activity_progress as (
    select
      activity.*,
      coalesce(activity.previous_rank,
        case when activity.activity_type = 'rank_change' then activity.previous_value end) as progress_previous_rank,
      coalesce(activity.new_rank,
        case when activity.activity_type = 'rank_change' then activity.new_value end) as progress_new_rank,
      coalesce(activity.previous_level,
        case when activity.activity_type = 'level_up' then activity.previous_value end) as progress_previous_level,
      coalesce(activity.new_level,
        case when activity.activity_type = 'level_up' then activity.new_value end) as progress_new_level
    from public.stats_activity as activity
  )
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
    case when activity.points_gained > 0 then activity.points_gained end,
    activity.progress_previous_rank,
    activity.progress_new_rank,
    activity.progress_previous_level,
    activity.progress_new_level,
    coalesce(
      (
        select jsonb_agg(event.value order by event.ordinality)
        from jsonb_array_elements(activity.changed_competitions)
          with ordinality as event(value, ordinality)
        where coalesce((event.value ->> 'points_gained')::numeric, 0) > 0
      ),
      '[]'::jsonb
    ),
    activity.created_at
  from activity_progress as activity
  left join public.member_profiles as member
    on member.player_key = activity.player_key
  where (select auth.uid()) is not null
    and (
      coalesce(activity.points_gained, 0) > 0
      or (
        activity.progress_previous_rank is not null
        and activity.progress_new_rank is not null
        and activity.progress_new_rank < activity.progress_previous_rank
      )
      or (
        activity.progress_previous_level is not null
        and activity.progress_new_level > activity.progress_previous_level
      )
      or exists (
        select 1
        from jsonb_array_elements(activity.changed_competitions) as event(value)
        where coalesce((event.value ->> 'points_gained')::numeric, 0) > 0
      )
    )
  order by activity.created_at desc, activity.activity_id desc
  limit greatest(1, least(coalesce(limit_count, 101), 101))
  offset greatest(0, coalesce(offset_count, 0));
$$;

revoke all on function public.community_recent_stats_activity(integer, integer)
  from public, anon, authenticated;
grant execute on function public.community_recent_stats_activity(integer, integer)
  to authenticated;

-- ===== 022_leaderboard_recent_points.sql =====
-- Add rolling 7-day and 30-day positive point totals to the member leaderboard.

create or replace function public.community_leaderboard_recent_points()
returns table (
  rank integer,
  player_name text,
  level integer,
  total_points numeric,
  player_key text,
  points_last_week numeric,
  points_last_month numeric
)
language sql
stable
security definer
set search_path = ''
as $$
  with recent_gains as (
    select
      activity.player_key,
      sum(activity.points_gained) filter (
        where activity.created_at >= now() - interval '7 days'
      ) as points_last_week,
      sum(activity.points_gained) as points_last_month
    from public.stats_activity as activity
    where activity.points_gained > 0
      and activity.created_at >= now() - interval '30 days'
    group by activity.player_key
  )
  select
    summary.rank,
    case
      when coalesce(member.share_competition_stats, true) then coalesce(
        (
          select min(stats.player_name)
          from public.competition_stats as stats
          where stats.player_key = summary.player_key
        ),
        member.display_name,
        'Community player'
      )
      else 'Anonymous player'
    end,
    summary.level,
    summary.total_points,
    case
      when coalesce(member.share_competition_stats, true)
        then summary.player_key
      else null
    end,
    coalesce(gains.points_last_week, 0),
    coalesce(gains.points_last_month, 0)
  from public.player_summaries as summary
  left join public.member_profiles as member
    on member.player_key = summary.player_key
  left join recent_gains as gains
    on gains.player_key = summary.player_key
  where (select auth.uid()) is not null;
$$;

revoke all on function public.community_leaderboard_recent_points()
  from public, anon, authenticated;
grant execute on function public.community_leaderboard_recent_points()
  to authenticated;

-- ===== 023_public_guestbook.sql =====
-- Public guest book with immediate display and administrator deletion.

create table if not exists public.community_guestbook_entries (
  entry_id bigint generated always as identity primary key,
  author_name text not null
    check (char_length(btrim(author_name)) between 1 and 60),
  message text not null
    check (char_length(btrim(message)) between 1 and 500),
  author_user_id uuid references auth.users (id) on delete set null,
  created_at timestamptz not null default now()
);

create index if not exists community_guestbook_entries_recent_idx
  on public.community_guestbook_entries (created_at desc, entry_id desc);

alter table public.community_guestbook_entries enable row level security;
revoke all on public.community_guestbook_entries from public, anon, authenticated;

create or replace function public.community_guestbook_list(
  limit_count integer default 50
)
returns table (
  entry_id bigint,
  author_name text,
  message text,
  created_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    entry.entry_id,
    entry.author_name,
    entry.message,
    entry.created_at
  from public.community_guestbook_entries as entry
  order by entry.created_at desc, entry.entry_id desc
  limit greatest(1, least(coalesce(limit_count, 50), 100));
$$;

create or replace function public.community_guestbook_sign(
  guest_name text,
  message_text text
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  signed_in_user_id uuid := (select auth.uid());
  resolved_author_name text;
  new_entry_id bigint;
begin
  if char_length(btrim(coalesce(message_text, ''))) not between 1 and 500 then
    raise exception 'Message must be between 1 and 500 characters';
  end if;

  if signed_in_user_id is null then
    resolved_author_name := btrim(coalesce(guest_name, ''));
    if char_length(resolved_author_name) not between 1 and 60 then
      raise exception 'Name must be between 1 and 60 characters';
    end if;
  else
    select coalesce(
      nullif(btrim(profile.display_name), ''),
      nullif(split_part(account.email, '@', 1), ''),
      'Member'
    )
    into resolved_author_name
    from auth.users as account
    left join public.member_profiles as profile
      on profile.user_id = account.id
    where account.id = signed_in_user_id;

    if resolved_author_name is null then
      resolved_author_name := 'Member';
    end if;
  end if;

  insert into public.community_guestbook_entries (
    author_name,
    message,
    author_user_id
  )
  values (
    resolved_author_name,
    btrim(message_text),
    signed_in_user_id
  )
  returning entry_id into new_entry_id;

  return new_entry_id;
end;
$$;

create or replace function public.community_admin_delete_guestbook_entry(
  target_entry_id bigint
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

  delete from public.community_guestbook_entries
  where entry_id = target_entry_id;

  if not found then
    raise exception 'Guest book message not found';
  end if;
end;
$$;

revoke all on function public.community_guestbook_list(integer)
  from public, anon, authenticated;
revoke all on function public.community_guestbook_sign(text, text)
  from public, anon, authenticated;
revoke all on function public.community_admin_delete_guestbook_entry(bigint)
  from public, anon, authenticated;

grant execute on function public.community_guestbook_list(integer)
  to anon, authenticated;
grant execute on function public.community_guestbook_sign(text, text)
  to anon, authenticated;
grant execute on function public.community_admin_delete_guestbook_entry(bigint)
  to authenticated;

-- ===== 024_detailed_player_feed.sql =====
-- Keep season-level competition gains and positive placing changes in the player feed.

drop function public.community_player_activity(text, boolean);
create function public.community_player_activity(
  target_player_key text,
  include_all_history boolean default false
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
  changed_competitions jsonb,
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
  with activity_progress as (
    select
      activity.*,
      coalesce(activity.previous_rank,
        case when activity.activity_type = 'rank_change' then activity.previous_value end) as progress_previous_rank,
      coalesce(activity.new_rank,
        case when activity.activity_type = 'rank_change' then activity.new_value end) as progress_new_rank,
      coalesce(activity.previous_level,
        case when activity.activity_type = 'level_up' then activity.previous_value end) as progress_previous_level,
      coalesce(activity.new_level,
        case when activity.activity_type = 'level_up' then activity.new_value end) as progress_new_level
    from public.stats_activity as activity
    where activity.player_key = $1
  )
  select
    activity.activity_id,
    activity.activity_type,
    case when activity.points_gained > 0 then activity.points_gained end,
    activity.previous_points,
    activity.new_points,
    activity.progress_previous_rank,
    activity.progress_new_rank,
    activity.progress_previous_level,
    activity.progress_new_level,
    coalesce(
      (
        select jsonb_agg(event.value order by event.ordinality)
        from jsonb_array_elements(activity.changed_competitions)
          with ordinality as event(value, ordinality)
        where coalesce((event.value ->> 'points_gained')::numeric, 0) > 0
          or (
            (event.value ->> 'previous_rank') ~ '^[0-9]+$'
            and (event.value ->> 'new_rank') ~ '^[0-9]+$'
            and (event.value ->> 'new_rank')::integer < (event.value ->> 'previous_rank')::integer
          )
      ),
      '[]'::jsonb
    ),
    activity.created_at
  from activity_progress as activity
  where coalesce(activity.points_gained, 0) > 0
     or (
       activity.progress_previous_rank is not null
       and activity.progress_new_rank is not null
       and activity.progress_new_rank < activity.progress_previous_rank
     )
     or (
       activity.progress_previous_level is not null
       and activity.progress_new_level > activity.progress_previous_level
     )
     or exists (
       select 1
       from jsonb_array_elements(activity.changed_competitions) as event(value)
       where coalesce((event.value ->> 'points_gained')::numeric, 0) > 0
          or (
            (event.value ->> 'previous_rank') ~ '^[0-9]+$'
            and (event.value ->> 'new_rank') ~ '^[0-9]+$'
            and (event.value ->> 'new_rank')::integer < (event.value ->> 'previous_rank')::integer
          )
     )
  order by activity.created_at desc, activity.activity_id desc
  limit case when include_all_history then null else 5 end;
end;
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

  create temporary table previous_competition_seasons
  on commit drop
  as
  select
    player_key,
    competition,
    season,
    coalesce(
      sum(
        case
          when competition in ('boxleagues', 'sltc')
            and details ->> 'points' ~ '^-?[0-9]+(\.[0-9]+)?$'
            then (details ->> 'points')::numeric
          when details ->> 'score' ~ '^-?[0-9]+(\.[0-9]+)?$'
            then (details ->> 'score')::numeric
          else 0
        end
      ),
      0
    ) as total_points,
    min(
      case
        when details ->> 'place' ~ '^[0-9]+$'
          then (details ->> 'place')::integer
      end
    ) as season_rank
  from public.competition_stats
  group by player_key, competition, season;

  delete from public.competition_stats where id is not null;
  delete from public.player_summaries where player_key is not null;

  insert into public.competition_stats (
    player_key, player_name, competition, season, points, details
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
    player_key, level, total_points, rank
  )
  select imported.player_key, imported.level, imported.total_points, imported.rank
  from jsonb_to_recordset(summary_rows) as imported(
    player_key text,
    level integer,
    total_points numeric,
    rank integer
  );

  create temporary table current_competition_seasons
  on commit drop
  as
  select
    player_key,
    competition,
    season,
    coalesce(
      sum(
        case
          when competition in ('boxleagues', 'sltc')
            and details ->> 'points' ~ '^-?[0-9]+(\.[0-9]+)?$'
            then (details ->> 'points')::numeric
          when details ->> 'score' ~ '^-?[0-9]+(\.[0-9]+)?$'
            then (details ->> 'score')::numeric
          else 0
        end
      ),
      0
    ) as total_points,
    min(
      case
        when details ->> 'place' ~ '^[0-9]+$'
          then (details ->> 'place')::integer
      end
    ) as season_rank
  from public.competition_stats
  group by player_key, competition, season;

  with competition_changes as (
    select
      coalesce(previous.player_key, current.player_key) as player_key,
      coalesce(previous.competition, current.competition) as competition,
      coalesce(previous.season, current.season) as season,
      coalesce(previous.total_points, 0) as previous_points,
      coalesce(current.total_points, 0) as new_points,
      previous.season_rank as previous_rank,
      current.season_rank as new_rank
    from pg_temp.previous_competition_seasons as previous
    full join pg_temp.current_competition_seasons as current
      on current.player_key = previous.player_key
      and current.competition = previous.competition
      and current.season = previous.season
    where coalesce(current.total_points, 0) > coalesce(previous.total_points, 0)
       or (
         previous.season_rank is not null
         and current.season_rank is not null
         and current.season_rank < previous.season_rank
       )
  ),
  event_changes as (
    select
      changes.player_key,
      jsonb_agg(
        jsonb_build_object(
          'competition', changes.competition,
          'season', changes.season,
          'previous_points', changes.previous_points,
          'new_points', changes.new_points,
          'points_gained', greatest(changes.new_points - changes.previous_points, 0),
          'competition_points_gained', greatest(changes.new_points - changes.previous_points, 0),
          'previous_rank', changes.previous_rank,
          'new_rank', changes.new_rank
        )
        order by changes.competition, changes.season
      ) as changed_competitions
    from competition_changes as changes
    group by changes.player_key
  )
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
    new_level,
    changed_competitions
  )
  select
    previous.player_key,
    'stats_update',
    coalesce(previous.rank, 0),
    coalesce(current.rank, 0),
    previous.total_points,
    current.total_points,
    case
      when current.total_points > previous.total_points
        then current.total_points - previous.total_points
      else null
    end,
    previous.rank,
    current.rank,
    previous.level,
    current.level,
    coalesce(events.changed_competitions, '[]'::jsonb)
  from pg_temp.previous_player_summaries as previous
  join public.player_summaries as current
    on current.player_key = previous.player_key
  left join event_changes as events
    on events.player_key = previous.player_key
  where current.total_points > previous.total_points
     or (
       previous.rank is not null
       and current.rank is not null
       and current.rank < previous.rank
     )
     or current.level > previous.level
     or events.player_key is not null;
end;
$$;

revoke all on function public.community_player_activity(text, boolean)
  from public, anon, authenticated;
grant execute on function public.community_player_activity(text, boolean)
  to authenticated;

revoke all on function public.admin_replace_competition_data(jsonb, jsonb)
  from public, anon;
grant execute on function public.admin_replace_competition_data(jsonb, jsonb)
  to authenticated;

-- ===== 025_all_leaderboard_rank_changes.sql =====
-- Record every player's overall leaderboard rank movement on each import,
-- including players whose rank falls when someone else gains points.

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

  create temporary table previous_competition_seasons
  on commit drop
  as
  select
    player_key,
    competition,
    season,
    coalesce(
      sum(
        case
          when competition in ('boxleagues', 'sltc')
            and details ->> 'points' ~ '^-?[0-9]+(\.[0-9]+)?$'
            then (details ->> 'points')::numeric
          when details ->> 'score' ~ '^-?[0-9]+(\.[0-9]+)?$'
            then (details ->> 'score')::numeric
          else 0
        end
      ),
      0
    ) as total_points,
    min(
      case
        when details ->> 'place' ~ '^[0-9]+$'
          then (details ->> 'place')::integer
      end
    ) as season_rank
  from public.competition_stats
  group by player_key, competition, season;

  delete from public.competition_stats where id is not null;
  delete from public.player_summaries where player_key is not null;

  insert into public.competition_stats (
    player_key, player_name, competition, season, points, details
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
    player_key, level, total_points, rank
  )
  select imported.player_key, imported.level, imported.total_points, imported.rank
  from jsonb_to_recordset(summary_rows) as imported(
    player_key text,
    level integer,
    total_points numeric,
    rank integer
  );

  create temporary table current_competition_seasons
  on commit drop
  as
  select
    player_key,
    competition,
    season,
    coalesce(
      sum(
        case
          when competition in ('boxleagues', 'sltc')
            and details ->> 'points' ~ '^-?[0-9]+(\.[0-9]+)?$'
            then (details ->> 'points')::numeric
          when details ->> 'score' ~ '^-?[0-9]+(\.[0-9]+)?$'
            then (details ->> 'score')::numeric
          else 0
        end
      ),
      0
    ) as total_points,
    min(
      case
        when details ->> 'place' ~ '^[0-9]+$'
          then (details ->> 'place')::integer
      end
    ) as season_rank
  from public.competition_stats
  group by player_key, competition, season;

  with competition_changes as (
    select
      coalesce(previous.player_key, current.player_key) as player_key,
      coalesce(previous.competition, current.competition) as competition,
      coalesce(previous.season, current.season) as season,
      coalesce(previous.total_points, 0) as previous_points,
      coalesce(current.total_points, 0) as new_points,
      previous.season_rank as previous_rank,
      current.season_rank as new_rank
    from pg_temp.previous_competition_seasons as previous
    full join pg_temp.current_competition_seasons as current
      on current.player_key = previous.player_key
      and current.competition = previous.competition
      and current.season = previous.season
    where coalesce(current.total_points, 0) > coalesce(previous.total_points, 0)
       or (
         previous.season_rank is not null
         and current.season_rank is not null
         and current.season_rank < previous.season_rank
       )
  ),
  event_changes as (
    select
      changes.player_key,
      jsonb_agg(
        jsonb_build_object(
          'competition', changes.competition,
          'season', changes.season,
          'previous_points', changes.previous_points,
          'new_points', changes.new_points,
          'points_gained', greatest(changes.new_points - changes.previous_points, 0),
          'competition_points_gained', greatest(changes.new_points - changes.previous_points, 0),
          'previous_rank', changes.previous_rank,
          'new_rank', changes.new_rank
        )
        order by changes.competition, changes.season
      ) as changed_competitions
    from competition_changes as changes
    group by changes.player_key
  )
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
    new_level,
    changed_competitions
  )
  select
    previous.player_key,
    'stats_update',
    coalesce(previous.rank, 0),
    coalesce(current.rank, 0),
    previous.total_points,
    current.total_points,
    case
      when current.total_points > previous.total_points
        then current.total_points - previous.total_points
      else null
    end,
    previous.rank,
    current.rank,
    previous.level,
    current.level,
    coalesce(events.changed_competitions, '[]'::jsonb)
  from pg_temp.previous_player_summaries as previous
  join public.player_summaries as current
    on current.player_key = previous.player_key
  left join event_changes as events
    on events.player_key = previous.player_key
  where current.total_points > previous.total_points
     or (
       previous.rank is not null
       and current.rank is not null
       and current.rank < previous.rank
     )
     or current.level > previous.level
     or events.player_key is not null;
end;
$$;

create or replace function public.community_recent_stats_activity(
  limit_count integer default 101,
  offset_count integer default 0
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
  changed_competitions jsonb,
  created_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  with activity_progress as (
    select
      activity.*,
      coalesce(activity.previous_rank,
        case when activity.activity_type = 'rank_change' then activity.previous_value end) as progress_previous_rank,
      coalesce(activity.new_rank,
        case when activity.activity_type = 'rank_change' then activity.new_value end) as progress_new_rank,
      coalesce(activity.previous_level,
        case when activity.activity_type = 'level_up' then activity.previous_value end) as progress_previous_level,
      coalesce(activity.new_level,
        case when activity.activity_type = 'level_up' then activity.new_value end) as progress_new_level
    from public.stats_activity as activity
  )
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
    case when activity.points_gained > 0 then activity.points_gained end,
    activity.progress_previous_rank,
    activity.progress_new_rank,
    activity.progress_previous_level,
    activity.progress_new_level,
    coalesce(
      (
        select jsonb_agg(event.value order by event.ordinality)
        from jsonb_array_elements(activity.changed_competitions)
          with ordinality as event(value, ordinality)
        where coalesce((event.value ->> 'points_gained')::numeric, 0) > 0
      ),
      '[]'::jsonb
    ),
    activity.created_at
  from activity_progress as activity
  left join public.member_profiles as member
    on member.player_key = activity.player_key
  where (select auth.uid()) is not null
    and (
      coalesce(activity.points_gained, 0) > 0
      or (
        activity.progress_previous_rank is not null
        and activity.progress_new_rank is not null
        and activity.progress_new_rank < activity.progress_previous_rank
      )
      or (
        activity.progress_previous_level is not null
        and activity.progress_new_level > activity.progress_previous_level
      )
      or exists (
        select 1
        from jsonb_array_elements(activity.changed_competitions) as event(value)
        where coalesce((event.value ->> 'points_gained')::numeric, 0) > 0
      )
    )
  order by activity.created_at desc, activity.activity_id desc
  limit greatest(1, least(coalesce(limit_count, 101), 101))
  offset greatest(0, coalesce(offset_count, 0));
$$;

revoke all on function public.community_recent_stats_activity(integer, integer)
  from public, anon, authenticated;
grant execute on function public.community_recent_stats_activity(integer, integer)
  to authenticated;

revoke all on function public.admin_replace_competition_data(jsonb, jsonb)
  from public, anon;
grant execute on function public.admin_replace_competition_data(jsonb, jsonb)
  to authenticated;

-- ===== 026_positive_rank_progress_only.sql =====
-- Keep overall stats activity focused on ranks a player climbed to earn.
-- This also corrects the functions if migration 025 was already applied.

do $$
declare
  function_definition text;
  corrected_definition text;
begin
  function_definition := pg_get_functiondef(
    'public.admin_replace_competition_data(jsonb, jsonb)'::regprocedure
  );
  corrected_definition := replace(
    function_definition,
    'current.rank <> previous.rank',
    'current.rank < previous.rank'
  );
  if corrected_definition <> function_definition then
    execute corrected_definition;
  end if;

  function_definition := pg_get_functiondef(
    'public.community_recent_stats_activity(integer, integer)'::regprocedure
  );
  corrected_definition := replace(
    function_definition,
    'activity.progress_new_rank <> activity.progress_previous_rank',
    'activity.progress_new_rank < activity.progress_previous_rank'
  );
  if corrected_definition <> function_definition then
    execute corrected_definition;
  end if;
end;
$$;

-- ===== 027_rank_climbs_require_earned_points.sql =====
-- Rank changes only count as progress when the player earned points.
-- This removes rank-only activity and filters previously recorded pass-downs.

do $$
declare
  function_definition text;
  corrected_definition text;
begin
  function_definition := pg_get_functiondef(
    'public.admin_replace_competition_data(jsonb, jsonb)'::regprocedure
  );
  if position('and current.rank < previous.rank' in function_definition) > 0 then
    corrected_definition := replace(
      function_definition,
      'and current.rank < previous.rank',
      'and false'
    );
  elsif position('and false' in function_definition) > 0 then
    corrected_definition := function_definition;
  else
    raise exception 'Could not find the rank-only import condition; no changes were applied';
  end if;
  if corrected_definition <> function_definition then
    execute corrected_definition;
  end if;

  function_definition := pg_get_functiondef(
    'public.community_recent_stats_activity(integer, integer)'::regprocedure
  );
  if position(
    'and activity.progress_new_rank < activity.progress_previous_rank'
    in function_definition
  ) > 0 then
    corrected_definition := replace(
      function_definition,
      'and activity.progress_new_rank < activity.progress_previous_rank',
      'and false'
    );
  elsif position('and false' in function_definition) > 0 then
    corrected_definition := function_definition;
  else
    raise exception 'Could not find the rank-only activity filter; no changes were applied';
  end if;
  if corrected_definition <> function_definition then
    execute corrected_definition;
  end if;
end;
$$;

-- ===== 028_member_incoming_friends.sql =====
-- List members who have added the signed-in member as a friend.

create or replace function public.community_list_incoming_friends()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'friend_user_id', profile.user_id,
        'player_key',
          case
            when coalesce(profile.share_competition_stats, true)
              then profile.player_key
            else null
          end,
        'linked_player', profile.player_key is not null,
        'profile_available',
          coalesce(profile.share_competition_stats, true)
          and profile.player_key is not null,
        'friend_name',
          case
            when coalesce(profile.share_competition_stats, true) then coalesce(
              (
                select min(stats.player_name)
                from public.competition_stats as stats
                where stats.player_key = profile.player_key
              ),
              profile.display_name,
              'Community member'
            )
            else coalesce(profile.display_name, 'Community member')
          end,
        'member_level', coalesce(summary.level, 1),
        'total_points',
          case
            when coalesce(profile.share_competition_stats, true)
              then coalesce(summary.total_points, 0)
            else null
          end,
        'member_rank',
          case
            when coalesce(profile.share_competition_stats, true)
              then summary.rank
            else null
          end,
        'approved_avatar_path', avatar.object_path
      )
      order by lower(
        case
          when coalesce(profile.share_competition_stats, true) then coalesce(
            (
              select min(stats.player_name)
              from public.competition_stats as stats
              where stats.player_key = profile.player_key
            ),
            profile.display_name,
            'Community member'
          )
          else coalesce(profile.display_name, 'Community member')
        end
      ), profile.user_id
    ),
    '[]'::jsonb
  )
  from public.community_friends as friendship
  join public.member_profiles as profile
    on profile.user_id = friendship.user_id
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
  where friendship.friend_user_id = (select auth.uid())
    and (select auth.uid()) is not null;
$$;

revoke all on function public.community_list_incoming_friends()
  from public, anon, authenticated;
grant execute on function public.community_list_incoming_friends()
  to authenticated;

-- ===== 029_community_points_and_competition_ranks.sql =====
-- Name the combined total Community Points and record competition rank gains.
-- The existing import function is retained behind a wrapper so its established
-- validation and permanent progress history remain unchanged.

alter function public.admin_replace_competition_data(jsonb, jsonb)
  rename to admin_replace_competition_data_before_029;

revoke all on function public.admin_replace_competition_data_before_029(jsonb, jsonb)
  from public, anon, authenticated;

create function public.admin_replace_competition_data(
  stat_rows jsonb,
  summary_rows jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  last_activity_id bigint;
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

  select coalesce(max(activity.activity_id), 0)
  into last_activity_id
  from public.stats_activity as activity;

  create temporary table community_points_previous_all_time_ranks
  on commit drop
  as
  select
    totals.player_key,
    totals.competition,
    (rank() over (
      partition by totals.competition
      order by totals.competition_points desc
    ))::integer as competition_rank
  from (
    select
      stats.player_key,
      stats.competition,
      coalesce(
        sum(
          case
            when stats.competition in ('boxleagues', 'sltc')
              and stats.details ->> 'points' ~ '^-?[0-9]+(\.[0-9]+)?$'
              then (stats.details ->> 'points')::numeric
            when stats.details ->> 'score' ~ '^-?[0-9]+(\.[0-9]+)?$'
              then (stats.details ->> 'score')::numeric
            else 0
          end
        ),
        0
      ) as competition_points
    from public.competition_stats as stats
    group by stats.player_key, stats.competition
  ) as totals;

  perform public.admin_replace_competition_data_before_029(
    stat_rows,
    summary_rows
  );

  create temporary table community_points_current_all_time_ranks
  on commit drop
  as
  select
    totals.player_key,
    totals.competition,
    (rank() over (
      partition by totals.competition
      order by totals.competition_points desc
    ))::integer as competition_rank
  from (
    select
      stats.player_key,
      stats.competition,
      coalesce(
        sum(
          case
            when stats.competition in ('boxleagues', 'sltc')
              and stats.details ->> 'points' ~ '^-?[0-9]+(\.[0-9]+)?$'
              then (stats.details ->> 'points')::numeric
            when stats.details ->> 'score' ~ '^-?[0-9]+(\.[0-9]+)?$'
              then (stats.details ->> 'score')::numeric
            else 0
          end
        ),
        0
      ) as competition_points
    from public.competition_stats as stats
    group by stats.player_key, stats.competition
  ) as totals;

  update public.stats_activity as activity
  set changed_competitions = (
    select coalesce(
      jsonb_agg(
        event.value || jsonb_build_object(
          'all_time_previous_rank', previous_rank.competition_rank,
          'all_time_new_rank', current_rank.competition_rank
        )
        order by event.ordinality
      ),
      '[]'::jsonb
    )
    from jsonb_array_elements(
      coalesce(activity.changed_competitions, '[]'::jsonb)
    ) with ordinality as event(value, ordinality)
    left join pg_temp.community_points_previous_all_time_ranks as previous_rank
      on previous_rank.player_key = activity.player_key
      and previous_rank.competition = event.value ->> 'competition'
    left join pg_temp.community_points_current_all_time_ranks as current_rank
      on current_rank.player_key = activity.player_key
      and current_rank.competition = event.value ->> 'competition'
  )
  where activity.activity_id > last_activity_id
    and jsonb_typeof(activity.changed_competitions) = 'array';
end;
$$;

revoke all on function public.admin_replace_competition_data(jsonb, jsonb)
  from public, anon;
grant execute on function public.admin_replace_competition_data(jsonb, jsonb)
  to authenticated;

-- ===== 030_score_based_competition_rankings.sql =====
-- Calculate tournament standings from competition-specific scores, not sheet places.
-- Community Points calculations continue to use the imported spreadsheet data unchanged.

create or replace function public.competition_ranking_score(
  competition_id text,
  result_details jsonb
)
returns numeric
language sql
immutable
set search_path = ''
as $$
  select case
    when competition_id in ('boxleagues', 'sltc')
      and result_details ->> 'points' ~ '^-?[0-9]+(\.[0-9]+)?$'
      then (result_details ->> 'points')::numeric
    when result_details ->> 'score' ~ '^-?[0-9]+(\.[0-9]+)?$'
      then (result_details ->> 'score')::numeric
    else 0
  end;
$$;

revoke all on function public.competition_ranking_score(text, jsonb)
  from public, anon, authenticated;
grant execute on function public.competition_ranking_score(text, jsonb)
  to authenticated;

create or replace view public.member_competition_stats
with (security_invoker = false)
as
with season_scores as (
  select
    stats.player_key,
    stats.competition,
    stats.season,
    sum(public.competition_ranking_score(stats.competition, stats.details)) as score
  from public.competition_stats as stats
  group by stats.player_key, stats.competition, stats.season
),
season_rankings as (
  select
    player_key,
    competition,
    season,
    rank() over (
      partition by competition, season
      order by score desc
    )::integer as season_rank
  from season_scores
),
all_time_scores as (
  select
    stats.player_key,
    stats.competition,
    sum(public.competition_ranking_score(stats.competition, stats.details)) as score
  from public.competition_stats as stats
  group by stats.player_key, stats.competition
),
all_time_rankings as (
  select
    player_key,
    competition,
    rank() over (
      partition by competition
      order by score desc
    )::integer as all_time_rank
  from all_time_scores
)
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
  end as player_key,
  season_rankings.season_rank,
  all_time_rankings.all_time_rank
from public.competition_stats as stats
left join public.member_profiles as member
  on member.player_key = stats.player_key
left join season_rankings
  on season_rankings.player_key = stats.player_key
  and season_rankings.competition = stats.competition
  and season_rankings.season = stats.season
left join all_time_rankings
  on all_time_rankings.player_key = stats.player_key
  and all_time_rankings.competition = stats.competition;

revoke all on public.member_competition_stats from public, anon;
grant select on public.member_competition_stats to authenticated;

create or replace view public.member_player_profiles
with (security_invoker = false)
as
with season_scores as (
  select
    stats.player_key,
    stats.competition,
    stats.season,
    sum(public.competition_ranking_score(stats.competition, stats.details)) as score
  from public.competition_stats as stats
  group by stats.player_key, stats.competition, stats.season
),
season_rankings as (
  select
    player_key,
    competition,
    season,
    rank() over (
      partition by competition, season
      order by score desc
    )::integer as season_rank
  from season_scores
),
all_time_scores as (
  select
    stats.player_key,
    stats.competition,
    sum(public.competition_ranking_score(stats.competition, stats.details)) as score
  from public.competition_stats as stats
  group by stats.player_key, stats.competition
),
all_time_rankings as (
  select
    player_key,
    competition,
    rank() over (
      partition by competition
      order by score desc
    )::integer as all_time_rank
  from all_time_scores
)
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
          'details', stats.details,
          'season_rank', season_rankings.season_rank,
          'all_time_rank', all_time_rankings.all_time_rank
        )
        order by stats.season desc
      )
      from public.competition_stats as stats
      left join season_rankings
        on season_rankings.player_key = stats.player_key
        and season_rankings.competition = stats.competition
        and season_rankings.season = stats.season
      left join all_time_rankings
        on all_time_rankings.player_key = stats.player_key
        and all_time_rankings.competition = stats.competition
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

drop function public.my_competition_neighborhoods();
create function public.my_competition_neighborhoods()
returns table (
  competition_id text,
  competition text,
  season text,
  rank_position bigint,
  place text,
  player_name text,
  points numeric,
  details jsonb,
  is_your_result boolean,
  all_time_rank bigint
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
  season_scores as (
    select
      stats.player_key,
      stats.competition,
      stats.season,
      sum(public.competition_ranking_score(stats.competition, stats.details)) as score
    from public.competition_stats as stats
    where stats.points is not null
    group by stats.player_key, stats.competition, stats.season
  ),
  season_rankings as (
    select
      player_key,
      competition,
      season,
      rank() over (
        partition by competition, season
        order by score desc
      ) as season_rank
    from season_scores
  ),
  all_time_scores as (
    select
      stats.player_key,
      stats.competition,
      sum(public.competition_ranking_score(stats.competition, stats.details)) as score
    from public.competition_stats as stats
    where stats.points is not null
    group by stats.player_key, stats.competition
  ),
  all_time_rankings as (
    select
      player_key,
      competition,
      rank() over (
        partition by competition
        order by score desc
      ) as all_time_rank
    from all_time_scores
  ),
  ranked_results as (
    select
      stats.id,
      stats.player_key,
      stats.competition,
      stats.season,
      stats.points,
      stats.details,
      season_rankings.season_rank as rank_position,
      all_time_rankings.all_time_rank,
      case
        when coalesce(member.share_competition_stats, true)
          then stats.player_name
        else 'Anonymous player'
      end as visible_player_name
    from public.competition_stats as stats
    join season_rankings
      on season_rankings.player_key = stats.player_key
      and season_rankings.competition = stats.competition
      and season_rankings.season = stats.season
    join all_time_rankings
      on all_time_rankings.player_key = stats.player_key
      and all_time_rankings.competition = stats.competition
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
    ranked_results.rank_position::text,
    ranked_results.visible_player_name,
    ranked_results.points,
    ranked_results.details,
    ranked_results.player_key = my_profile.player_key,
    ranked_results.all_time_rank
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
    ranked_results.rank_position,
    ranked_results.player_key;
$$;

revoke all on function public.my_competition_neighborhoods()
  from public, anon;
grant execute on function public.my_competition_neighborhoods()
  to authenticated;

-- Old event snapshots used sheet places as season ranks. They cannot be
-- reconstructed from the current tables, so stop presenting those values.
update public.stats_activity as activity
set changed_competitions = (
  select coalesce(
    jsonb_agg(
      event.value || jsonb_build_object(
        'previous_rank', null,
        'new_rank', null
      )
      order by event.ordinality
    ),
    '[]'::jsonb
  )
  from jsonb_array_elements(activity.changed_competitions)
    with ordinality as event(value, ordinality)
)
where jsonb_typeof(activity.changed_competitions) = 'array';

-- Wrap the existing importer to compare score-derived season and all-time ranks.
alter function public.admin_replace_competition_data(jsonb, jsonb)
  rename to admin_replace_competition_data_before_030;

revoke all on function public.admin_replace_competition_data_before_030(jsonb, jsonb)
  from public, anon, authenticated;

create function public.admin_replace_competition_data(
  stat_rows jsonb,
  summary_rows jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  last_activity_id bigint;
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

  select coalesce(max(activity.activity_id), 0)
  into last_activity_id
  from public.stats_activity as activity;

  create temporary table score_rankings_previous_season
  on commit drop
  as
  with scores as (
    select
      stats.player_key,
      stats.competition,
      stats.season,
      sum(public.competition_ranking_score(stats.competition, stats.details)) as score
    from public.competition_stats as stats
    group by stats.player_key, stats.competition, stats.season
  )
  select
    player_key,
    competition,
    season,
    rank() over (
      partition by competition, season
      order by score desc
    )::integer as rank_position
  from scores;

  create temporary table score_rankings_previous_all_time
  on commit drop
  as
  with scores as (
    select
      stats.player_key,
      stats.competition,
      sum(public.competition_ranking_score(stats.competition, stats.details)) as score
    from public.competition_stats as stats
    group by stats.player_key, stats.competition
  )
  select
    player_key,
    competition,
    rank() over (
      partition by competition
      order by score desc
    )::integer as rank_position
  from scores;

  perform public.admin_replace_competition_data_before_030(
    stat_rows,
    summary_rows
  );

  create temporary table score_rankings_current_season
  on commit drop
  as
  with scores as (
    select
      stats.player_key,
      stats.competition,
      stats.season,
      sum(public.competition_ranking_score(stats.competition, stats.details)) as score
    from public.competition_stats as stats
    group by stats.player_key, stats.competition, stats.season
  )
  select
    player_key,
    competition,
    season,
    rank() over (
      partition by competition, season
      order by score desc
    )::integer as rank_position
  from scores;

  create temporary table score_rankings_current_all_time
  on commit drop
  as
  with scores as (
    select
      stats.player_key,
      stats.competition,
      sum(public.competition_ranking_score(stats.competition, stats.details)) as score
    from public.competition_stats as stats
    group by stats.player_key, stats.competition
  )
  select
    player_key,
    competition,
    rank() over (
      partition by competition
      order by score desc
    )::integer as rank_position
  from scores;

  update public.stats_activity as activity
  set changed_competitions = (
    select coalesce(
      jsonb_agg(
        event.value || jsonb_build_object(
          'previous_rank', previous_season.rank_position,
          'new_rank', current_season.rank_position,
          'all_time_previous_rank', previous_all_time.rank_position,
          'all_time_new_rank', current_all_time.rank_position
        )
        order by event.ordinality
      ),
      '[]'::jsonb
    )
    from jsonb_array_elements(
      coalesce(activity.changed_competitions, '[]'::jsonb)
    ) with ordinality as event(value, ordinality)
    left join pg_temp.score_rankings_previous_season as previous_season
      on previous_season.player_key = activity.player_key
      and previous_season.competition = event.value ->> 'competition'
      and previous_season.season = event.value ->> 'season'
    left join pg_temp.score_rankings_current_season as current_season
      on current_season.player_key = activity.player_key
      and current_season.competition = event.value ->> 'competition'
      and current_season.season = event.value ->> 'season'
    left join pg_temp.score_rankings_previous_all_time as previous_all_time
      on previous_all_time.player_key = activity.player_key
      and previous_all_time.competition = event.value ->> 'competition'
    left join pg_temp.score_rankings_current_all_time as current_all_time
      on current_all_time.player_key = activity.player_key
      and current_all_time.competition = event.value ->> 'competition'
    where coalesce((event.value ->> 'points_gained')::numeric, 0) > 0
  )
  where activity.activity_id > last_activity_id
    and jsonb_typeof(activity.changed_competitions) = 'array';
end;
$$;

revoke all on function public.admin_replace_competition_data(jsonb, jsonb)
  from public, anon;
grant execute on function public.admin_replace_competition_data(jsonb, jsonb)
  to authenticated;

-- ===== 031_team_match_stats.sql =====
-- Store the current season's LeagueMaster player totals separately from
-- spreadsheet-based competition results and Community Points.

create table public.team_match_stats (
  season text not null check (season ~ '^[0-9]{4}/[0-9]{2,4}$'),
  source_player_id text not null check (source_player_id ~ '^[0-9]+$'),
  player_key text not null,
  player_name text not null,
  matches_played integer not null check (matches_played >= 0),
  matches_won integer not null check (matches_won >= 0),
  games_won integer not null check (games_won >= 0),
  highest_team integer check (highest_team >= 1),
  refreshed_at timestamptz not null default now(),
  primary key (season, source_player_id),
  check (matches_won <= matches_played)
);

alter table public.team_match_stats enable row level security;
revoke all on public.team_match_stats from public, anon, authenticated;

create or replace view public.member_team_stats
with (security_invoker = false)
as
select
  stats.season,
  case
    when coalesce(member.share_competition_stats, true) then stats.player_name
    else 'Anonymous player'
  end as player_name,
  case
    when coalesce(member.share_competition_stats, true) then stats.player_key
    else null
  end as player_key,
  stats.matches_played,
  stats.matches_won,
  stats.games_won,
  stats.highest_team,
  stats.refreshed_at
from public.team_match_stats as stats
left join public.member_profiles as member
  on member.player_key = stats.player_key;

revoke all on public.member_team_stats from public, anon;
grant select on public.member_team_stats to authenticated;

create or replace function public.admin_replace_team_stats(
  target_season text,
  team_rows jsonb
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  saved_count integer;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;
  if target_season is null or target_season !~ '^[0-9]{4}/[0-9]{2,4}$' then
    raise exception 'Team stats season is invalid';
  end if;
  if jsonb_typeof(team_rows) is distinct from 'array'
    or jsonb_array_length(team_rows) < 1
    or jsonb_array_length(team_rows) > 5000 then
    raise exception 'Team stats must contain between 1 and 5000 players';
  end if;
  if exists (
    select 1
    from jsonb_to_recordset(team_rows) as imported(
      source_player_id text,
      player_key text,
      player_name text,
      matches_played integer,
      matches_won integer,
      games_won integer,
      highest_team integer
    )
    where imported.source_player_id is null
      or imported.source_player_id !~ '^[0-9]+$'
      or imported.player_key is null
      or imported.player_name is null
      or btrim(imported.player_name) = ''
      or imported.matches_played is null
      or imported.matches_played < 0
      or imported.matches_won is null
      or imported.matches_won < 0
      or imported.matches_won > imported.matches_played
      or imported.games_won is null
      or imported.games_won < 0
      or (imported.highest_team is not null and imported.highest_team < 1)
  ) then
    raise exception 'Team stats contain invalid player results';
  end if;
  if (
    select count(*) <> count(distinct imported.source_player_id)
    from jsonb_to_recordset(team_rows) as imported(source_player_id text)
  ) then
    raise exception 'Team stats contain duplicate player records';
  end if;

  delete from public.team_match_stats
  where season = target_season;

  insert into public.team_match_stats (
    season,
    source_player_id,
    player_key,
    player_name,
    matches_played,
    matches_won,
    games_won,
    highest_team
  )
  select
    target_season,
    imported.source_player_id,
    imported.player_key,
    imported.player_name,
    imported.matches_played,
    imported.matches_won,
    imported.games_won,
    imported.highest_team
  from jsonb_to_recordset(team_rows) as imported(
    source_player_id text,
    player_key text,
    player_name text,
    matches_played integer,
    matches_won integer,
    games_won integer,
    highest_team integer
  );

  get diagnostics saved_count = row_count;
  return saved_count;
end;
$$;

revoke all on function public.admin_replace_team_stats(text, jsonb)
  from public, anon, authenticated;
grant execute on function public.admin_replace_team_stats(text, jsonb)
  to authenticated;

-- ===== 032_team_player_match_details.sql =====
-- Keep individual LeagueMaster appearances separately from the Teams summary.

create table public.team_player_match_stats (
  season text not null,
  source_player_id text not null,
  fixture_id text not null check (fixture_id ~ '^[0-9]+$'),
  played_on date not null,
  opponent_name text not null check (btrim(opponent_name) <> ''),
  team_number integer not null check (team_number >= 1),
  team_name text not null check (btrim(team_name) <> ''),
  opponent_team_number integer check (opponent_team_number >= 1),
  opponent_team_name text not null check (btrim(opponent_team_name) <> ''),
  division_name text not null check (btrim(division_name) <> ''),
  division_number integer check (division_number >= 1),
  string_position integer not null check (string_position >= 1),
  result text check (result in ('Won', 'Lost', 'Draw')),
  games_won integer check (games_won >= 0),
  games_lost integer check (games_lost >= 0),
  refreshed_at timestamptz not null default now(),
  primary key (season, source_player_id, fixture_id),
  foreign key (season, source_player_id)
    references public.team_match_stats (season, source_player_id)
    on delete cascade
);

alter table public.team_player_match_stats enable row level security;
revoke all on public.team_player_match_stats from public, anon, authenticated;

create or replace view public.member_team_player_match_stats
with (security_invoker = false)
as
select
  match_stats.season,
  case
    when coalesce(member.share_competition_stats, true) then team_stats.player_name
    else 'Anonymous player'
  end as player_name,
  case
    when coalesce(member.share_competition_stats, true) then team_stats.player_key
    else null
  end as player_key,
  match_stats.fixture_id,
  match_stats.played_on,
  match_stats.opponent_name,
  match_stats.team_number,
  match_stats.team_name,
  match_stats.opponent_team_number,
  match_stats.opponent_team_name,
  match_stats.division_name,
  match_stats.division_number,
  match_stats.string_position,
  match_stats.result,
  match_stats.games_won,
  match_stats.games_lost,
  match_stats.refreshed_at
from public.team_player_match_stats as match_stats
join public.team_match_stats as team_stats
  on team_stats.season = match_stats.season
  and team_stats.source_player_id = match_stats.source_player_id
left join public.member_profiles as member
  on member.player_key = team_stats.player_key;

revoke all on public.member_team_player_match_stats from public, anon;
grant select on public.member_team_player_match_stats to authenticated;

drop function public.admin_replace_team_stats(text, jsonb);

create function public.admin_replace_team_stats(
  target_season text,
  team_rows jsonb,
  match_rows jsonb
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  saved_count integer;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;
  if target_season is null or target_season !~ '^[0-9]{4}/[0-9]{2,4}$' then
    raise exception 'Team stats season is invalid';
  end if;
  if jsonb_typeof(team_rows) is distinct from 'array' then
    raise exception 'Team stats must be supplied as an array';
  end if;
  if jsonb_array_length(team_rows) < 1 or jsonb_array_length(team_rows) > 5000 then
    raise exception 'Team stats must contain between 1 and 5000 players';
  end if;
  if jsonb_typeof(match_rows) is distinct from 'array' then
    raise exception 'Team match details must be supplied as an array';
  end if;
  if jsonb_array_length(match_rows) > 50000 then
    raise exception 'Team match details exceed the allowed limit';
  end if;
  if exists (
    select 1
    from jsonb_to_recordset(team_rows) as imported(
      source_player_id text,
      player_key text,
      player_name text,
      matches_played integer,
      matches_won integer,
      games_won integer,
      highest_team integer
    )
    where imported.source_player_id is null
      or imported.source_player_id !~ '^[0-9]+$'
      or imported.player_key is null
      or imported.player_name is null
      or btrim(imported.player_name) = ''
      or imported.matches_played is null
      or imported.matches_played < 0
      or imported.matches_won is null
      or imported.matches_won < 0
      or imported.matches_won > imported.matches_played
      or imported.games_won is null
      or imported.games_won < 0
      or (imported.highest_team is not null and imported.highest_team < 1)
  ) then
    raise exception 'Team stats contain invalid player results';
  end if;
  if (
    select count(*) <> count(distinct imported.source_player_id)
    from jsonb_to_recordset(team_rows) as imported(source_player_id text)
  ) then
    raise exception 'Team stats contain duplicate player records';
  end if;
  if exists (
    select 1
    from jsonb_to_recordset(match_rows) as imported(
      source_player_id text,
      fixture_id text,
      played_on text,
      opponent_name text,
      team_number integer,
      team_name text,
      opponent_team_number integer,
      opponent_team_name text,
      division_name text,
      division_number integer,
      string_position integer,
      result text,
      games_won integer,
      games_lost integer
    )
    where imported.source_player_id is null
      or imported.source_player_id !~ '^[0-9]+$'
      or imported.fixture_id is null
      or imported.fixture_id !~ '^[0-9]+$'
      or imported.played_on is null
      or imported.played_on !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
      or imported.opponent_name is null
      or btrim(imported.opponent_name) = ''
      or imported.team_number is null
      or imported.team_number < 1
      or imported.team_name is null
      or btrim(imported.team_name) = ''
      or (imported.opponent_team_number is not null and imported.opponent_team_number < 1)
      or imported.opponent_team_name is null
      or btrim(imported.opponent_team_name) = ''
      or imported.division_name is null
      or btrim(imported.division_name) = ''
      or (imported.division_number is not null and imported.division_number < 1)
      or imported.string_position is null
      or imported.string_position < 1
      or (imported.result is not null and imported.result not in ('Won', 'Lost', 'Draw'))
      or (imported.games_won is not null and imported.games_won < 0)
      or (imported.games_lost is not null and imported.games_lost < 0)
      or not exists (
        select 1
        from jsonb_to_recordset(team_rows) as team(source_player_id text)
        where team.source_player_id = imported.source_player_id
      )
  ) then
    raise exception 'Team match details contain invalid or unmatched player results';
  end if;
  if (
    select count(*) <> count(distinct (imported.source_player_id, imported.fixture_id))
    from jsonb_to_recordset(match_rows) as imported(
      source_player_id text,
      fixture_id text
    )
  ) then
    raise exception 'Team match details contain duplicate fixtures';
  end if;

  delete from public.team_match_stats
  where season = target_season;

  insert into public.team_match_stats (
    season,
    source_player_id,
    player_key,
    player_name,
    matches_played,
    matches_won,
    games_won,
    highest_team
  )
  select
    target_season,
    imported.source_player_id,
    imported.player_key,
    imported.player_name,
    imported.matches_played,
    imported.matches_won,
    imported.games_won,
    imported.highest_team
  from jsonb_to_recordset(team_rows) as imported(
    source_player_id text,
    player_key text,
    player_name text,
    matches_played integer,
    matches_won integer,
    games_won integer,
    highest_team integer
  );
  get diagnostics saved_count = row_count;

  insert into public.team_player_match_stats (
    season,
    source_player_id,
    fixture_id,
    played_on,
    opponent_name,
    team_number,
    team_name,
    opponent_team_number,
    opponent_team_name,
    division_name,
    division_number,
    string_position,
    result,
    games_won,
    games_lost
  )
  select
    target_season,
    imported.source_player_id,
    imported.fixture_id,
    imported.played_on::date,
    imported.opponent_name,
    imported.team_number,
    imported.team_name,
    imported.opponent_team_number,
    imported.opponent_team_name,
    imported.division_name,
    imported.division_number,
    imported.string_position,
    imported.result,
    imported.games_won,
    imported.games_lost
  from jsonb_to_recordset(match_rows) as imported(
    source_player_id text,
    fixture_id text,
    played_on text,
    opponent_name text,
    team_number integer,
    team_name text,
    opponent_team_number integer,
    opponent_team_name text,
    division_name text,
    division_number integer,
    string_position integer,
    result text,
    games_won integer,
    games_lost integer
  );

  return saved_count;
end;
$$;

revoke all on function public.admin_replace_team_stats(text, jsonb, jsonb)
  from public, anon, authenticated;
grant execute on function public.admin_replace_team_stats(text, jsonb, jsonb)
  to authenticated;
