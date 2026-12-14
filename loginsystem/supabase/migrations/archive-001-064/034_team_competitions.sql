-- Separate team-result snapshots by competition while keeping old rows as Main.

alter table public.team_match_stats
  add column competition_id text not null default 'main'
  check (competition_id in ('main', 'ladies', 'racketball'));

alter table public.team_player_match_stats
  add column competition_id text not null default 'main'
  check (competition_id in ('main', 'ladies', 'racketball'));

alter table public.team_player_match_stats
  drop constraint team_player_match_stats_season_source_player_id_fkey;
alter table public.team_player_match_stats
  drop constraint team_player_match_stats_pkey;
alter table public.team_match_stats
  drop constraint team_match_stats_pkey;

alter table public.team_match_stats
  add primary key (competition_id, season, source_player_id);
alter table public.team_player_match_stats
  add primary key (competition_id, season, source_player_id, fixture_id);
alter table public.team_player_match_stats
  add constraint team_player_match_stats_competition_season_player_fkey
  foreign key (competition_id, season, source_player_id)
  references public.team_match_stats (competition_id, season, source_player_id)
  on delete cascade;

create or replace view public.member_team_stats
with (security_invoker = false)
as
select
  stats.season,
  case
    when coalesce(member.share_competition_stats, true) then stats.player_name
    else 'Anonymous player'
  end as player_name,
  case
    when coalesce(member.share_competition_stats, true) then stats.player_key
    else null
  end as player_key,
  stats.matches_played,
  stats.matches_won,
  stats.games_won,
  stats.highest_team,
  stats.refreshed_at,
  stats.competition_id
from public.team_match_stats as stats
left join public.member_profiles as member
  on member.player_key = stats.player_key;

create or replace view public.member_team_player_match_stats
with (security_invoker = false)
as
select
  match_stats.season,
  case
    when coalesce(member.share_competition_stats, true) then team_stats.player_name
    else 'Anonymous player'
  end as player_name,
  case
    when coalesce(member.share_competition_stats, true) then team_stats.player_key
    else null
  end as player_key,
  match_stats.fixture_id,
  match_stats.played_on,
  match_stats.opponent_name,
  match_stats.team_number,
  match_stats.team_name,
  match_stats.opponent_team_number,
  match_stats.opponent_team_name,
  match_stats.division_name,
  match_stats.division_number,
  match_stats.string_position,
  match_stats.result,
  match_stats.games_won,
  match_stats.games_lost,
  match_stats.refreshed_at,
  match_stats.competition_id
from public.team_player_match_stats as match_stats
join public.team_match_stats as team_stats
  on team_stats.competition_id = match_stats.competition_id
  and team_stats.season = match_stats.season
  and team_stats.source_player_id = match_stats.source_player_id
left join public.member_profiles as member
  on member.player_key = team_stats.player_key;

create or replace function public.admin_replace_team_stats_for_competition(
  target_competition text,
  target_season text,
  team_rows jsonb,
  match_rows jsonb
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  saved_count integer;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;
  if target_competition is null
    or target_competition not in ('main', 'ladies', 'racketball') then
    raise exception 'Team stats competition is invalid';
  end if;
  if target_season is null or target_season !~ '^[0-9]{4}/[0-9]{2,4}$' then
    raise exception 'Team stats season is invalid';
  end if;
  if jsonb_typeof(team_rows) is distinct from 'array' then
    raise exception 'Team stats must be supplied as an array';
  end if;
  if jsonb_array_length(team_rows) > 5000 then
    raise exception 'Team stats must contain no more than 5000 players';
  end if;
  if jsonb_typeof(match_rows) is distinct from 'array' then
    raise exception 'Team match details must be supplied as an array';
  end if;
  if jsonb_array_length(match_rows) > 50000 then
    raise exception 'Team match details must contain no more than 50000 records';
  end if;
  if exists (
    select 1
    from jsonb_to_recordset(team_rows) as imported(
      source_player_id text,
      player_key text,
      player_name text,
      matches_played integer,
      matches_won integer,
      games_won integer,
      highest_team integer
    )
    where imported.source_player_id is null
      or imported.source_player_id !~ '^[0-9]+$'
      or imported.player_key is null
      or imported.player_name is null
      or btrim(imported.player_name) = ''
      or imported.matches_played is null
      or imported.matches_played < 0
      or imported.matches_won is null
      or imported.matches_won < 0
      or imported.matches_won > imported.matches_played
      or imported.games_won is null
      or imported.games_won < 0
      or (imported.highest_team is not null and imported.highest_team < 1)
  ) then
    raise exception 'Team stats contain invalid player results';
  end if;
  if (
    select count(*) <> count(distinct imported.source_player_id)
    from jsonb_to_recordset(team_rows) as imported(source_player_id text)
  ) then
    raise exception 'Team stats contain duplicate player records';
  end if;
  if exists (
    select 1
    from jsonb_to_recordset(match_rows) as imported(
      source_player_id text,
      fixture_id text,
      played_on text,
      opponent_name text,
      team_number integer,
      team_name text,
      opponent_team_number integer,
      opponent_team_name text,
      division_name text,
      division_number integer,
      string_position integer,
      result text,
      games_won integer,
      games_lost integer
    )
    where imported.source_player_id is null
      or imported.source_player_id !~ '^[0-9]+$'
      or imported.fixture_id is null
      or imported.fixture_id !~ '^[0-9]+$'
      or imported.played_on is null
      or imported.played_on !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
      or imported.opponent_name is null
      or btrim(imported.opponent_name) = ''
      or imported.team_number is null
      or imported.team_number < 1
      or imported.team_name is null
      or btrim(imported.team_name) = ''
      or (imported.opponent_team_number is not null and imported.opponent_team_number < 1)
      or imported.opponent_team_name is null
      or btrim(imported.opponent_team_name) = ''
      or imported.division_name is null
      or btrim(imported.division_name) = ''
      or (imported.division_number is not null and imported.division_number < 1)
      or imported.string_position is null
      or imported.string_position < 1
      or (imported.result is not null and imported.result not in ('Won', 'Lost', 'Draw'))
      or (imported.games_won is not null and imported.games_won < 0)
      or (imported.games_lost is not null and imported.games_lost < 0)
      or not exists (
        select 1
        from jsonb_to_recordset(team_rows) as team(source_player_id text)
        where team.source_player_id = imported.source_player_id
      )
  ) then
    raise exception 'Team match details contain invalid or unmatched player results';
  end if;
  if (
    select count(*) <> count(distinct (imported.source_player_id, imported.fixture_id))
    from jsonb_to_recordset(match_rows) as imported(
      source_player_id text,
      fixture_id text
    )
  ) then
    raise exception 'Team match details contain duplicate fixtures';
  end if;

  create temporary table previous_team_match_details
  on commit drop
  as
  select *
  from public.team_player_match_stats
  where competition_id = target_competition
    and season = target_season;

  delete from public.team_match_stats
  where competition_id = target_competition
    and season = target_season;

  insert into public.team_match_stats (
    competition_id,
    season,
    source_player_id,
    player_key,
    player_name,
    matches_played,
    matches_won,
    games_won,
    highest_team
  )
  select
    target_competition,
    target_season,
    imported.source_player_id,
    imported.player_key,
    imported.player_name,
    imported.matches_played,
    imported.matches_won,
    imported.games_won,
    imported.highest_team
  from jsonb_to_recordset(team_rows) as imported(
    source_player_id text,
    player_key text,
    player_name text,
    matches_played integer,
    matches_won integer,
    games_won integer,
    highest_team integer
  );
  get diagnostics saved_count = row_count;

  insert into public.team_player_match_stats (
    competition_id,
    season,
    source_player_id,
    fixture_id,
    played_on,
    opponent_name,
    team_number,
    team_name,
    opponent_team_number,
    opponent_team_name,
    division_name,
    division_number,
    string_position,
    result,
    games_won,
    games_lost
  )
  select
    target_competition,
    target_season,
    imported.source_player_id,
    imported.fixture_id,
    imported.played_on::date,
    imported.opponent_name,
    imported.team_number,
    imported.team_name,
    imported.opponent_team_number,
    imported.opponent_team_name,
    imported.division_name,
    imported.division_number,
    imported.string_position,
    imported.result,
    imported.games_won,
    imported.games_lost
  from jsonb_to_recordset(match_rows) as imported(
    source_player_id text,
    fixture_id text,
    played_on text,
    opponent_name text,
    team_number integer,
    team_name text,
    opponent_team_number integer,
    opponent_team_name text,
    division_name text,
    division_number integer,
    string_position integer,
    result text,
    games_won integer,
    games_lost integer
  );

  with changed_matches as (
    select current_match.*
    from public.team_player_match_stats as current_match
    left join pg_temp.previous_team_match_details as previous_match
      on previous_match.competition_id = current_match.competition_id
      and previous_match.season = current_match.season
      and previous_match.source_player_id = current_match.source_player_id
      and previous_match.fixture_id = current_match.fixture_id
    where current_match.competition_id = target_competition
      and current_match.season = target_season
      and (
        previous_match.fixture_id is null
        or row(
          previous_match.played_on,
          previous_match.opponent_name,
          previous_match.team_number,
          previous_match.team_name,
          previous_match.opponent_team_number,
          previous_match.opponent_team_name,
          previous_match.division_name,
          previous_match.division_number,
          previous_match.string_position,
          previous_match.result,
          previous_match.games_won,
          previous_match.games_lost
        ) is distinct from row(
          current_match.played_on,
          current_match.opponent_name,
          current_match.team_number,
          current_match.team_name,
          current_match.opponent_team_number,
          current_match.opponent_team_name,
          current_match.division_name,
          current_match.division_number,
          current_match.string_position,
          current_match.result,
          current_match.games_won,
          current_match.games_lost
        )
      )
  ),
  player_updates as (
    select
      team.player_key,
      jsonb_agg(
        jsonb_build_object(
          'played_on', changed.played_on,
          'opponent_name', changed.opponent_name,
          'team_name', changed.team_name,
          'team_number', changed.team_number,
          'opponent_team_name', changed.opponent_team_name,
          'opponent_team_number', changed.opponent_team_number,
          'division_name', changed.division_name,
          'division_number', changed.division_number,
          'string_position', changed.string_position,
          'result', changed.result,
          'games_won', changed.games_won,
          'games_lost', changed.games_lost
        )
        order by changed.played_on, changed.fixture_id
      ) as match_updates
    from changed_matches as changed
    join public.team_match_stats as team
      on team.competition_id = changed.competition_id
      and team.season = changed.season
      and team.source_player_id = changed.source_player_id
    group by team.player_key
  )
  insert into public.stats_activity (
    player_key,
    activity_type,
    previous_value,
    new_value,
    changed_competitions
  )
  select
    updates.player_key,
    'stats_update',
    0,
    0,
    jsonb_build_array(
      jsonb_build_object(
        'competition',
          case target_competition
            when 'main' then 'teams'
            when 'ladies' then 'ladies_teams'
            else 'racketball_teams'
          end,
        'season', target_season,
        'team_matches', updates.match_updates
      )
    )
  from player_updates as updates
  where jsonb_array_length(updates.match_updates) > 0;

  return saved_count;
end;
$$;

create or replace function public.admin_replace_team_stats(
  target_season text,
  team_rows jsonb,
  match_rows jsonb
)
returns integer
language sql
security definer
set search_path = ''
as $$
  select public.admin_replace_team_stats_for_competition(
    'main',
    target_season,
    team_rows,
    match_rows
  );
$$;

revoke all on function public.admin_replace_team_stats_for_competition(text, text, jsonb, jsonb)
  from public, anon, authenticated;
grant execute on function public.admin_replace_team_stats_for_competition(text, text, jsonb, jsonb)
  to authenticated;
revoke all on function public.admin_replace_team_stats(text, jsonb, jsonb)
  from public, anon, authenticated;
grant execute on function public.admin_replace_team_stats(text, jsonb, jsonb)
  to authenticated;
