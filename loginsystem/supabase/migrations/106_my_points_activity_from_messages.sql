-- My Points history from the messages store (migration 106).
--
-- community_my_points_activity read the legacy stats_activity table
-- while the Overview (051) and player feed (050) already read the
-- messages store (community_progress_messages, 048). This redefines
-- the same function/signature/return shape to group messages by
-- source activity for the signed-in player's resolved key, mirroring
-- the Overview grouping: points and title points sum into the row
-- total, level changes use min(previous)/max(new), and
-- changed_competitions carries points/team/title events in the shape
-- the Points page already renders (title events ride as competition
-- 'titles' so the page's label/dedupe handling is unchanged).
-- Overall previous/new point totals still come from the source
-- stats_activity row. The page code is untouched.

create or replace function public.community_my_points_activity(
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
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  viewer_key text := (
    select public.community_resolve_player_key(profile.player_key)
    from public.member_profiles as profile
    where profile.user_id = (select auth.uid())
      and profile.player_key is not null
  );
begin
  if viewer_key is null then
    return;
  end if;

  return query
  with grouped as (
    select
      message.source_activity_id,
      min(message.created_at) as created_at,
      coalesce(
        sum(
          case
            when message.kind in ('points', 'title')
              then message.points_gained
          end
        ),
        0
      ) as gained_points,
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
              'competition', 'titles',
              'title_id', message.title_id,
              'title', message.title,
              'rank', message.title_rank,
              'points_gained', message.title_points,
              'previous_points', message.previous_points,
              'new_points', message.new_points
            )
            when 'points' then jsonb_build_object(
              'kind', 'points',
              'competition', message.competition,
              'season', message.season,
              'points_gained', message.points_gained,
              'previous_points', message.previous_points,
              'new_points', message.new_points,
              'previous_rank', message.previous_rank,
              'new_rank', message.new_rank
            )
          end
          order by message.source_event_index, message.message_id
        ) filter (
          where message.kind in ('points', 'team', 'title')
            and not (message.kind = 'points' and message.source_event_index = -2)
        ),
        '[]'::jsonb
      ) as events
    from public.community_progress_messages as message
    where public.community_resolve_player_key(message.player_key) = viewer_key
    group by message.source_activity_id
  )
  select
    grouped.source_activity_id,
    coalesce(activity.activity_type, 'stats_update'),
    grouped.gained_points,
    activity.previous_points,
    activity.new_points,
    coalesce(
      grouped.previous_level,
      case when activity.activity_type = 'level_up' then activity.previous_value end
    ),
    coalesce(
      grouped.new_level,
      case when activity.activity_type = 'level_up' then activity.new_value end
    ),
    grouped.events,
    grouped.created_at
  from grouped
  left join public.stats_activity as activity
    on activity.activity_id = grouped.source_activity_id
  where grouped.gained_points <> 0
     or grouped.events <> '[]'::jsonb
     or grouped.previous_level is distinct from grouped.new_level
     or activity.activity_type = 'level_up'
  order by grouped.created_at desc, grouped.source_activity_id desc
  limit case when include_all_history then null else 5 end;
end;
$$;

revoke all on function public.community_my_points_activity(boolean) from public, anon, authenticated;
grant execute on function public.community_my_points_activity(boolean) to authenticated;
