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
