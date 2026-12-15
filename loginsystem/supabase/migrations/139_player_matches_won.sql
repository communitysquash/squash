-- Matches won in stored SLTC data (migration 139).
--
-- Per-player raw data is played (matches), won (matches won),
-- games won, and points (= games won under current scoring).
-- Won was only derivable per event from recorded games (136);
-- this threads it through the stored shapes:
--   * community_sltc_entry_player_stats gains won (nullable;
--     July aggregates have no per-match winners, so they stay
--     null = not recorded).
--   * community_admin_set_sltc_entry_player_stat and
--     community_admin_upsert_sltc_season_player accept an
--     optional matches-won value (season upsert keeps the
--     stored value when null, as with points/played).
--   * community_sltc_scorecards() falls back to the stored
--     won when a player has no recorded games.
--   * community_sltc_team_standings() and
--     community_compute_sltc_season() carry won into
--     squad_points (null when no match in the season has a
--     recorded outcome for that player).
-- Standings/compute/scorecards bodies are the 130/131/136
-- definitions with only the won threading added.

alter table public.community_sltc_entry_player_stats
  add column if not exists won integer
    check (won is null or won between 0 and 10000);

drop function if exists public.community_admin_set_sltc_entry_player_stat(uuid, text, numeric, integer);
create function public.community_admin_set_sltc_entry_player_stat(
  target_entry_id uuid,
  player_display_name text,
  player_points numeric,
  player_played integer default null,
  player_matches_won integer default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  clean_name text := btrim(coalesce(player_display_name, ''));
begin
  if not public.is_member_admin() then
    raise exception 'Site admins only can save SLTC player totals';
  end if;
  if not exists (
    select 1 from public.community_sltc_entries as entries
    where entries.entry_id = target_entry_id
  ) then
    raise exception 'SLTC entry not found';
  end if;
  if char_length(clean_name) not between 1 and 120 then
    raise exception 'Player name is required';
  end if;
  if player_points is null or player_points < -1000 or player_points > 1000 then
    raise exception 'Player points must be between -1000 and 1000';
  end if;
  if player_played is not null and (player_played < 0 or player_played > 10000) then
    raise exception 'Games played must be between 0 and 10000';
  end if;
  if player_matches_won is not null and (player_matches_won < 0 or player_matches_won > 10000) then
    raise exception 'Matches won must be between 0 and 10000';
  end if;

  insert into public.community_sltc_entry_player_stats (
    entry_id, player_name, points, played, won, entered_by, updated_at
  ) values (
    target_entry_id, clean_name, player_points, player_played, player_matches_won,
    (select auth.uid()), now()
  )
  on conflict (entry_id, (lower(btrim(player_name)))) do update
  set
    player_name = excluded.player_name,
    points = excluded.points,
    played = excluded.played,
    won = excluded.won,
    entered_by = excluded.entered_by,
    updated_at = now();
end;
$$;

drop function if exists public.community_admin_upsert_sltc_season_player(text, text, text, numeric, integer);
create function public.community_admin_upsert_sltc_season_player(
  target_season text,
  target_team_name text,
  player_display_name text,
  player_points numeric default null,
  player_played integer default null,
  player_matches_won integer default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  team_row record;
  element jsonb;
  new_squad_points jsonb := '[]'::jsonb;
  player_found boolean := false;
  clean_name text := btrim(coalesce(player_display_name, ''));
begin
  if not public.is_member_admin() then
    raise exception 'Site admins only can edit SLTC season players';
  end if;
  if char_length(btrim(coalesce(target_season, ''))) = 0
     or char_length(btrim(coalesce(target_team_name, ''))) = 0 then
    raise exception 'Season and team are required';
  end if;
  if char_length(clean_name) not between 1 and 120 then
    raise exception 'Player name is required';
  end if;
  if player_points is not null and (player_points < -1000 or player_points > 1000) then
    raise exception 'Player points must be between -1000 and 1000';
  end if;
  if player_played is not null and (player_played < 0 or player_played > 10000) then
    raise exception 'Games played must be between 0 and 10000';
  end if;
  if player_matches_won is not null and (player_matches_won < 0 or player_matches_won > 10000) then
    raise exception 'Matches won must be between 0 and 10000';
  end if;

  select * into team_row
  from public.community_sltc_team_results as results
  where results.season = btrim(target_season)
    and lower(btrim(results.team_name)) = lower(btrim(target_team_name))
  limit 1;

  if not found then
    raise exception 'Season team not found';
  end if;

  for element in
    select * from jsonb_array_elements(coalesce(team_row.squad_points, '[]'::jsonb))
  loop
    if lower(btrim(element->>'name')) = lower(clean_name) then
      player_found := true;
      new_squad_points := new_squad_points || jsonb_strip_nulls(
        jsonb_build_object(
          'name', element->>'name',
          'points', coalesce(player_points, (element->>'points')::numeric),
          'played', coalesce(player_played, (element->>'played')::integer),
          'won', coalesce(player_matches_won, (element->>'won')::integer)
        )
      );
    else
      new_squad_points := new_squad_points || element;
    end if;
  end loop;

  if not player_found then
    new_squad_points := new_squad_points || jsonb_strip_nulls(
      jsonb_build_object(
        'name', clean_name,
        'points', player_points,
        'played', player_played,
        'won', player_matches_won
      )
    );
  end if;

  update public.community_sltc_team_results as results
  set
    squad_points = new_squad_points,
    squad_names = case
      when exists (
        select 1 from unnest(team_row.squad_names) as existing_names(name)
        where lower(btrim(existing_names.name)) = lower(clean_name)
      )
      then team_row.squad_names
      else array_append(team_row.squad_names, clean_name)
    end
  where results.result_id = team_row.result_id;
end;
$$;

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
          jsonb_build_object('name', player_agg.player_name, 'points', player_agg.pts, 'played', player_agg.played, 'weeks', player_agg.weeks, 'won', player_agg.won)
          order by player_agg.pts desc, player_agg.player_name
        )
        from (
          select
            coalesce(player_profile.display_name, source.player_name) as player_name,
            sum(source.points) as pts,
            sum(source.played) as played,
            case when count(source.won) filter (where source.won is not null) = 0 then null else coalesce(sum(source.won), 0) end as won,
            count(distinct source.event_id) as weeks
          from (
            select score.event_id, score.player_user_id, score.player_name, score.points, 1 as played, case when score.player_won then 1 when score.player_won is false then 0 else null end as won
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

            select stat_entry.event_id, null::uuid, stat.player_name, stat.points, stat.played, stat.won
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
  season_label text;
  rules_payload jsonb;
  old_summaries jsonb;
  old_competition_totals jsonb;
  updated_team_count integer := 0;
begin
  if not public.is_member_admin() then
    raise exception 'Site admins only can compute SLTC seasons';
  end if;
  if char_length(clean_season) = 0 then
    raise exception 'Season is required';
  end if;

  select rules into rules_payload
  from public.community_points_rules
  where singleton = true;
  if rules_payload is null then
    raise exception 'Community Points rules are not saved yet -- use Update rules spreadsheet first';
  end if;

  season_label := case
    when clean_season ~ '^Season [0-9]+$' then
      (2023 + substring(clean_season from 8)::integer)::text
      || '/'
      || substring((2024 + substring(clean_season from 8)::integer)::text from 3)
    else clean_season
  end;

  select coalesce(jsonb_agg(to_jsonb(summary)), '[]'::jsonb)
  into old_summaries
  from public.player_summaries as summary;
  select coalesce(jsonb_agg(to_jsonb(totals)), '[]'::jsonb)
  into old_competition_totals
  from (
    select player_key, competition, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key, competition
  ) as totals;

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
          jsonb_build_object('name', player_agg.player_name, 'points', player_agg.pts, 'played', player_agg.played, 'weeks', player_agg.weeks, 'won', player_agg.won)
          order by player_agg.pts desc, player_agg.player_name
        )
        from (
          select
            coalesce(player_profile.display_name, source.player_name) as player_name,
            sum(source.points) as pts,
            sum(source.played) as played,
            case when count(source.won) filter (where source.won is not null) = 0 then null else coalesce(sum(source.won), 0) end as won,
            count(distinct source.event_id) as weeks
          from (
            select score.event_id, score.player_user_id, score.player_name, score.points, 1 as played, case when score.player_won then 1 when score.player_won is false then 0 else null end as won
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

            select stat_entry.event_id, null::uuid, stat.player_name, stat.points, stat.played, stat.won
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

    -- Rebuild this season's SLTC competition_stats rows (the
    -- Community Points source) from the computed team rows:
    -- one row per player per team, mirroring the old import
    -- shape, then recalculate summaries/points from them.
    delete from public.competition_stats
    where competition = 'sltc'
      and season = season_label;

    with entry_rows as (
      select
        entries.entry_id,
        entries.event_id,
        entries.group_id,
        coalesce(groups.name, entries.team_name) as team_name
      from public.community_sltc_entries as entries
      join public.community_sltc_events as events
        on events.event_id = entries.event_id
      left join public.community_groups as groups
        on groups.group_id = entries.group_id
      where events.season = clean_season
    ),
    player_rows as (
      select
        entry_rows.team_name,
        coalesce(player_profile.display_name, source.player_name) as player_name,
        sum(source.points) as player_points,
        coalesce(sum(source.played), 0) as player_played,
        count(distinct source.event_id) as player_weeks
      from (
        select score.entry_id, score.event_id, score.player_user_id, score.player_name, score.points, 1 as played
        from public.community_sltc_match_scores as score
        where score.entry_id in (select entry_rows.entry_id from entry_rows)

        union all

        select stat.entry_id, stat_entry.event_id, null::uuid, stat.player_name, stat.points, stat.played
        from public.community_sltc_entry_player_stats as stat
        join public.community_sltc_entries as stat_entry
          on stat_entry.entry_id = stat.entry_id
        where stat.entry_id in (select entry_rows.entry_id from entry_rows)
        and not exists (
          select 1
          from public.community_sltc_match_scores as score
          where score.entry_id = stat.entry_id
        )
      ) as source
      join entry_rows
        on entry_rows.entry_id = source.entry_id
      left join public.member_profiles as player_profile
        on player_profile.user_id = source.player_user_id
      group by
        entry_rows.team_name,
        coalesce(player_profile.display_name, source.player_name)
    )
    insert into public.competition_stats (
      player_key,
      player_name,
      club_id,
      competition,
      season,
      points,
      details
    )
    select
      lower(player_rows.player_name),
      player_rows.player_name,
      case
        when coalesce(
          nullif(rules_payload #>> array['competitions', 'sltc', 'bucket'], ''),
          'general'
        ) in ('lee', 'abshot', 'alverstoke', 'general')
        then coalesce(
          nullif(rules_payload #>> array['competitions', 'sltc', 'bucket'], ''),
          'general'
        )
        else 'general'
      end,
      'sltc',
      season_label,
      public.community_points_for_result(
        'sltc',
        jsonb_build_object(
          'team', player_rows.team_name,
          'place', team_results.placement::text,
          'points', player_rows.player_points::text,
          'eventsPlayed', player_rows.player_weeks::text,
          'matchesPlayed', player_rows.player_played::text
        ),
        rules_payload
      ),
      jsonb_build_object(
        'team', player_rows.team_name,
        'place', team_results.placement::text,
        'points', player_rows.player_points::text,
        'eventsPlayed', player_rows.player_weeks::text,
        'matchesPlayed', player_rows.player_played::text
      )
    from player_rows
    join public.community_sltc_team_results as team_results
      on team_results.season = clean_season
      and team_results.team_name = player_rows.team_name;

    perform public.community_points_rebuild(
      rules_payload,
      old_summaries,
      old_competition_totals
    );
  end if;

  return updated_team_count;
end;
$$;

revoke all on function public.admin_import_community_points(jsonb, jsonb) from public, anon, authenticated;

create or replace function public.community_sltc_scorecards()
returns table (
  event_id uuid,
  title text,
  starts_at timestamptz,
  season text,
  teams jsonb
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.community_has_linked_player() then
    raise exception 'A linked player profile is required to view events';
  end if;

  return query
  select
    events.event_id,
    events.title,
    events.starts_at,
    events.season,
    coalesce(
      (
        select jsonb_agg(
          team_obj
          order by
            case when team_obj->>'placement' is null then 1 else 0 end,
            (team_obj->>'placement')::integer,
            team_obj->>'team_name'
        )
        from (
          select jsonb_build_object(
            'entry_id', entry_totals.entry_id,
            'group_id', entry_totals.group_id,
            'team_name', entry_totals.team_name,
            'placement', entry_totals.placement,
            'points', entry_totals.points,
            'players', coalesce(
              (
                select jsonb_agg(
                  jsonb_build_object(
                    'name', merged.name,
                    'points', merged.points,
                    'played', merged.played,
                    'won', merged.won
                  )
                  order by merged.points desc nulls last, merged.name asc
                )
                from (
                  select
                    names.name,
                    coalesce(games.points, stats.points) as points,
                    coalesce(games.played, stats.played) as played,
                    coalesce(games.won, stats.won) as won
                  from (
                    select
                      max(all_names.name) as name,
                      (array_agg(all_names.user_id))[1] as user_id
                    from (
                      select
                        coalesce(profile.display_name, public.community_member_name(squad_member.user_id)) as name,
                        squad_member.user_id
                      from public.community_group_members as squad_member
                      left join public.member_profiles as profile
                        on profile.user_id = squad_member.user_id
                      where squad_member.group_id = entry_totals.group_id
                        and squad_member.user_id = any (entry_totals.squad_user_ids)

                      union all

                      select
                        score.player_name,
                        score.player_user_id
                      from public.community_sltc_match_scores as score
                      where score.entry_id = entry_totals.entry_id

                      union all

                      select
                        stat.player_name,
                        null::uuid
                      from public.community_sltc_entry_player_stats as stat
                      where stat.entry_id = entry_totals.entry_id
                    ) as all_names
                    group by lower(btrim(all_names.name))
                  ) as names
                  left join lateral (
                    select
                      sum(score.points) as points,
                      case when count(*) = 0 then null::bigint else count(*) end as played,
                      case when count(*) = 0 then null::bigint else coalesce(sum(case when score.player_won then 1 else 0 end), 0) end as won
                    from public.community_sltc_match_scores as score
                    where score.entry_id = entry_totals.entry_id
                      and (
                        (names.user_id is not null and score.player_user_id = names.user_id)
                        or (names.user_id is null and lower(btrim(score.player_name)) = lower(btrim(names.name)))
                      )
                  ) as games on true
                  left join lateral (
                    select stat.points, stat.played, stat.won
                    from public.community_sltc_entry_player_stats as stat
                    where stat.entry_id = entry_totals.entry_id
                      and lower(btrim(stat.player_name)) = lower(btrim(names.name))
                    order by stat.updated_at desc
                    limit 1
                  ) as stats on true
                ) as merged
              ),
              '[]'::jsonb
            ),
            'games', coalesce(
              (
                select jsonb_agg(
                  jsonb_build_object(
                    'match_score_id', score.match_score_id,
                    'player', score.player_name,
                    'opponent', score.opponent_name,
                    'opponent_team', coalesce(opponent_group.name, opponent_entry.team_name),
                    'points', score.points,
                    'player_won', score.player_won,
                    'games', score.games,
                    'target_score', score.target_score
                  )
                  order by score.created_at, score.match_score_id
                )
                from public.community_sltc_match_scores as score
                left join public.community_sltc_entries as opponent_entry
                  on opponent_entry.entry_id = score.opponent_entry_id
                left join public.community_groups as opponent_group
                  on opponent_group.group_id = opponent_entry.group_id
                where score.entry_id = entry_totals.entry_id
              ),
              '[]'::jsonb
            )
          ) as team_obj
          from (
            select
              entries.entry_id,
              entries.group_id,
              entries.squad_user_ids,
              coalesce(groups.name, entries.team_name) as team_name,
              coalesce(
                (select sum(score.points)
                  from public.community_sltc_match_scores as score
                  where score.entry_id = entries.entry_id),
                (select sum(stat.points)
                  from public.community_sltc_entry_player_stats as stat
                  where stat.entry_id = entries.entry_id)
              ) as points,
              case
                when exists (
                  select 1 from public.community_sltc_match_scores as score
                  where score.entry_id = entries.entry_id
                ) or exists (
                  select 1 from public.community_sltc_entry_player_stats as stat
                  where stat.entry_id = entries.entry_id
                )
                then rank() over (
                  order by coalesce(
                    (select sum(score.points)
                      from public.community_sltc_match_scores as score
                      where score.entry_id = entries.entry_id),
                    (select sum(stat.points)
                      from public.community_sltc_entry_player_stats as stat
                      where stat.entry_id = entries.entry_id)
                  ) desc nulls last
                )::integer
              end as placement
            from public.community_sltc_entries as entries
            left join public.community_groups as groups
              on groups.group_id = entries.group_id
            where entries.event_id = events.event_id
          ) as entry_totals
        ) as team_rows
      ),
      '[]'::jsonb
    )
  from public.community_sltc_events as events
  order by events.starts_at asc;
end;
$$;

revoke all on function public.community_admin_set_sltc_entry_player_stat(uuid, text, numeric, integer, integer) from public, anon, authenticated;
revoke all on function public.community_admin_upsert_sltc_season_player(text, text, text, numeric, integer, integer) from public, anon, authenticated;
revoke all on function public.community_sltc_scorecards() from public, anon, authenticated;
revoke all on function public.community_sltc_team_standings() from public, anon, authenticated;
revoke all on function public.community_compute_sltc_season(text) from public, anon, authenticated;

grant execute on function public.community_admin_set_sltc_entry_player_stat(uuid, text, numeric, integer, integer) to authenticated;
grant execute on function public.community_admin_upsert_sltc_season_player(text, text, text, numeric, integer, integer) to authenticated;
grant execute on function public.community_sltc_scorecards() to authenticated;
grant execute on function public.community_sltc_team_standings() to authenticated;
grant execute on function public.community_compute_sltc_season(text) to authenticated;

