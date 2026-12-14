-- Keep individual LeagueMaster appearances separately from the Teams summary.

create table public.team_player_match_stats (
  season text not null,
  source_player_id text not null,
  fixture_id text not null check (fixture_id ~ '^[0-9]+$'),
  played_on date not null,
  opponent_name text not null check (btrim(opponent_name) <> ''),
  team_number integer not null check (team_number >= 1),
  team_name text not null check (btrim(team_name) <> ''),
  opponent_team_number integer check (opponent_team_number >= 1),
  opponent_team_name text not null check (btrim(opponent_team_name) <> ''),
  division_name text not null check (btrim(division_name) <> ''),
  division_number integer check (division_number >= 1),
  string_position integer not null check (string_position >= 1),
  result text check (result in ('Won', 'Lost', 'Draw')),
  games_won integer check (games_won >= 0),
  games_lost integer check (games_lost >= 0),
  refreshed_at timestamptz not null default now(),
  primary key (season, source_player_id, fixture_id),
  foreign key (season, source_player_id)
    references public.team_match_stats (season, source_player_id)
    on delete cascade
);

alter table public.team_player_match_stats enable row level security;
revoke all on public.team_player_match_stats from public, anon, authenticated;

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
  match_stats.refreshed_at
from public.team_player_match_stats as match_stats
join public.team_match_stats as team_stats
  on team_stats.season = match_stats.season
  and team_stats.source_player_id = match_stats.source_player_id
left join public.member_profiles as member
  on member.player_key = team_stats.player_key;

revoke all on public.member_team_player_match_stats from public, anon;
grant select on public.member_team_player_match_stats to authenticated;

drop function public.admin_replace_team_stats(text, jsonb);

create function public.admin_replace_team_stats(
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
  if target_season is null or target_season !~ '^[0-9]{4}/[0-9]{2,4}$' then
    raise exception 'Team stats season is invalid';
  end if;
  if jsonb_typeof(team_rows) is distinct from 'array' then
    raise exception 'Team stats must be supplied as an array';
  end if;
  if jsonb_array_length(team_rows) < 1 or jsonb_array_length(team_rows) > 5000 then
    raise exception 'Team stats must contain between 1 and 5000 players';
  end if;
  if jsonb_typeof(match_rows) is distinct from 'array' then
    raise exception 'Team match details must be supplied as an array';
  end if;
  if jsonb_array_length(match_rows) > 50000 then
    raise exception 'Team match details exceed the allowed limit';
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

  delete from public.team_match_stats
  where season = target_season;

  insert into public.team_match_stats (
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

  return saved_count;
end;
$$;

revoke all on function public.admin_replace_team_stats(text, jsonb, jsonb)
  from public, anon, authenticated;
grant execute on function public.admin_replace_team_stats(text, jsonb, jsonb)
  to authenticated;
