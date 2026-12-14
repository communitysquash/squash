-- Store the current season's LeagueMaster player totals separately from
-- spreadsheet-based competition results and Community Points.

create table public.team_match_stats (
  season text not null check (season ~ '^[0-9]{4}/[0-9]{2,4}$'),
  source_player_id text not null check (source_player_id ~ '^[0-9]+$'),
  player_key text not null,
  player_name text not null,
  matches_played integer not null check (matches_played >= 0),
  matches_won integer not null check (matches_won >= 0),
  games_won integer not null check (games_won >= 0),
  highest_team integer check (highest_team >= 1),
  refreshed_at timestamptz not null default now(),
  primary key (season, source_player_id),
  check (matches_won <= matches_played)
);

alter table public.team_match_stats enable row level security;
revoke all on public.team_match_stats from public, anon, authenticated;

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
  stats.refreshed_at
from public.team_match_stats as stats
left join public.member_profiles as member
  on member.player_key = stats.player_key;

revoke all on public.member_team_stats from public, anon;
grant select on public.member_team_stats to authenticated;

create or replace function public.admin_replace_team_stats(
  target_season text,
  team_rows jsonb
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
  if jsonb_typeof(team_rows) is distinct from 'array'
    or jsonb_array_length(team_rows) < 1
    or jsonb_array_length(team_rows) > 5000 then
    raise exception 'Team stats must contain between 1 and 5000 players';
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
  return saved_count;
end;
$$;

revoke all on function public.admin_replace_team_stats(text, jsonb)
  from public, anon, authenticated;
grant execute on function public.admin_replace_team_stats(text, jsonb)
  to authenticated;
