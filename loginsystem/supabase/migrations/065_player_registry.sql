-- Player registry, stage 1 (migration 065). See docs/player-registry.md.
--
--   community_players          one row per real person: unique canonical
--                              player_key + registry display name, and a
--                              provisional flag for names first seen in an
--                              import/scrape that nobody has confirmed yet.
--   community_player_source_ids  external IDs (LeagueMaster per club)
--                              bound to a canonical player.
--
-- Writes to competition_stats / team_match_stats are canonicalised in
-- order: LeagueMaster source ID, then name alias, then registry display
-- name; unknown keys auto-register as provisional. Seeded from existing
-- data: every resolved player key, and every (club, source_player_id)
-- already in team_match_stats. No points maths changes.

create table public.community_players (
  player_key text primary key check (player_key <> ''),
  display_name text not null check (btrim(display_name) <> ''),
  provisional boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.community_players enable row level security;
revoke all on public.community_players from public, anon, authenticated;

create table public.community_player_source_ids (
  source_system text not null,
  club_id text not null default '',
  source_player_id text not null check (source_player_id <> ''),
  player_key text not null references public.community_players (player_key),
  primary key (source_system, club_id, source_player_id)
);

alter table public.community_player_source_ids enable row level security;
revoke all on public.community_player_source_ids from public, anon, authenticated;

insert into public.community_players (player_key, display_name, provisional)
select
  known.resolved_key,
  coalesce(
    (
      select names.player_name
      from (
        select player_key, player_name from public.competition_stats
        union all
        select player_key, player_name from public.team_match_stats
      ) as names
      where public.community_resolve_player_key(names.player_key) = known.resolved_key
      group by names.player_name
      order by count(*) desc, names.player_name
      limit 1
    ),
    known.resolved_key
  ),
  false
from (
  select distinct
    public.community_resolve_player_key(keys.player_key) as resolved_key
  from (
    select player_key from public.competition_stats
    union
    select player_key from public.team_match_stats
  ) as keys
  where keys.player_key is not null and keys.player_key <> ''
) as known
where known.resolved_key is not null and known.resolved_key <> ''
on conflict (player_key) do nothing;

insert into public.community_player_source_ids (
  source_system,
  club_id,
  source_player_id,
  player_key
)
select distinct on (team.club_id, team.source_player_id)
  'leaguemaster',
  team.club_id,
  team.source_player_id,
  public.community_resolve_player_key(team.player_key)
from public.team_match_stats as team
where team.source_player_id is not null
  and team.source_player_id <> ''
order by team.club_id, team.source_player_id, team.player_key
on conflict (source_system, club_id, source_player_id) do nothing;

create or replace function public.community_canonicalize_player_result()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  source_player_id_value text := to_jsonb(new) ->> 'source_player_id';
  club_id_value text := to_jsonb(new) ->> 'club_id';
  canonical_key text;
  canonical_name text;
  registry_name text;
  display_name_value text;
begin
  if new.player_key is null or new.player_key = '' then
    return new;
  end if;

  -- 1. LeagueMaster source ID (team rows only).
  if source_player_id_value is not null and source_player_id_value <> '' then
    select source.player_key
    into canonical_key
    from public.community_player_source_ids as source
    where source.source_system = 'leaguemaster'
      and source.source_player_id = source_player_id_value
      and (source.club_id = coalesce(club_id_value, '') or source.club_id = '')
    order by (source.club_id = coalesce(club_id_value, '')) desc
    limit 1;
  end if;

  -- 2. Name alias.
  if canonical_key is null then
    select alias.canonical_player_key, alias.canonical_player_name
    into canonical_key, canonical_name
    from public.community_player_aliases as alias
    where alias.alias_player_key = new.player_key;
  end if;

  if canonical_key is not null then
    new.player_key := canonical_key;
  end if;

  -- 3. Registry display name wins.
  select players.display_name
  into registry_name
  from public.community_players as players
  where players.player_key = new.player_key;

  display_name_value := coalesce(registry_name, canonical_name, new.player_name);
  if display_name_value is not null and btrim(display_name_value) <> '' then
    new.player_name := display_name_value;
  end if;

  -- 4. Auto-register unknown players as provisional (mapped players are
  -- confirmed by the mapping itself).
  if registry_name is null then
    insert into public.community_players (player_key, display_name, provisional)
    values (
      new.player_key,
      coalesce(display_name_value, new.player_key),
      canonical_key is null
    )
    on conflict (player_key) do nothing;
  end if;

  return new;
end;
$$;

revoke all on function public.community_canonicalize_player_result()
  from public, anon, authenticated;
