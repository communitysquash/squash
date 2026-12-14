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
