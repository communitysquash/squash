-- Team matches report through the Community Points change (migration 055).
--
-- A team import used to produce two reports for the same match: its own
-- "Team results updated" report, and then the Community Points report from the
-- points rebuild. Team matches now report only through the points change:
--
--   * a team activity no longer creates a progress message at all, and
--   * the Community Points message for a team competition carries the match
--     that caused the points, so the overview can say which match it was.
--
-- Existing messages are left alone; this only changes new activity.

create or replace function public.community_progress_sync_activity(
  target_activity_id bigint
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  activity record;
  previous_rank_value integer;
  new_rank_value integer;
  previous_level_value integer;
  new_level_value integer;
  event_value jsonb;
  event_index bigint;
  entry_points numeric;
  entry_previous_points numeric;
  entry_new_points numeric;
  competition_value text;
  season_value text;
  team_match_value jsonb;
  team_season_value text;
  inserted_count integer := 0;
  inserted_event boolean := false;
  activity_found boolean;
begin
  select *
  into activity
  from public.stats_activity
  where activity_id = target_activity_id;
  activity_found := found;

  delete from public.community_progress_messages
  where source_activity_id = target_activity_id;

  if not activity_found then
    return 0;
  end if;

  previous_rank_value := coalesce(
    activity.previous_rank,
    case when activity.activity_type = 'rank_change' then activity.previous_value end
  );
  new_rank_value := coalesce(
    activity.new_rank,
    case when activity.activity_type = 'rank_change' then activity.new_value end
  );
  previous_level_value := coalesce(
    activity.previous_level,
    case when activity.activity_type = 'level_up' then activity.previous_value end
  );
  new_level_value := coalesce(
    activity.new_level,
    case when activity.activity_type = 'level_up' then activity.new_value end
  );

  if jsonb_typeof(activity.changed_competitions) = 'array' then
    for event_value, event_index in
      select event.value, event.ordinality
      from jsonb_array_elements(activity.changed_competitions)
        with ordinality as event(value, ordinality)
    loop
      if jsonb_typeof(event_value) is distinct from 'object' then
        continue;
      end if;

      -- Team results have no report of their own; the points change reports
      -- the match instead.
      if jsonb_typeof(event_value -> 'team_matches') = 'array'
         and jsonb_array_length(event_value -> 'team_matches') > 0 then
        continue;
      end if;

      entry_points := case
        when (event_value ->> 'points_gained') ~ '^-?[0-9]+(\.[0-9]+)?$'
          then (event_value ->> 'points_gained')::numeric
      end;
      entry_previous_points := case
        when (event_value ->> 'previous_points') ~ '^-?[0-9]+(\.[0-9]+)?$'
          then (event_value ->> 'previous_points')::numeric
      end;
      entry_new_points := case
        when (event_value ->> 'new_points') ~ '^-?[0-9]+(\.[0-9]+)?$'
          then (event_value ->> 'new_points')::numeric
      end;

      if event_value ->> 'title_id' is not null
         or event_value ->> 'title' is not null then
        insert into public.community_progress_messages (
          source_activity_id,
          source_event_index,
          kind,
          player_key,
          competition,
          season,
          points_gained,
          previous_points,
          new_points,
          previous_rank,
          new_rank,
          previous_level,
          new_level,
          title_id,
          title,
          title_rank,
          title_points,
          created_at
        ) values (
          activity.activity_id,
          event_index::integer,
          'title',
          activity.player_key,
          event_value ->> 'competition',
          event_value ->> 'season',
          entry_points,
          entry_previous_points,
          entry_new_points,
          previous_rank_value,
          new_rank_value,
          previous_level_value,
          new_level_value,
          event_value ->> 'title_id',
          event_value ->> 'title',
          case
            when (event_value ->> 'rank') ~ '^-?[0-9]+$'
              then (event_value ->> 'rank')::integer
          end,
          entry_points,
          activity.created_at
        );
        inserted_count := inserted_count + 1;
        inserted_event := true;
      elsif entry_points is not null and entry_points > 0 then
        competition_value := event_value ->> 'competition';
        team_match_value := null;
        team_season_value := null;

        -- The points record does not name the match, so carry the newest
        -- match from the team result saved just before this points rebuild.
        -- The import saves its team activity first, then recalculates points.
        if competition_value in ('teams', 'ladies_teams', 'racketball_teams') then
          select
            match_value,
            team_event.value ->> 'season'
          into team_match_value, team_season_value
          from public.stats_activity as team_activity
          cross join lateral jsonb_array_elements(
            case
              when jsonb_typeof(team_activity.changed_competitions) = 'array'
                then team_activity.changed_competitions
              else '[]'::jsonb
            end
          ) as team_event(value)
          cross join lateral jsonb_array_elements(
            case
              when jsonb_typeof(team_event.value -> 'team_matches') = 'array'
                then team_event.value -> 'team_matches'
              else '[]'::jsonb
            end
          ) as match_table(match_value)
          where team_activity.player_key = activity.player_key
            and team_event.value ->> 'competition' = competition_value
            and team_activity.created_at
              between activity.created_at - interval '30 minutes'
              and activity.created_at
            and (match_table.match_value ->> 'played_on')
              ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
          order by
            (match_table.match_value ->> 'played_on')::date desc,
            team_activity.created_at desc,
            team_activity.activity_id desc
          limit 1;

          if team_match_value is not null then
            team_match_value := jsonb_build_array(
              team_match_value
                || jsonb_build_object('season', team_season_value)
            );
          end if;
        end if;

        season_value := coalesce(
          event_value ->> 'season',
          team_season_value
        );

        insert into public.community_progress_messages (
          source_activity_id,
          source_event_index,
          kind,
          player_key,
          competition,
          season,
          points_gained,
          previous_points,
          new_points,
          previous_rank,
          new_rank,
          previous_level,
          new_level,
          team_matches,
          created_at
        ) values (
          activity.activity_id,
          event_index::integer,
          'points',
          activity.player_key,
          competition_value,
          season_value,
          entry_points,
          entry_previous_points,
          entry_new_points,
          previous_rank_value,
          new_rank_value,
          previous_level_value,
          new_level_value,
          team_match_value,
          activity.created_at
        );
        inserted_count := inserted_count + 1;
        inserted_event := true;
      end if;
    end loop;
  end if;

  if previous_level_value is not null
     and new_level_value is not null
     and new_level_value > previous_level_value then
    insert into public.community_progress_messages (
      source_activity_id,
      source_event_index,
      kind,
      player_key,
      points_gained,
      previous_points,
      new_points,
      previous_rank,
      new_rank,
      previous_level,
      new_level,
      created_at
    ) values (
      activity.activity_id,
      -1,
      'level_up',
      activity.player_key,
      case
        when coalesce(activity.points_gained, 0) > 0 then activity.points_gained
      end,
      activity.previous_points,
      activity.new_points,
      previous_rank_value,
      new_rank_value,
      previous_level_value,
      new_level_value,
      activity.created_at
    );
    inserted_count := inserted_count + 1;
    inserted_event := true;
  end if;

  if not inserted_event and coalesce(activity.points_gained, 0) > 0 then
    insert into public.community_progress_messages (
      source_activity_id,
      source_event_index,
      kind,
      player_key,
      points_gained,
      previous_points,
      new_points,
      previous_rank,
      new_rank,
      previous_level,
      new_level,
      created_at
    ) values (
      activity.activity_id,
      -2,
      'points',
      activity.player_key,
      activity.points_gained,
      activity.previous_points,
      activity.new_points,
      previous_rank_value,
      new_rank_value,
      previous_level_value,
      new_level_value,
      activity.created_at
    );
    inserted_count := inserted_count + 1;
  end if;

  return inserted_count;
end;
$$;

revoke all on function public.community_progress_sync_activity(bigint)
  from public, anon, authenticated;

-- Stats overview: pass the match carried by the points message through to the
-- page, so a team points row can name the match. Old points messages have no
-- match and return null.
create or replace function public.community_stats_overview_activity(
  limit_count integer default 50,
  offset_count integer default 0
)
returns table (
  activity_id bigint,
  player_key text,
  player_name text,
  created_at timestamptz,
  points_gained numeric,
  previous_rank integer,
  new_rank integer,
  previous_level integer,
  new_level integer,
  events jsonb,
  total_count bigint
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required to view progress history';
  end if;

  return query
  with grouped_activities as (
    select
      message.source_activity_id,
      min(message.created_at) as created_at
    from public.community_progress_messages as message
    group by message.source_activity_id
    order by min(message.created_at) desc, message.source_activity_id desc
    limit greatest(1, least(coalesce(limit_count, 50), 201))
    offset greatest(0, coalesce(offset_count, 0))
  ),
  grouped as (
    select
      activity.source_activity_id,
      activity.created_at,
      public.community_resolve_player_key(min(message.player_key)) as resolved_player_key,
      coalesce(
        sum(
          case
            when message.kind in ('points', 'title')
             and coalesce(message.points_gained, 0) > 0
              then message.points_gained
          end
        ),
        0
      ) as gained_points,
      min(message.previous_rank) as previous_rank,
      min(message.new_rank) as new_rank,
      min(message.previous_level) as previous_level,
      max(message.new_level) as new_level,
      coalesce(
        jsonb_agg(
          case message.kind
            when 'team' then jsonb_build_object(
              'kind', 'team',
              'competition', message.competition,
              'season', message.season,
              'matches', message.team_matches
            )
            when 'title' then jsonb_build_object(
              'kind', 'title',
              'title_id', message.title_id,
              'title', message.title,
              'rank', message.title_rank,
              'points_gained', message.title_points
            )
            when 'points' then jsonb_build_object(
              'kind', 'points',
              'competition', message.competition,
              'season', message.season,
              'points_gained', message.points_gained,
              'previous_points', message.previous_points,
              'new_points', message.new_points,
              'matches', message.team_matches
            )
          end
          order by message.source_event_index, message.message_id
        ) filter (
          where message.kind in ('points', 'team', 'title')
            and not (message.kind = 'points' and message.source_event_index = -2)
        ),
        '[]'::jsonb
      ) as events
    from grouped_activities as activity
    join public.community_progress_messages as message
      on message.source_activity_id = activity.source_activity_id
    group by activity.source_activity_id, activity.created_at
  ),
  totals as (
    select count(*) as progress_count
    from (
      select source_activity_id
      from public.community_progress_messages
      group by source_activity_id
    ) as distinct_activities
  )
  select
    grouped.source_activity_id,
    case
      when coalesce(member.share_competition_stats, true)
        then grouped.resolved_player_key
    end,
    case
      when coalesce(member.share_competition_stats, true) then coalesce(
        (
          select min(stats.player_name)
          from public.competition_stats as stats
          where public.community_resolve_player_key(stats.player_key)
            = grouped.resolved_player_key
        ),
        member.display_name,
        'Community player'
      )
      else 'Anonymous player'
    end,
    grouped.created_at,
    case when grouped.gained_points > 0 then grouped.gained_points end,
    grouped.previous_rank,
    grouped.new_rank,
    grouped.previous_level,
    grouped.new_level,
    grouped.events,
    totals.progress_count
  from grouped
  cross join totals
  left join lateral (
    select profile.share_competition_stats, profile.display_name
    from public.member_profiles as profile
    where public.community_resolve_player_key(profile.player_key)
      = grouped.resolved_player_key
    order by profile.display_name nulls last
    limit 1
  ) as member on true
  order by grouped.created_at desc, grouped.source_activity_id desc;
end;
$$;

revoke all on function public.community_stats_overview_activity(integer, integer)
  from public, anon, authenticated;
grant execute on function public.community_stats_overview_activity(integer, integer)
  to authenticated;
