-- Compute one SLTC stage at a time; archives stay untouched (144).
--
-- Supersedes the whole-season compute (130/131): July 2026 (and
-- all earlier data) is archived exactly as imported -- its
-- team_results snapshot and competition_stats rows are never
-- rewritten. From September 2026 onward, community_compute_
-- sltc_event(event) materialises ONE stage's scorecard into
-- Community Points:
--   * deletes only prior rows for this same stage (marked by
--     details.stage_event_id), leaving archived/imported rows
--     (which carry no stage_event_id) untouched;
--   * inserts one competition_stats row per player per team
--     for this stage (team, stage place, player games won,
--     eventsPlayed 1, matchesPlayed, stage_event_id/date),
--     scored via community_points_for_result with saved rules;
--   * recalculates summaries via community_points_rebuild.
-- Guard: events starting before 1 Sep 2026 are archived and
-- cannot be computed. Re-running for a stage replaces only
-- that stage's rows. Season standings need no materialisation:
-- they already aggregate live from every stage's card (122+).
-- community_compute_sltc_season is dropped so the old
-- whole-season recompute can no longer be triggered.

drop function if exists public.community_compute_sltc_season(text);

create or replace function public.community_compute_sltc_event(
  target_event_id uuid
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  event_row record;
  season_label text;
  rules_payload jsonb;
  old_summaries jsonb;
  old_competition_totals jsonb;
  inserted_count integer := 0;
begin
  if not public.is_member_admin() then
    raise exception 'Site admins only can compute SLTC stages';
  end if;

  select * into event_row
  from public.community_sltc_events as events
  where events.event_id = target_event_id;
  if not found then
    raise exception 'SLTC event not found';
  end if;
  if event_row.starts_at < (timestamp '2026-09-01 00:00:00' at time zone 'Europe/London') then
    raise exception 'Archived stages (before September 2026) are left exactly as imported';
  end if;

  select rules into rules_payload
  from public.community_points_rules
  where singleton = true;
  if rules_payload is null then
    raise exception 'Community Points rules are not saved yet -- use Update rules spreadsheet first';
  end if;

  season_label := case
    when coalesce(event_row.season, '') ~ '^Season [0-9]+$' then
      (2023 + substring(event_row.season from 8)::integer)::text
      || '/'
      || substring((2024 + substring(event_row.season from 8)::integer)::text from 3)
    else coalesce(event_row.season, '')
  end;
  if char_length(season_label) = 0 then
    raise exception 'This stage has no season label for points rows';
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

  delete from public.competition_stats
  where competition = 'sltc'
    and details ->> 'stage_event_id' = target_event_id::text;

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
    left join public.community_groups as groups
      on groups.group_id = entries.group_id
    where entries.event_id = target_event_id
  ),
  team_totals as (
    select
      entry_rows.entry_id,
      entry_rows.group_id,
      entry_rows.team_name,
      entry_rows.entry_points,
      entry_rows.has_data,
      case
        when entry_rows.has_data then rank() over (
          order by coalesce(
            (select sum(score.points)
              from public.community_sltc_match_scores as score
              where score.entry_id = entry_rows.entry_id),
            (select sum(stat.points)
              from public.community_sltc_entry_player_stats as stat
              where stat.entry_id = entry_rows.entry_id)
          ) desc nulls last
        )::integer
      end as stage_place
    from entry_rows
  ),
  player_rows as (
    select
      entry_rows.team_name,
      team_totals.stage_place,
      coalesce(player_profile.display_name, source.player_name) as player_name,
      sum(source.points) as player_points,
      coalesce(sum(source.played), 0) as player_played
    from (
      select score.entry_id, score.player_user_id, score.player_name, score.points, 1 as played
      from public.community_sltc_match_scores as score
      where score.event_id = target_event_id

      union all

      select stat.entry_id, null::uuid, stat.player_name, stat.points, stat.played
      from public.community_sltc_entry_player_stats as stat
      join public.community_sltc_entries as stat_entry
        on stat_entry.entry_id = stat.entry_id
      where stat_entry.event_id = target_event_id
      and not exists (
        select 1
        from public.community_sltc_match_scores as score
        where score.entry_id = stat.entry_id
      )
    ) as source
    join entry_rows
      on entry_rows.entry_id = source.entry_id
    join team_totals
      on team_totals.entry_id = entry_rows.entry_id
    left join public.member_profiles as player_profile
      on player_profile.user_id = source.player_user_id
    group by
      entry_rows.team_name,
      team_totals.stage_place,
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
        'place', player_rows.stage_place::text,
        'points', player_rows.player_points::text,
        'eventsPlayed', '1',
        'matchesPlayed', player_rows.player_played::text,
        'stage_event_id', target_event_id::text,
        'stage_date', event_row.starts_at::text
      ),
      rules_payload
    ),
    jsonb_build_object(
      'team', player_rows.team_name,
      'place', player_rows.stage_place::text,
      'points', player_rows.player_points::text,
      'eventsPlayed', '1',
      'matchesPlayed', player_rows.player_played::text,
      'stage_event_id', target_event_id::text,
      'stage_date', event_row.starts_at::text
    )
  from player_rows
  where player_rows.stage_place is not null;

  get diagnostics inserted_count = row_count;

  perform public.community_points_rebuild(
    rules_payload,
    old_summaries,
    old_competition_totals
  );

  return inserted_count;
end;
$$;

revoke all on function public.community_compute_sltc_event(uuid) from public, anon, authenticated;
grant execute on function public.community_compute_sltc_event(uuid) to authenticated;
