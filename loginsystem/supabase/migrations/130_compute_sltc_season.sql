-- Compute SLTC season stats from scorecards (migration 130).
--
-- The new recording system replaces the spreadsheet snapshot for
-- seasons with scorecard events: teams are entered per date,
-- games and/or per-player totals are filled in on the
-- scorecards, and community_compute_sltc_season(season) --
-- run by a site admin from the scorecards page -- rebuilds
-- that season's rows in community_sltc_team_results from every
-- date in the season:
--   * team points = sum over the season's events of each
--     entry's games sum (or player-totals sum when no games);
--   * per-player points and played (matches) summed across
--     the season, plus weeks = distinct event dates the player
--     appeared in (the spreadsheet's "Weeks" column);
--   * placements recomputed across the season's teams.
-- Computed rows replace the seeded snapshot rows for those
-- teams (upsert on season+team); teams/seasons with no entered
-- scorecards are untouched, so Seasons 1-2 remain as history.
--
-- community_sltc_team_standings() is redefined only to include
-- weeks in its entry-derived squad_points (same aggregation,
-- plus count of distinct events per player); all other
-- interpretation (entered supersedes seeded per team-season)
-- is unchanged from 122/126.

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
  with entry_rows as (
    select
      entries.entry_id,
      entries.event_id,
      events.season,
      entries.group_id,
      coalesce(groups.name, entries.team_name) as team_name,
      coalesce(
        (select sum(score.points)
          from public.community_sltc_match_scores as score
          where score.entry_id = entries.entry_id),
        (select sum(stat.points)
          from public.community_sltc_entry_player_stats as stat
          where stat.entry_id = entries.entry_id),
        0
      ) as entry_points,
      (
        exists (
          select 1 from public.community_sltc_match_scores as score
          where score.entry_id = entries.entry_id
        )
        or exists (
          select 1 from public.community_sltc_entry_player_stats as stat
          where stat.entry_id = entries.entry_id
        )
      ) as has_data
    from public.community_sltc_entries as entries
    join public.community_sltc_events as events
      on events.event_id = entries.event_id
    left join public.community_groups as groups
      on groups.group_id = entries.group_id
    where events.season is not null
  ),
  entry_agg as (
    select
      agg.season,
      agg.group_id,
      agg.team_name,
      agg.points,
      (
        select array_agg(distinct player_agg.player_name order by player_agg.player_name)
        from (
          select coalesce(player_profile.display_name, source.player_name) as player_name
          from (
            select score.player_user_id, score.player_name, score.points, 1 as played
            from public.community_sltc_match_scores as score
            where score.entry_id in (
              select season_entries.entry_id
              from public.community_sltc_entries as season_entries
              join public.community_sltc_events as season_events
                on season_events.event_id = season_entries.event_id
              where season_entries.group_id is not distinct from agg.group_id
                and (season_entries.group_id is not null or season_entries.team_name = agg.team_name)
                and season_events.season = agg.season
            )

            union all

            select null::uuid, stat.player_name, stat.points, stat.played
            from public.community_sltc_entry_player_stats as stat
            where stat.entry_id in (
              select season_entries.entry_id
              from public.community_sltc_entries as season_entries
              join public.community_sltc_events as season_events
                on season_events.event_id = season_entries.event_id
              where season_entries.group_id is not distinct from agg.group_id
                and (season_entries.group_id is not null or season_entries.team_name = agg.team_name)
                and season_events.season = agg.season
            )
            and not exists (
              select 1
              from public.community_sltc_match_scores as score
              where score.entry_id = stat.entry_id
            )
          ) as source
          left join public.member_profiles as player_profile
            on player_profile.user_id = source.player_user_id
        ) as player_agg
      ) as squad_names,
      (
        select jsonb_agg(
          jsonb_build_object('name', player_agg.player_name, 'points', player_agg.pts, 'played', player_agg.played, 'weeks', player_agg.weeks)
          order by player_agg.pts desc, player_agg.player_name
        )
        from (
          select
            coalesce(player_profile.display_name, source.player_name) as player_name,
            sum(source.points) as pts,
            sum(source.played) as played,
            count(distinct source.event_id) as weeks
          from (
            select score.event_id, score.player_user_id, score.player_name, score.points, 1 as played
            from public.community_sltc_match_scores as score
            where score.entry_id in (
              select season_entries.entry_id
              from public.community_sltc_entries as season_entries
              join public.community_sltc_events as season_events
                on season_events.event_id = season_entries.event_id
              where season_entries.group_id is not distinct from agg.group_id
                and (season_entries.group_id is not null or season_entries.team_name = agg.team_name)
                and season_events.season = agg.season
            )

            union all

            select stat_entry.event_id, null::uuid, stat.player_name, stat.points, stat.played
            from public.community_sltc_entry_player_stats as stat
            join public.community_sltc_entries as stat_entry
              on stat_entry.entry_id = stat.entry_id
            where stat.entry_id in (
              select season_entries.entry_id
              from public.community_sltc_entries as season_entries
              join public.community_sltc_events as season_events
                on season_events.event_id = season_entries.event_id
              where season_entries.group_id is not distinct from agg.group_id
                and (season_entries.group_id is not null or season_entries.team_name = agg.team_name)
                and season_events.season = agg.season
            )
            and not exists (
              select 1
              from public.community_sltc_match_scores as score
              where score.entry_id = stat.entry_id
            )
          ) as source
          left join public.member_profiles as player_profile
            on player_profile.user_id = source.player_user_id
          group by coalesce(player_profile.display_name, source.player_name)
        ) as player_agg
      ) as squad_points
    from (
      select
        entry_rows.season,
        entry_rows.group_id,
        entry_rows.team_name,
        sum(entry_rows.entry_points) as points
      from entry_rows
      group by entry_rows.season, entry_rows.group_id, entry_rows.team_name
      having bool_or(entry_rows.has_data)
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

create or replace function public.community_compute_sltc_season(
  target_season text
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  clean_season text := btrim(coalesce(target_season, ''));
  updated_team_count integer := 0;
begin
  if not public.is_member_admin() then
    raise exception 'Site admins only can compute SLTC seasons';
  end if;
  if char_length(clean_season) = 0 then
    raise exception 'Season is required';
  end if;

  with entry_rows as (
    select
      entries.entry_id,
      entries.event_id,
      entries.group_id,
      coalesce(groups.name, entries.team_name) as team_name,
      coalesce(
        (select sum(score.points)
          from public.community_sltc_match_scores as score
          where score.entry_id = entries.entry_id),
        (select sum(stat.points)
          from public.community_sltc_entry_player_stats as stat
          where stat.entry_id = entries.entry_id),
        0
      ) as entry_points,
      (
        exists (
          select 1 from public.community_sltc_match_scores as score
          where score.entry_id = entries.entry_id
        )
        or exists (
          select 1 from public.community_sltc_entry_player_stats as stat
          where stat.entry_id = entries.entry_id
        )
      ) as has_data
    from public.community_sltc_entries as entries
    join public.community_sltc_events as events
      on events.event_id = entries.event_id
    left join public.community_groups as groups
      on groups.group_id = entries.group_id
    where events.season = clean_season
  ),
  team_agg as (
    select
      agg.group_id,
      agg.team_name,
      agg.points,
      (
        select array_agg(distinct player_agg.player_name order by player_agg.player_name)
        from (
          select coalesce(player_profile.display_name, source.player_name) as player_name
          from (
            select score.player_user_id, score.player_name, score.points, 1 as played
            from public.community_sltc_match_scores as score
            where score.entry_id in (
              select season_entries.entry_id
              from public.community_sltc_entries as season_entries
              join public.community_sltc_events as season_events
                on season_events.event_id = season_entries.event_id
              where season_entries.group_id is not distinct from agg.group_id
                and (season_entries.group_id is not null or season_entries.team_name = agg.team_name)
                and season_events.season = clean_season
            )

            union all

            select null::uuid, stat.player_name, stat.points, stat.played
            from public.community_sltc_entry_player_stats as stat
            where stat.entry_id in (
              select season_entries.entry_id
              from public.community_sltc_entries as season_entries
              join public.community_sltc_events as season_events
                on season_events.event_id = season_entries.event_id
              where season_entries.group_id is not distinct from agg.group_id
                and (season_entries.group_id is not null or season_entries.team_name = agg.team_name)
                and season_events.season = clean_season
            )
            and not exists (
              select 1
              from public.community_sltc_match_scores as score
              where score.entry_id = stat.entry_id
            )
          ) as source
          left join public.member_profiles as player_profile
            on player_profile.user_id = source.player_user_id
        ) as player_agg
      ) as squad_names,
      (
        select jsonb_agg(
          jsonb_build_object('name', player_agg.player_name, 'points', player_agg.pts, 'played', player_agg.played, 'weeks', player_agg.weeks)
          order by player_agg.pts desc, player_agg.player_name
        )
        from (
          select
            coalesce(player_profile.display_name, source.player_name) as player_name,
            sum(source.points) as pts,
            sum(source.played) as played,
            count(distinct source.event_id) as weeks
          from (
            select score.event_id, score.player_user_id, score.player_name, score.points, 1 as played
            from public.community_sltc_match_scores as score
            where score.entry_id in (
              select season_entries.entry_id
              from public.community_sltc_entries as season_entries
              join public.community_sltc_events as season_events
                on season_events.event_id = season_entries.event_id
              where season_entries.group_id is not distinct from agg.group_id
                and (season_entries.group_id is not null or season_entries.team_name = agg.team_name)
                and season_events.season = clean_season
            )

            union all

            select stat_entry.event_id, null::uuid, stat.player_name, stat.points, stat.played
            from public.community_sltc_entry_player_stats as stat
            join public.community_sltc_entries as stat_entry
              on stat_entry.entry_id = stat.entry_id
            where stat.entry_id in (
              select season_entries.entry_id
              from public.community_sltc_entries as season_entries
              join public.community_sltc_events as season_events
                on season_events.event_id = season_entries.event_id
              where season_entries.group_id is not distinct from agg.group_id
                and (season_entries.group_id is not null or season_entries.team_name = agg.team_name)
                and season_events.season = clean_season
            )
            and not exists (
              select 1
              from public.community_sltc_match_scores as score
              where score.entry_id = stat.entry_id
            )
          ) as source
          left join public.member_profiles as player_profile
            on player_profile.user_id = source.player_user_id
          group by coalesce(player_profile.display_name, source.player_name)
        ) as player_agg
      ) as squad_points
    from (
      select
        entry_rows.group_id,
        entry_rows.team_name,
        sum(entry_rows.entry_points) as points
      from entry_rows
      group by entry_rows.group_id, entry_rows.team_name
      having bool_or(entry_rows.has_data)
    ) as agg
  )
  insert into public.community_sltc_team_results (
    season, team_name, group_id, placement, points, squad_names, squad_points
  )
  select
    clean_season,
    team_agg.team_name,
    team_agg.group_id,
    null::integer,
    team_agg.points,
    coalesce(team_agg.squad_names, '{}'::text[]),
    team_agg.squad_points
  from team_agg
  on conflict (season, team_name) do update
  set
    group_id = coalesce(excluded.group_id, community_sltc_team_results.group_id),
    points = excluded.points,
    squad_names = excluded.squad_names,
    squad_points = excluded.squad_points;

  get diagnostics updated_team_count = row_count;

  if updated_team_count > 0 then
    with ranked as (
      select
        results.result_id,
        row_number() over (
          order by results.points desc, results.placement asc nulls last, results.team_name asc
        )::integer as new_placement
      from public.community_sltc_team_results as results
      where results.season = clean_season
    )
    update public.community_sltc_team_results as results
    set placement = ranked.new_placement
    from ranked
    where results.result_id = ranked.result_id;
  end if;

  return updated_team_count;
end;
$$;

revoke all on function public.community_sltc_team_standings() from public, anon, authenticated;
revoke all on function public.community_compute_sltc_season(text) from public, anon, authenticated;

grant execute on function public.community_sltc_team_standings() to authenticated;
grant execute on function public.community_compute_sltc_season(text) to authenticated;
