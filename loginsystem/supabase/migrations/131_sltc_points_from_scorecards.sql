-- SLTC points now come from the scorecard system (migration 131).
--
-- Switch-over, in three parts:
--
--   1. admin_import_community_points no longer deletes or
--      rewrites 'sltc' competition_stats rows. The spreadsheet
--      import (which also skips SLTC in client code) leaves the
--      rows owned by the scorecard system untouched; every
--      other competition is imported exactly as before. This is
--      the previous definition with 'sltc' added to the delete
--      exclusion and SLTC payload rows ignored on insert.
--
--   2. community_compute_sltc_season (130) additionally
--      rebuilds the season's 'sltc' competition_stats rows from
--      the entered scorecards -- one row per player per team,
--      in the same shape the import wrote (details: team,
--      place = team's season placement, points = player's
--      season games won, eventsPlayed = weeks appeared,
--      matchesPlayed = matches played) -- scored through
--      community_points_for_result with the saved rules, then
--      community_points_rebuild() recalculates summaries, so
--      Community Points and the SLTC player points table follow
--      the scorecards. Season labels map Season N -> the
--      import-era label (Season 3 -> 2026/27); other labels
--      pass through. Recomputing a season replaces its rows,
--      so there is no double-count with the old snapshot.
--
--   3. Seasons with no scorecard entries are untouched: their
--      imported rows remain exactly as they were.

create or replace function public.admin_import_community_points(
  stat_rows jsonb,
  rules_payload jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  old_summaries jsonb;
  old_competition_totals jsonb;
  result_count integer;
  player_count integer;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;
  if jsonb_typeof(stat_rows) is distinct from 'array'
    or jsonb_array_length(stat_rows) < 1
    or jsonb_array_length(stat_rows) > 50000 then
    raise exception 'Competition data must contain between 1 and 50000 results';
  end if;
  if jsonb_typeof(rules_payload) is distinct from 'object'
    or rules_payload ->> 'rounding' is distinct from 'floor'
    or jsonb_typeof(rules_payload -> 'competitions') is distinct from 'object' then
    raise exception 'Community Points rules are invalid';
  end if;
  if exists (
    select 1
    from unnest(array[
      'peteroberts',
      'juniorclubnight',
      'sltc',
      'teams',
      'racketballclubnight',
      'boxleagues',
      'generationcup'
    ]) as required(competition)
    where jsonb_typeof(rules_payload #> array['competitions', required.competition]) is distinct from 'object'
  ) then
    raise exception 'Community Points rules are incomplete';
  end if;

  -- Buckets come from the Competitions tab. A missing bucket falls back to
  -- the built-in defaults below; anything present must be a real bucket.
  if exists (
    select 1
    from unnest(array[
      'peteroberts',
      'juniorclubnight',
      'sltc',
      'racketballclubnight',
      'boxleagues',
      'generationcup'
    ]) as required(competition)
    where coalesce(
      nullif(rules_payload #>> array['competitions', required.competition, 'bucket'], ''),
      case required.competition
        when 'peteroberts' then 'general'
        when 'sltc' then 'general'
        else 'lee'
      end
    ) not in ('lee', 'abshot', 'alverstoke', 'general')
  ) then
    raise exception 'A competition bucket in the rules is invalid';
  end if;

  if coalesce(
    nullif(rules_payload #>> array['competitions', 'peteroberts', 'bucket_before_2022'], ''),
    'alverstoke'
  ) not in ('lee', 'abshot', 'alverstoke', 'general') then
    raise exception 'The pre-2022 Wednesday Handicap bucket in the rules is invalid';
  end if;

  if coalesce(
    nullif(rules_payload #>> array['competitions', 'teams', 'bucket'], ''),
    'dynamic'
  ) not in ('lee', 'abshot', 'alverstoke', 'general', 'dynamic') then
    raise exception 'The Teams bucket in the rules is invalid';
  end if;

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

  insert into public.community_points_rules (singleton, rules, updated_at)
  values (true, rules_payload, now())
  on conflict (singleton) do update
    set rules = excluded.rules,
        updated_at = excluded.updated_at;

  -- SLTC rows are owned by the scorecard system (migration 131):
  -- the spreadsheet import neither deletes nor rewrites them.
  delete from public.competition_stats
  where competition not in ('teams', 'ladies_teams', 'racketball_teams', 'sltc');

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
    imported.player_key,
    imported.player_name,
    case imported.competition
      -- Rewritten by the points rebuild from the club actually played
      -- for; the placeholder is replaced there.
      when 'teams' then 'lee'
      when 'ladies_teams' then 'lee'
      when 'racketball_teams' then 'lee'
      when 'peteroberts' then
        case
          when imported.season ~ '^[0-9]{4}/'
            and substring(imported.season from 1 for 4)::integer < 2022
            then coalesce(
              nullif(rules_payload #>> array['competitions', 'peteroberts', 'bucket_before_2022'], ''),
              'alverstoke'
            )
          else coalesce(
            nullif(rules_payload #>> array['competitions', 'peteroberts', 'bucket'], ''),
            'general'
          )
        end
      when 'juniorclubnight' then coalesce(
        nullif(rules_payload #>> array['competitions', 'juniorclubnight', 'bucket'], ''),
        'lee'
      )
      when 'sltc' then coalesce(
        nullif(rules_payload #>> array['competitions', 'sltc', 'bucket'], ''),
        'general'
      )
      when 'racketballclubnight' then coalesce(
        nullif(rules_payload #>> array['competitions', 'racketballclubnight', 'bucket'], ''),
        'lee'
      )
      when 'boxleagues' then coalesce(
        nullif(rules_payload #>> array['competitions', 'boxleagues', 'bucket'], ''),
        'lee'
      )
      when 'generationcup' then coalesce(
        nullif(rules_payload #>> array['competitions', 'generationcup', 'bucket'], ''),
        'lee'
      )
      else 'general'
    end,
    imported.competition,
    imported.season,
    public.community_points_for_result(
      imported.competition,
      coalesce(imported.details, '{}'::jsonb),
      rules_payload
    ),
    coalesce(imported.details, '{}'::jsonb)
  from jsonb_to_recordset(stat_rows) as imported(
    player_key text,
    player_name text,
    competition text,
    season text,
    details jsonb
  )
  where imported.competition <> 'sltc';
  get diagnostics result_count = row_count;

  perform public.community_points_rebuild(
    rules_payload,
    old_summaries,
    old_competition_totals
  );
  select count(*) into player_count from public.player_summaries;
  return jsonb_build_object(
    'result_count', result_count,
    'player_count', player_count
  );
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
revoke all on function public.community_compute_sltc_season(text) from public, anon, authenticated;

grant execute on function public.admin_import_community_points(jsonb, jsonb) to authenticated;
grant execute on function public.community_compute_sltc_season(text) to authenticated;
