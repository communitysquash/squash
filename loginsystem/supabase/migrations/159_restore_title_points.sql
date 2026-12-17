-- Restore title points from permanent awards, and make title
-- points dynamic (migration 159).
--
-- Title points are worked out at calculation time, like every
-- other competition: community_points_rebuild (redefined
-- below, otherwise identical to the current definition) first
-- reprices every 'titles' row from the current catalogue
-- (community_titles.community_points by details.title_id), so
-- changing a title's CP in the sheet and syncing rules flows
-- straight into player totals on the next rebuild -- import,
-- rules sync, compute and awards all rebuild. Awards stay
-- permanent; only the derived points follow the catalogue.
--
-- community_title_awards is the permanent record of title
-- unlocks (player, title, points at award time). The matching
-- competition_stats 'titles' rows are a derived copy used by
-- points summaries. The spreadsheet import deleted those
-- derived rows (fixed by 158 preserving them going forward),
-- and neither the rules sync nor the automatic-awards function
-- regenerates rows for awards that already exist -- so lost
-- title points had no way back. This admin-only function
-- regenerates any missing 'titles' rows from the awards table
-- (matched by award_id in details) and rebuilds Community
-- Points. It inserts no awards and no unlock messages, so
-- title unlocks never duplicate; the rebuild may record the
-- restored points/levels as new points activity, as with any
-- points change. Safe to run repeatedly (idempotent).

create function public.community_restore_title_points()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  configured_rules jsonb;
  old_summaries jsonb;
  old_competition_totals jsonb;
  restored_count integer := 0;
begin
  if not public.is_member_admin() then
    raise exception 'Site admins only can restore title points';
  end if;

  select rules
  into configured_rules
  from public.community_points_rules
  where singleton = true;
  if configured_rules is null then
    raise exception 'Community Points rules have not been loaded';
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

  insert into public.competition_stats (
    player_key,
    player_name,
    competition,
    season,
    points,
    details
  )
  select
    award.player_key,
    coalesce(
      (
        select min(stats.player_name)
        from public.competition_stats as stats
        where stats.competition <> 'titles'
          and public.community_resolve_player_key(stats.player_key) =
            public.community_resolve_player_key(award.player_key)
      ),
      (
        select min(stats.player_name)
        from public.team_match_stats as stats
        where public.community_resolve_player_key(stats.player_key) =
          public.community_resolve_player_key(award.player_key)
      ),
      players.display_name,
      award.player_key
    ),
    'titles',
    'Lifetime',
    coalesce(catalog.community_points, award.awarded_points),
    jsonb_build_object(
      'source', 'community_title_award',
      'title_id', award.title_id,
      'award_id', award.award_id
    )
  from public.community_title_awards as award
  left join public.community_titles as catalog
    on catalog.title_id = award.title_id
  left join public.community_players as players
    on players.player_key =
      public.community_resolve_player_key(award.player_key)
  where not exists (
    select 1
    from public.competition_stats as stats
    where stats.competition = 'titles'
      and stats.details ->> 'award_id' = award.award_id::text
  );
  get diagnostics restored_count = row_count;

  if restored_count > 0 then
    perform public.community_points_rebuild(
      configured_rules,
      old_summaries,
      old_competition_totals
    );
  end if;

  return restored_count;
end;
$$;

revoke all on function public.community_restore_title_points()
  from public, anon, authenticated;

grant execute on function public.community_restore_title_points()
  to authenticated;

-- community_points_rebuild with dynamic title pricing
-- (otherwise identical to the current definition).

create or replace function public.community_points_rebuild(
  rules jsonb,
  previous_summaries jsonb,
  previous_competition_totals jsonb
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  updated_players integer;
begin

  -- Titles are permanent awards priced from the current
  -- catalogue at calculation time (migration 159).
  update public.competition_stats as stats
  set points = catalog.community_points
  from public.community_titles as catalog
  where stats.competition = 'titles'
    and catalog.title_id = stats.details ->> 'title_id';
  delete from public.competition_stats
  where competition in ('teams', 'ladies_teams', 'racketball_teams');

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
    player.player_key,
    player.player_name,
    player.club_id,
    case player.competition_id
      when 'main' then 'teams'
      when 'ladies' then 'ladies_teams'
      else 'racketball_teams'
    end,
    player.season,
    floor(sum(
      (
        public.community_points_json_number(configured.team_rules, 'matches_played')
        + coalesce(match_stats.games_won, 0) * public.community_points_json_number(configured.team_rules, 'games_won')
        + case when match_stats.result = 'Won'
          then public.community_points_json_number(configured.team_rules, 'matches_won')
          else 0
        end
      ) * coalesce(
        case
          when rules #>> array['competitions', 'teams', 'team_multipliers', match_stats.team_number::text]
            ~ '^[0-9]+(\.[0-9]+)?$'
            then (rules #>> array['competitions', 'teams', 'team_multipliers', match_stats.team_number::text])::numeric
          else 0
        end,
        0
      )
    )) as points,
    jsonb_build_object(
      'points',
      floor(sum(
        (
          public.community_points_json_number(configured.team_rules, 'matches_played')
          + coalesce(match_stats.games_won, 0) * public.community_points_json_number(configured.team_rules, 'games_won')
          + case when match_stats.result = 'Won'
            then public.community_points_json_number(configured.team_rules, 'matches_won')
            else 0
          end
        ) * coalesce(
          case
            when rules #>> array['competitions', 'teams', 'team_multipliers', match_stats.team_number::text]
              ~ '^[0-9]+(\.[0-9]+)?$'
              then (rules #>> array['competitions', 'teams', 'team_multipliers', match_stats.team_number::text])::numeric
            else 0
          end,
          0
        )
      ))
    )
  from public.team_player_match_stats as match_stats
  join public.team_match_stats as player
    on player.club_id = match_stats.club_id
    and player.competition_id = match_stats.competition_id
    and player.season = match_stats.season
    and player.source_player_id = match_stats.source_player_id
  cross join lateral (
    select rules #> array['competitions', 'teams'] as team_rules
  ) as configured
  group by
    player.club_id,
    player.competition_id,
    player.season,
    player.player_key,
    player.player_name;

  create temporary table rebuilt_player_summaries
  on commit drop
  as
  with totals as (
    select player_key, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key
  ),
  levels as (
    select
      totals.player_key,
      totals.total_points,
      (
        select 1 + count(*)
          from generate_series(1, 1000) as level_number(level)
          where level_number.level * 100
            + 5 * level_number.level * (level_number.level - 1)
            <= floor(totals.total_points)
      )::integer as level
    from totals
  )
  select
    player_key,
    greatest(level, 1) as level,
    total_points,
    rank() over (order by total_points desc)::integer as rank
  from levels;

  delete from public.player_summaries
  where player_key is not null;
  insert into public.player_summaries (player_key, level, total_points, rank)
  select player_key, level, total_points, rank
  from pg_temp.rebuilt_player_summaries;
  get diagnostics updated_players = row_count;

  with old_summaries as (
    select *
    from jsonb_to_recordset(previous_summaries) as old(
      player_key text,
      level integer,
      total_points numeric,
      rank integer
    )
  ),
  current_summaries as (
    select player_key, level, total_points, rank
    from public.player_summaries
  ),
  old_competitions as (
    select *
    from jsonb_to_recordset(previous_competition_totals) as old(
      player_key text,
      competition text,
      total_points numeric
    )
  ),
  current_competitions as (
    select player_key, competition, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key, competition
  ),
  changes as (
    select
      coalesce(old.player_key, current.player_key) as player_key,
      coalesce(old.competition, current.competition) as competition,
      coalesce(old.total_points, 0) as previous_points,
      coalesce(current.total_points, 0) as new_points
    from old_competitions as old
    full join current_competitions as current
      on current.player_key = old.player_key
      and current.competition = old.competition
    where old.total_points is distinct from current.total_points
  ),
  events as (
    select
      player_key,
      jsonb_agg(
        jsonb_build_object(
          'competition', competition,
          'previous_points', previous_points,
          'new_points', new_points,
          'points_gained', new_points - previous_points
        )
        order by competition
      ) as changed_competitions
    from changes
    group by player_key
  )
  insert into public.stats_activity (
    player_key,
    activity_type,
    previous_value,
    new_value,
    previous_points,
    new_points,
    points_gained,
    previous_rank,
    new_rank,
    previous_level,
    new_level,
    changed_competitions
  )
  select
    coalesce(old.player_key, current.player_key),
    'stats_update',
    coalesce(old.rank, 0),
    coalesce(current.rank, 0),
    coalesce(old.total_points, 0),
    coalesce(current.total_points, 0),
    coalesce(current.total_points, 0) - coalesce(old.total_points, 0),
    old.rank,
    current.rank,
    old.level,
    current.level,
    coalesce(events.changed_competitions, '[]'::jsonb)
  from old_summaries as old
  full join current_summaries as current
    on current.player_key = old.player_key
  left join events
    on events.player_key = coalesce(old.player_key, current.player_key)
  where coalesce(current.total_points, 0) > coalesce(old.total_points, 0)
     or (
       old.level is not null
       and current.level is not null
       and current.level > old.level
     )
     or exists (
       select 1
       from jsonb_array_elements(
         coalesce(events.changed_competitions, '[]'::jsonb)
       ) as event(value)
       where coalesce((event.value ->> 'points_gained')::numeric, 0) > 0
     );

  return updated_players;
end;
$$;

revoke all on function public.community_points_rebuild(jsonb, jsonb, jsonb) from public, anon, authenticated;

grant execute on function public.community_points_rebuild(jsonb, jsonb, jsonb) to authenticated;
