-- Fix standings aggregation grouping (migration 119).
--
-- 118's entry-derived branch referenced entries.team_name inside
-- correlated subqueries without including it in GROUP BY (the
-- coalesce() grouping key does not make the raw column available),
-- failing at runtime with 42803. This is the 118 definition with
-- entries.team_name added to the GROUP BY; results are identical.

create or replace function public.community_sltc_team_standings()
returns table (
  season text,
  placement integer,
  team_name text,
  group_id uuid,
  points numeric,
  squad_names text[],
  squad_points jsonb
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required';
  end if;

  return query
  (
    select
      results.season,
      results.placement,
      results.team_name,
      results.group_id,
      results.points,
      results.squad_names,
      results.squad_points
    from public.community_sltc_team_results as results

    union all

    select
      agg.season,
      rank() over (partition by agg.season order by agg.points desc)::integer,
      agg.team_name,
      agg.group_id,
      agg.points,
      agg.squad_names,
      agg.squad_points
    from (
      select
        events.season,
        entries.group_id,
        coalesce(groups.name, entries.team_name) as team_name,
        coalesce(sum(scores.points), 0) as points,
        (
          select array_agg(distinct player_agg.player_name order by player_agg.player_name)
          from (
            select coalesce(player_profile.display_name, player_scores.player_name) as player_name
            from public.community_sltc_match_scores as player_scores
            left join public.member_profiles as player_profile
              on player_profile.user_id = player_scores.player_user_id
            where player_scores.entry_id in (
              select season_entries.entry_id
              from public.community_sltc_entries as season_entries
              join public.community_sltc_events as season_events
                on season_events.event_id = season_entries.event_id
              where season_entries.group_id is not distinct from entries.group_id
                and (season_entries.group_id is not null or season_entries.team_name = entries.team_name)
                and season_events.season = events.season
            )
          ) as player_agg
        ) as squad_names,
        (
          select jsonb_agg(
            jsonb_build_object('name', player_agg.player_name, 'points', player_agg.pts, 'played', player_agg.played)
            order by player_agg.pts desc, player_agg.player_name
          )
          from (
            select
              coalesce(player_profile.display_name, player_scores.player_name) as player_name,
              sum(player_scores.points) as pts,
              count(*) as played
            from public.community_sltc_match_scores as player_scores
            left join public.member_profiles as player_profile
              on player_profile.user_id = player_scores.player_user_id
            where player_scores.entry_id in (
              select season_entries.entry_id
              from public.community_sltc_entries as season_entries
              join public.community_sltc_events as season_events
                on season_events.event_id = season_entries.event_id
              where season_entries.group_id is not distinct from entries.group_id
                and (season_entries.group_id is not null or season_entries.team_name = entries.team_name)
                and season_events.season = events.season
            )
            group by coalesce(player_profile.display_name, player_scores.player_name)
          ) as player_agg
        ) as squad_points
      from public.community_sltc_entries as entries
      join public.community_sltc_events as events
        on events.event_id = entries.event_id
      left join public.community_groups as groups
        on groups.group_id = entries.group_id
      left join public.community_sltc_match_scores as scores
        on scores.entry_id = entries.entry_id
      where events.season is not null
      group by events.season, entries.group_id, entries.team_name, coalesce(groups.name, entries.team_name)
      having count(scores.match_score_id) > 0
    ) as agg
  )
  order by season desc, placement asc nulls last, points desc, team_name;
end;
$$;

revoke all on function public.community_sltc_team_standings() from public, anon, authenticated;
grant execute on function public.community_sltc_team_standings() to authenticated;
