-- Club buckets for team results (migration 054).
--
-- First club-layer step (see docs/club-layering.md): team results are
-- scraped for more than one club. Lee matches put points in the Lee
-- bucket; Abshot matches put points in the Abshot bucket. Combined
-- Community Points totals are unchanged (they sum every bucket).
--
--   clubs               — the clubs whose team results we hold
--                         (LeagueMaster club ids for the scraper).
--   club_player_links   — automatic player affiliation: created when a
--                         player first appears for a club, updated while
--                         they keep playing. Never manually removed.
--   team_match_stats / team_player_match_stats / competition_stats
--                       — gain club_id (the bucket). Existing rows are
--                         Lee, as before.
--
-- admin_replace_team_stats_for_competition gains a target_club_id
-- parameter; the old four-argument form is dropped. The existing
-- admin_replace_team_stats wrapper keeps working as Lee Main.

create table if not exists public.clubs (
  club_id text primary key,
  display_name text not null,
  league_master_club_id integer unique,
  created_at timestamptz not null default now()
);

insert into public.clubs (club_id, display_name, league_master_club_id) values
  ('lee', 'Lee-On-Solent', 4),
  ('abshot', 'Abshot', 9)
on conflict (club_id) do update
set
  display_name = excluded.display_name,
  league_master_club_id = excluded.league_master_club_id;

alter table public.clubs enable row level security;
revoke all on public.clubs from public, anon, authenticated;
grant select on public.clubs to anon, authenticated;

drop policy if exists clubs_public_read on public.clubs;
create policy clubs_public_read
  on public.clubs
  for select
  to anon, authenticated
  using (true);

create table if not exists public.club_player_links (
  club_id text not null references public.clubs (club_id),
  player_key text not null,
  user_id uuid references public.member_profiles (user_id) on delete set null,
  first_seen_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  primary key (club_id, player_key)
);

alter table public.club_player_links enable row level security;
revoke all on public.club_player_links from public, anon, authenticated;
grant select on public.club_player_links to authenticated;

drop policy if exists club_player_links_own_read
  on public.club_player_links;
create policy club_player_links_own_read
  on public.club_player_links
  for select
  to authenticated
  using (
    user_id = (select auth.uid())
    or (select public.is_member_admin())
  );

alter table public.team_match_stats
  add column if not exists club_id text not null default 'lee'
    references public.clubs (club_id);
alter table public.team_player_match_stats
  add column if not exists club_id text not null default 'lee'
    references public.clubs (club_id);
alter table public.competition_stats
  add column if not exists club_id text not null default 'lee'
    references public.clubs (club_id);

alter table public.team_player_match_stats
  drop constraint if exists team_player_match_stats_club_competition_season_player_fkey;
alter table public.team_player_match_stats
  drop constraint if exists team_player_match_stats_competition_season_player_fkey;
alter table public.team_player_match_stats
  drop constraint if exists team_player_match_stats_pkey;
alter table public.team_match_stats
  drop constraint if exists team_match_stats_pkey;

alter table public.team_match_stats
  add primary key (club_id, competition_id, season, source_player_id);
alter table public.team_player_match_stats
  add primary key (club_id, competition_id, season, source_player_id, fixture_id);
alter table public.team_player_match_stats
  add constraint team_player_match_stats_club_competition_season_player_fkey
  foreign key (club_id, competition_id, season, source_player_id)
  references public.team_match_stats (club_id, competition_id, season, source_player_id)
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
  stats.competition_id,
  stats.club_id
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
  match_stats.competition_id,
  match_stats.club_id
from public.team_player_match_stats as match_stats
join public.team_match_stats as team_stats
  on team_stats.club_id = match_stats.club_id
  and team_stats.competition_id = match_stats.competition_id
  and team_stats.season = match_stats.season
  and team_stats.source_player_id = match_stats.source_player_id
left join public.member_profiles as member
  on member.player_key = team_stats.player_key;

-- Existing players are affiliated with Lee, the club they played for.
insert into public.club_player_links (
  club_id,
  player_key,
  user_id,
  first_seen_at,
  last_seen_at
)
select
  'lee',
  known.player_key,
  profile.user_id,
  now(),
  now()
from (
  select player_key from public.competition_stats
  union
  select player_key from public.team_match_stats
) as known
left join public.member_profiles as profile
  on profile.player_key = known.player_key
on conflict (club_id, player_key) do nothing;

-- The Lee-only wrapper depends on the old four-argument function, so
-- it must be dropped first; it is recreated below with the new call.
drop function if exists public.admin_replace_team_stats(text, jsonb, jsonb);
drop function if exists public.admin_replace_team_stats_for_competition(text, text, jsonb, jsonb);


create or replace function public.admin_replace_team_stats_for_competition(
  target_club_id text,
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
  if target_club_id is null or not exists (
    select 1 from public.clubs where club_id = target_club_id
  ) then
    raise exception 'Team stats club is invalid';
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
  where club_id = target_club_id
    and competition_id = target_competition
    and season = target_season;

  delete from public.team_match_stats
  where club_id = target_club_id
    and competition_id = target_competition
    and season = target_season;

  insert into public.team_match_stats (
    club_id,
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
    target_club_id,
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
    club_id,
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
    target_club_id,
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
      on previous_match.club_id = current_match.club_id
      and previous_match.competition_id = current_match.competition_id
      and previous_match.season = current_match.season
      and previous_match.source_player_id = current_match.source_player_id
      and previous_match.fixture_id = current_match.fixture_id
    where current_match.club_id = target_club_id
      and current_match.competition_id = target_competition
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
      on team.club_id = changed.club_id
      and team.competition_id = changed.competition_id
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
        'club_id', target_club_id,
        'season', target_season,
        'team_matches', updates.match_updates
      )
    )
  from player_updates as updates
  where jsonb_array_length(updates.match_updates) > 0;

  insert into public.club_player_links (
    club_id,
    player_key,
    user_id,
    first_seen_at,
    last_seen_at
  )
  select
    target_club_id,
    imported.player_key,
    profile.user_id,
    now(),
    now()
  from jsonb_to_recordset(team_rows) as imported(player_key text)
  left join lateral (
    select member.user_id
    from public.member_profiles as member
    where member.player_key = imported.player_key
    order by member.display_name nulls last
    limit 1
  ) as profile on true
  on conflict (club_id, player_key) do update
  set
    last_seen_at = now(),
    user_id = coalesce(public.club_player_links.user_id, excluded.user_id);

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
    'lee',
    'main',
    target_season,
    team_rows,
    match_rows
  );
$$;

revoke all on function public.admin_replace_team_stats_for_competition(text, text, text, jsonb, jsonb)
  from public, anon, authenticated;
grant execute on function public.admin_replace_team_stats_for_competition(text, text, text, jsonb, jsonb)
  to authenticated;
revoke all on function public.admin_replace_team_stats(text, jsonb, jsonb)
  from public, anon, authenticated;
grant execute on function public.admin_replace_team_stats(text, jsonb, jsonb)
  to authenticated;

-- Points rebuild with club buckets for team competitions (from
-- migration 049, changed only in the team-stats insert): Lee team
-- matches rebuild into Lee-bucket competition_stats rows and Abshot
-- matches into Abshot-bucket rows. Combined player summaries are
-- unchanged: they sum every bucket.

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
