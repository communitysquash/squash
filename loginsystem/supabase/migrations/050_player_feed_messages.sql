-- Player Feed from the messages store (migration 050).
--
-- The live player profile feed previously read community_player_activity,
-- which returns old stats_activity rows -- including rank-only rows, which
-- the feed then showed as a generic "competition progress was updated".
--
-- This function returns the same columns in the same shape, but built only
-- from community_progress_messages (migration 048): points gained, team
-- results, title unlocks and level-ups. Rank changes on their own produce
-- no row, just as on the new Stats overview. The feed's own wording and
-- styling are unchanged; only its data source changes.
--
-- Row-level fields (points, ranks, levels, recorded time) are taken from
-- the source stats_activity row. The changed_competitions list is rebuilt
-- from that row's messages, preserving their original order and the values
-- stored when each message was created.

drop function if exists public.community_player_progress_activity(text, boolean);

create function public.community_player_progress_activity(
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
declare
  resolved_player_key text;
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required to view player activity';
  end if;

  resolved_player_key := public.community_resolve_player_key(target_player_key);

  if not exists (
    select 1
    from public.competition_stats as stats
    where public.community_resolve_player_key(stats.player_key)
      = resolved_player_key
  ) and not exists (
    select 1
    from public.team_match_stats as team
    where public.community_resolve_player_key(team.player_key)
      = resolved_player_key
  ) then
    raise exception 'Player profile not found';
  end if;

  if exists (
    select 1
    from public.member_profiles as profile
    where public.community_resolve_player_key(profile.player_key)
        = resolved_player_key
      and not profile.share_competition_stats
  ) then
    raise exception 'This player profile is not available';
  end if;

  return query
  with grouped_activities as (
    select
      message.source_activity_id,
      min(message.created_at) as created_at
    from public.community_progress_messages as message
    where public.community_resolve_player_key(message.player_key)
      = resolved_player_key
    group by message.source_activity_id
    order by min(message.created_at) desc, message.source_activity_id desc
    limit case when include_all_history then null else 5 end
  )
  select
    grouped.source_activity_id,
    'stats_update',
    case when activity.points_gained > 0 then activity.points_gained end,
    activity.previous_points,
    activity.new_points,
    coalesce(
      activity.previous_rank,
      case when activity.activity_type = 'rank_change' then activity.previous_value end
    ),
    coalesce(
      activity.new_rank,
      case when activity.activity_type = 'rank_change' then activity.new_value end
    ),
    coalesce(
      activity.previous_level,
      case when activity.activity_type = 'level_up' then activity.previous_value end
    ),
    coalesce(
      activity.new_level,
      case when activity.activity_type = 'level_up' then activity.new_value end
    ),
    coalesce(
      jsonb_agg(
        case message.kind
          when 'team' then jsonb_build_object(
            'competition', message.competition,
            'season', message.season,
            'team_matches', message.team_matches
          )
          when 'title' then jsonb_build_object(
            'competition', coalesce(message.competition, 'titles'),
            'title_id', message.title_id,
            'title', message.title,
            'rank', message.title_rank,
            'points_gained', message.title_points
          )
          when 'points' then jsonb_build_object(
            'competition', message.competition,
            'season', message.season,
            'previous_points', message.previous_points,
            'new_points', message.new_points,
            'points_gained', message.points_gained
          )
        end
        order by message.source_event_index, message.message_id
      ) filter (
        where message.kind in ('points', 'team', 'title')
          and not (message.kind = 'points' and message.source_event_index = -2)
      ),
      '[]'::jsonb
    ),
    activity.created_at
  from grouped_activities as grouped
  join public.stats_activity as activity
    on activity.activity_id = grouped.source_activity_id
  join public.community_progress_messages as message
    on message.source_activity_id = grouped.source_activity_id
  group by
    grouped.source_activity_id,
    grouped.created_at,
    activity.activity_type,
    activity.points_gained,
    activity.previous_points,
    activity.new_points,
    activity.previous_rank,
    activity.new_rank,
    activity.previous_level,
    activity.new_level,
    activity.previous_value,
    activity.new_value,
    activity.created_at
  order by grouped.created_at desc, grouped.source_activity_id desc;
end;
$$;

revoke all on function public.community_player_progress_activity(text, boolean)
  from public, anon, authenticated;
grant execute on function public.community_player_progress_activity(text, boolean)
  to authenticated;
