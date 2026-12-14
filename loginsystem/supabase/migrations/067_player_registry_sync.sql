-- Player registry sync from the Players tab (migration 067). See
-- docs/player-registry.md.
--
-- admin_sync_player_registry upserts the canonical players, name aliases
-- and LeagueMaster source IDs parsed from the Players tab by the rules
-- spreadsheet sync. It only ever adds/updates rows — removing a sheet row
-- never deletes a mapping (removals stay a deliberate Admin action).
-- Synced players are confirmed (provisional = false).

create or replace function public.admin_sync_player_registry(
  registry_payload jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  player_count integer := 0;
  alias_count integer := 0;
  source_id_count integer := 0;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;

  if jsonb_typeof(registry_payload) is distinct from 'object'
    or jsonb_typeof(registry_payload -> 'players') is distinct from 'array'
    or jsonb_typeof(registry_payload -> 'aliases') is distinct from 'array'
    or jsonb_typeof(registry_payload -> 'source_ids') is distinct from 'array' then
    raise exception 'Player registry payload is invalid';
  end if;

  insert into public.community_players (player_key, display_name, provisional, updated_at)
  select
    player_row.value ->> 'player_key',
    player_row.value ->> 'display_name',
    false,
    now()
  from jsonb_array_elements(registry_payload -> 'players') as player_row(value)
  where player_row.value ->> 'player_key' is not null
    and btrim(player_row.value ->> 'player_key') <> ''
    and player_row.value ->> 'display_name' is not null
    and btrim(player_row.value ->> 'display_name') <> ''
  on conflict (player_key) do update
  set
    display_name = excluded.display_name,
    provisional = false,
    updated_at = now();
  get diagnostics player_count = row_count;

  insert into public.community_player_aliases (
    alias_player_key,
    canonical_player_key,
    canonical_player_name,
    merged_by,
    merged_at
  )
  select
    alias_row.value ->> 'alias_player_key',
    alias_row.value ->> 'canonical_player_key',
    alias_row.value ->> 'canonical_player_name',
    (select auth.uid()),
    now()
  from jsonb_array_elements(registry_payload -> 'aliases') as alias_row(value)
  where alias_row.value ->> 'alias_player_key' is not null
    and btrim(alias_row.value ->> 'alias_player_key') <> ''
    and alias_row.value ->> 'canonical_player_key' is not null
    and btrim(alias_row.value ->> 'canonical_player_key') <> ''
    and alias_row.value ->> 'canonical_player_key'
      <> alias_row.value ->> 'alias_player_key'
    and exists (
      select 1
      from public.community_players as players
      where players.player_key = alias_row.value ->> 'canonical_player_key'
    )
  on conflict (alias_player_key) do update
  set
    canonical_player_key = excluded.canonical_player_key,
    canonical_player_name = excluded.canonical_player_name,
    merged_by = excluded.merged_by,
    merged_at = now();
  get diagnostics alias_count = row_count;

  if exists (
    select 1
    from jsonb_array_elements(registry_payload -> 'source_ids') as source_row(value)
    where coalesce(source_row.value ->> 'club_id', '') <> ''
      and not exists (
        select 1
        from public.clubs as club
        where club.club_id = source_row.value ->> 'club_id'
      )
  ) then
    raise exception 'A LeagueMaster club in the Players tab is not a known club';
  end if;

  insert into public.community_player_source_ids (
    source_system,
    club_id,
    source_player_id,
    player_key
  )
  select
    'leaguemaster',
    coalesce(nullif(source_row.value ->> 'club_id', ''), ''),
    source_row.value ->> 'source_player_id',
    source_row.value ->> 'player_key'
  from jsonb_array_elements(registry_payload -> 'source_ids') as source_row(value)
  where source_row.value ->> 'source_player_id' is not null
    and btrim(source_row.value ->> 'source_player_id') <> ''
    and source_row.value ->> 'player_key' is not null
    and btrim(source_row.value ->> 'player_key') <> ''
    and exists (
      select 1
      from public.community_players as players
      where players.player_key = source_row.value ->> 'player_key'
    )
  on conflict (source_system, club_id, source_player_id) do update
  set player_key = excluded.player_key;
  get diagnostics source_id_count = row_count;

  return jsonb_build_object(
    'player_count', player_count,
    'alias_count', alias_count,
    'source_id_count', source_id_count
  );
end;
$$;

revoke all on function public.admin_sync_player_registry(jsonb)
  from public, anon, authenticated;
grant execute on function public.admin_sync_player_registry(jsonb)
  to authenticated;
