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
