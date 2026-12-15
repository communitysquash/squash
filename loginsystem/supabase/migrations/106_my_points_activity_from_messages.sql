-- My Points history from the messages store (migration 106).
--
-- community_my_points_activity read the legacy stats_activity table
-- while the Overview (051) and player feed (050) already read the
-- messages store (community_progress_messages, 048). This redefines
-- the same function/signature/return shape (including the rank
-- columns from its latest definition) to group messages by source
-- activity for the signed-in player's resolved key, mirroring both
-- the Overview grouping and the old function's semantics:
-- points_gained is null unless positive, changed_competitions only
-- carries events that gained points, and rows appear for point
-- gains, rank climbs, or level-ups. Overall previous/new point
-- totals and rank/level fallbacks still come from the source
-- stats_activity row. The Points page code is untouched.

drop function if exists public.community_my_points_activity(boolean);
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
      min(message.previous_rank) as previous_rank,
      min(message.new_rank) as new_rank,
      min(message.previous_level) as previous_level,
      max(message.new_level) as new_level,
      coalesce(
        jsonb_agg(
          case message.kind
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
          where (message.kind = 'points' and coalesce(message.points_gained, 0) > 0)
             or (message.kind = 'title' and coalesce(message.title_points, 0) > 0)
        ),
        '[]'::jsonb
      ) as events
    from public.community_progress_messages as message
    where public.community_resolve_player_key(message.player_key) = viewer_key
    group by message.source_activity_id
  ),
  progressed as (
    select
      grouped.*,
      coalesce(
        grouped.previous_rank,
        case when activity.activity_type = 'rank_change' then activity.previous_value end
      ) as progress_previous_rank,
      coalesce(
        grouped.new_rank,
        case when activity.activity_type = 'rank_change' then activity.new_value end
      ) as progress_new_rank,
      coalesce(
        grouped.previous_level,
        case when activity.activity_type = 'level_up' then activity.previous_value end
      ) as progress_previous_level,
      coalesce(
        grouped.new_level,
        case when activity.activity_type = 'level_up' then activity.new_value end
      ) as progress_new_level,
      activity.activity_type,
      activity.previous_points,
      activity.new_points
    from grouped
    left join public.stats_activity as activity
      on activity.activity_id = grouped.source_activity_id
  )
  select
    progressed.source_activity_id,
    coalesce(progressed.activity_type, 'stats_update'),
    case when progressed.gained_points > 0 then progressed.gained_points end,
    progressed.previous_points,
    progressed.new_points,
    progressed.progress_previous_rank,
    progressed.progress_new_rank,
    progressed.progress_previous_level,
    progressed.progress_new_level,
    progressed.events,
    progressed.created_at
  from progressed
  where progressed.gained_points > 0
     or (
       progressed.progress_previous_rank is not null
       and progressed.progress_new_rank is not null
       and progressed.progress_new_rank < progressed.progress_previous_rank
     )
     or (
       progressed.progress_previous_level is not null
       and progressed.progress_new_level > progressed.progress_previous_level
     )
     or progressed.events <> '[]'::jsonb
  order by progressed.created_at desc, progressed.source_activity_id desc
  limit case when include_all_history then null else 5 end;
end;
$$;

revoke all on function public.community_my_points_activity(boolean) from public, anon, authenticated;
grant execute on function public.community_my_points_activity(boolean) to authenticated;
