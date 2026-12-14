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
