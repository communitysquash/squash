-- Interpret entered SLTC match scores in the standings (122).
--
-- Entered games live in community_sltc_match_scores, one row per
-- game, attached to a team entry on an event. The stats page
-- standings are derived in this function:
--
--   * Entry-derived totals aggregate every entered game in a
--     season per team (points, distinct players, per-player
--     points and games played from match scores).
--   * Seeded spreadsheet results (community_sltc_team_results)
--     fill in seasons/teams with no entered games.
--   * Where a team has entered games in a season, the entered
--     totals supersede that team's seeded snapshot row for the
--     season (matched by group, or by team name), so a night
--     entered match-by-match never appears twice.
--   * Placements are then worked out across the combined table
--     per season (points descending; seeded placements break
--     ties where present), so seeded and entered teams share one
--     consistent ranking.
--
-- Before any games are entered this returns exactly the seeded
-- rows with their original placements.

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
  with entry_agg as (
    select
      agg.season,
      agg.group_id,
      agg.team_name,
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
  ),
  seeded as (
    select
      results.season,
      results.placement,
      results.team_name,
      results.group_id,
      results.points,
      results.squad_names,
      results.squad_points
    from public.community_sltc_team_results as results
    where not exists (
      select 1
      from entry_agg as agg
      where agg.season = results.season
        and (
          (agg.group_id is not null and results.group_id = agg.group_id)
          or lower(btrim(agg.team_name)) = lower(btrim(results.team_name))
        )
    )
  ),
  combined as (
    select
      seeded.season,
      seeded.placement,
      seeded.team_name,
      seeded.group_id,
      seeded.points,
      seeded.squad_names,
      seeded.squad_points
    from seeded

    union all

    select
      agg.season,
      null::integer,
      agg.team_name,
      agg.group_id,
      agg.points,
      agg.squad_names,
      agg.squad_points
    from entry_agg as agg
  )
  select
    combined.season,
    row_number() over (
      partition by combined.season
      order by combined.points desc, combined.placement asc nulls last, combined.team_name asc
    )::integer,
    combined.team_name,
    combined.group_id,
    combined.points,
    combined.squad_names,
    combined.squad_points
  from combined
  order by combined.season desc, combined.points desc, combined.placement asc nulls last, combined.team_name asc;
end;
$$;

revoke all on function public.community_sltc_team_standings() from public, anon, authenticated;
grant execute on function public.community_sltc_team_standings() to authenticated;
