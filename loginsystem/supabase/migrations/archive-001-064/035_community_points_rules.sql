-- Keep Community Points rules editable in Google Sheets and calculate awards in SQL.

create table public.community_points_rules (
  singleton boolean primary key default true check (singleton),
  rules jsonb not null,
  updated_at timestamptz not null default now()
);

alter table public.community_points_rules enable row level security;
revoke all on public.community_points_rules from public, anon, authenticated;

insert into public.community_points_rules (singleton, rules)
values (
  true,
  '{
    "rounding": "floor",
    "competitions": {
      "peteroberts": {
        "win_match": 5,
        "weekly_wins": 20,
        "weekly_runner_up": 10,
        "weeks_played": 2,
        "season_placements": {"1": 250, "2": 100, "3": 75, "4": 60, "5": 50},
        "season_ranges": [
          {"minimum": 6, "maximum": 10, "points": 25},
          {"minimum": 11, "maximum": 25, "points": 10},
          {"minimum": 26, "maximum": 50, "points": 5}
        ]
      },
      "juniorclubnight": {
        "each_week_played": 1,
        "each_point": 1.5,
        "season_placements": {"1": 100, "2": 80, "3": 60, "4": 40, "5": 20}
      },
      "sltc": {
        "each_point": 3,
        "season_placements": {"1": 100, "2": 80, "3": 60, "4": 50}
      },
      "teams": {
        "matches_played": 1,
        "games_won": 1,
        "matches_won": 2,
        "team_multipliers": {"1": 10, "2": 7, "3": 5, "4": 3, "5": 2, "6": 1}
      },
      "racketballclubnight": {
        "each_point": 3,
        "season_placements": {"1": 100, "2": 80, "3": 60, "4": 50}
      },
      "boxleagues": {
        "seasons_played": 3,
        "matches_played": 1,
        "matches_won": 3,
        "league_points": 5,
        "league_championships": 100,
        "highest_league_bonus": {"1": 50, "2": 45, "3": 40, "4": 35, "5": 30, "6": 25, "7": 20, "8": 15, "9": 10}
      },
      "generationcup": {
        "each_point": 3,
        "season_placements": {"1": 100, "2": 80, "3": 60, "4": 50}
      }
    }
  }'::jsonb
)
on conflict (singleton) do nothing;

create or replace function public.community_points_get_rules()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select rules
  from public.community_points_rules
  where singleton = true
    and (select auth.uid()) is not null;
$$;

create or replace function public.community_points_json_number(
  source jsonb,
  key_name text
)
returns numeric
language sql
immutable
set search_path = ''
as $$
  select case
    when source ->> key_name ~ '^-?[0-9]+(\.[0-9]+)?$'
      then (source ->> key_name)::numeric
    else 0
  end;
$$;

create or replace function public.community_points_place_bonus(
  rules jsonb,
  competition_key text,
  place integer
)
returns numeric
language plpgsql
immutable
set search_path = ''
as $$
declare
  exact_bonus numeric;
  range_bonus numeric;
  placement_range jsonb;
begin
  if place < 1 then
    return 0;
  end if;

  if rules #>> array['competitions', competition_key, 'season_placements', place::text]
    ~ '^[0-9]+(\.[0-9]+)?$' then
    return (rules #>> array['competitions', competition_key, 'season_placements', place::text])::numeric;
  end if;

  for placement_range in
    select value
    from jsonb_array_elements(
      coalesce(rules #> array['competitions', competition_key, 'season_ranges'], '[]'::jsonb)
    )
  loop
    if place between (placement_range ->> 'minimum')::integer
      and (placement_range ->> 'maximum')::integer then
      range_bonus := public.community_points_json_number(placement_range, 'points');
      return coalesce(range_bonus, 0);
    end if;
  end loop;

  return 0;
end;
$$;

create or replace function public.community_points_for_result(
  competition_key text,
  details jsonb,
  rules jsonb
)
returns numeric
language plpgsql
immutable
set search_path = ''
as $$
declare
  rule_set jsonb := rules #> array['competitions', competition_key];
  place integer := public.community_points_json_number(details, 'place')::integer;
  result_points numeric := 0;
  high_box integer;
begin
  if competition_key = 'peteroberts' then
    result_points :=
      public.community_points_json_number(details, 'wins') * public.community_points_json_number(rule_set, 'win_match')
      + public.community_points_json_number(details, 'weeklyWins') * public.community_points_json_number(rule_set, 'weekly_wins')
      + public.community_points_json_number(details, 'runnersUp') * public.community_points_json_number(rule_set, 'weekly_runner_up')
      + public.community_points_json_number(details, 'weeks') * public.community_points_json_number(rule_set, 'weeks_played')
      + public.community_points_place_bonus(rules, competition_key, place);
  elsif competition_key = 'juniorclubnight' then
    result_points :=
      public.community_points_json_number(details, 'weeks') * public.community_points_json_number(rule_set, 'each_week_played')
      + public.community_points_json_number(details, 'score') * public.community_points_json_number(rule_set, 'each_point')
      + public.community_points_place_bonus(rules, competition_key, place);
  elsif competition_key = 'sltc' then
    result_points :=
      public.community_points_json_number(details, 'points') * public.community_points_json_number(rule_set, 'each_point')
      + public.community_points_place_bonus(rules, competition_key, place);
  elsif competition_key = 'racketballclubnight' then
    result_points :=
      public.community_points_json_number(details, 'score') * public.community_points_json_number(rule_set, 'each_point')
      + public.community_points_place_bonus(rules, competition_key, place);
  elsif competition_key = 'generationcup' then
    result_points :=
      public.community_points_json_number(details, 'score') * public.community_points_json_number(rule_set, 'each_point')
      + public.community_points_place_bonus(rules, competition_key, place);
  elsif competition_key = 'boxleagues' then
    high_box := public.community_points_json_number(details, 'highBox')::integer;
    result_points :=
      public.community_points_json_number(details, 'seasons') * public.community_points_json_number(rule_set, 'seasons_played')
      + public.community_points_json_number(details, 'played') * public.community_points_json_number(rule_set, 'matches_played')
      + public.community_points_json_number(details, 'won') * public.community_points_json_number(rule_set, 'matches_won')
      + public.community_points_json_number(details, 'points') * public.community_points_json_number(rule_set, 'league_points')
      + public.community_points_json_number(details, 'leagueChampions') * public.community_points_json_number(rule_set, 'league_championships')
      + public.community_points_json_number(
          rule_set -> 'highest_league_bonus',
          high_box::text
        );
  else
    raise exception 'Unsupported Community Points competition: %', competition_key;
  end if;

  return floor(result_points);
end;
$$;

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
  delete from public.competition_stats
  where competition in ('teams', 'ladies_teams', 'racketball_teams');

  insert into public.competition_stats (
    player_key,
    player_name,
    competition,
    season,
    points,
    details
  )
  select
    player.player_key,
    player.player_name,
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
    on player.competition_id = match_stats.competition_id
    and player.season = match_stats.season
    and player.source_player_id = match_stats.source_player_id
  cross join lateral (
    select rules #> array['competitions', 'teams'] as team_rules
  ) as configured
  group by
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
  where coalesce(current.total_points, 0) is distinct from coalesce(old.total_points, 0)
    or current.rank is distinct from old.rank
    or current.level is distinct from old.level
    or events.player_key is not null;

  return updated_players;
end;
$$;

create or replace function public.admin_recalculate_community_points()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  configured_rules jsonb;
  old_summaries jsonb;
  old_competition_totals jsonb;
  updated_players integer;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;
  select rules into configured_rules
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
  updated_players := public.community_points_rebuild(
    configured_rules,
    old_summaries,
    old_competition_totals
  );
  return updated_players;
end;
$$;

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

  delete from public.competition_stats
  where competition not in ('teams', 'ladies_teams', 'racketball_teams');

  insert into public.competition_stats (
    player_key,
    player_name,
    competition,
    season,
    points,
    details
  )
  select
    imported.player_key,
    imported.player_name,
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
  );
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

revoke all on function public.community_points_get_rules()
  from public, anon;
grant execute on function public.community_points_get_rules()
  to authenticated;
revoke all on function public.community_points_json_number(jsonb, text)
  from public, anon, authenticated;
revoke all on function public.community_points_place_bonus(jsonb, text, integer)
  from public, anon, authenticated;
revoke all on function public.community_points_for_result(text, jsonb, jsonb)
  from public, anon, authenticated;
revoke all on function public.community_points_rebuild(jsonb, jsonb, jsonb)
  from public, anon, authenticated;
revoke all on function public.admin_recalculate_community_points()
  from public, anon, authenticated;
grant execute on function public.admin_recalculate_community_points()
  to authenticated;
revoke all on function public.admin_import_community_points(jsonb, jsonb)
  from public, anon, authenticated;
grant execute on function public.admin_import_community_points(jsonb, jsonb)
  to authenticated;
