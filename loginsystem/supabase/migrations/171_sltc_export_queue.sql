-- SLTC-to-SquashLevels export queue (migration 171).
--
-- A review queue of canonical SLTC results (Sep 2026
-- onwards) waiting to be exported to SquashLevels:
-- community_sltc_export_queue holds one pending row per
-- canonical match with a payload snapshot built exactly as
-- the feed (145) sends it, maintained by trigger on every
-- canonical match write (corrections re-pend the fixture).
-- Site admins can mark fixtures exported from the queue
-- page; group admins/captains can view their own group's
-- pending rows. The feed endpoint itself (145) is unchanged
-- and still serves by its days window -- this queue is the
-- check-before-sending list. Run order: after 169.
--
-- A site admin can pause queueing (community_sltc_export_state):
-- while paused, canonical results are not added to the queue
-- (they remain safely in match scores). Resuming backfills
-- anything recorded during the pause and refreshes pending
-- payloads, so nothing is lost.

create table public.community_sltc_export_queue (
  fixture_id bigint primary key
    references public.community_sltc_match_scores (match_score_id)
    on delete cascade,
  match_date date not null,
  match_time time not null,
  player1_name text not null,
  player1_id text not null,
  player1_privacy boolean not null,
  player2_name text not null,
  player2_id text not null,
  player2_privacy boolean not null,
  results text not null,
  matchtype text not null,
  status text not null default 'pending'
    check (status in ('pending', 'exported')),
  queued_at timestamptz not null default now(),
  exported_at timestamptz
);

create table public.community_sltc_export_state (
  singleton boolean primary key default true check (singleton),
  paused boolean not null default false,
  updated_by uuid references auth.users (id),
  updated_at timestamptz not null default now()
);

insert into public.community_sltc_export_state (singleton, paused)
values (true, false)
on conflict (singleton) do nothing;

alter table public.community_sltc_export_state enable row level security;
revoke all on public.community_sltc_export_state from public, anon, authenticated;

alter table public.community_sltc_export_queue enable row level security;
revoke all on public.community_sltc_export_queue from public, anon, authenticated;

create function public.community_sync_sltc_export_queue()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  event_row record;
  payload record;
begin
  if new.mirror_of_id is not null or new.games is null then
    return new;
  end if;

  if exists (
    select 1 from public.community_sltc_export_state
    where singleton and paused
  ) then
    return new;
  end if;

  select * into event_row
  from public.community_sltc_events
  where event_id = new.event_id;
  if not found
     or event_row.starts_at < (timestamp '2026-09-01 00:00:00' at time zone 'Europe/London') then
    return new;
  end if;

  select
    (event_row.starts_at at time zone 'Europe/London')::date as match_date,
    (event_row.starts_at at time zone 'Europe/London')::time as match_time,
    coalesce(player1.display_name, new.player_name) as player1_name,
    coalesce(player1.player_key, (select alias.canonical_player_key from public.community_player_aliases as alias where alias.alias_player_key = lower(new.player_name)), lower(new.player_name)) as player1_id,
    not coalesce(player1.share_competition_stats, true) as player1_privacy,
    coalesce(player2.display_name, new.opponent_name) as player2_name,
    coalesce(player2.player_key, (select alias.canonical_player_key from public.community_player_aliases as alias where alias.alias_player_key = lower(new.opponent_name)), lower(new.opponent_name)) as player2_id,
    not coalesce(player2.share_competition_stats, true) as player2_privacy,
    (select string_agg((game_el ->> 'player') || '-' || (game_el ->> 'opponent'), ',' order by ordinality) from jsonb_array_elements(new.games) with ordinality as games(game_el, ordinality)) as results,
    btrim(event_row.title || ' ' || coalesce(event_row.season, '')) as matchtype
  into payload
  from (select 1) as dummy
  left join public.member_profiles as player1 on player1.user_id = new.player_user_id
  left join public.member_profiles as player2 on player2.user_id = new.opponent_user_id;

  insert into public.community_sltc_export_queue (
    fixture_id, match_date, match_time,
    player1_name, player1_id, player1_privacy,
    player2_name, player2_id, player2_privacy,
    results, matchtype, status, queued_at, exported_at
  ) values (
    new.match_score_id, payload.match_date, payload.match_time,
    payload.player1_name, payload.player1_id, payload.player1_privacy,
    payload.player2_name, payload.player2_id, payload.player2_privacy,
    payload.results, payload.matchtype, 'pending', now(), null
  )
  on conflict (fixture_id) do update
  set
    match_date = excluded.match_date,
    match_time = excluded.match_time,
    player1_name = excluded.player1_name,
    player1_id = excluded.player1_id,
    player1_privacy = excluded.player1_privacy,
    player2_name = excluded.player2_name,
    player2_id = excluded.player2_id,
    player2_privacy = excluded.player2_privacy,
    results = excluded.results,
    matchtype = excluded.matchtype,
    status = 'pending',
    queued_at = now(),
    exported_at = null;

  return new;
end;
$$;

drop trigger if exists community_sync_sltc_export_queue_trigger
  on public.community_sltc_match_scores;
create trigger community_sync_sltc_export_queue_trigger
  after insert or update of mirror_of_id, games, player_name,
    opponent_name, player_user_id, opponent_user_id, entry_id, event_id
  on public.community_sltc_match_scores
  for each row
  execute function public.community_sync_sltc_export_queue();

revoke all on function public.community_sync_sltc_export_queue()
  from public, anon, authenticated;

insert into public.community_sltc_export_queue (
  fixture_id, match_date, match_time,
  player1_name, player1_id, player1_privacy,
  player2_name, player2_id, player2_privacy,
  results, matchtype, status, queued_at
)
select
  scores.match_score_id,
  (events.starts_at at time zone 'Europe/London')::date,
  (events.starts_at at time zone 'Europe/London')::time,
  coalesce(player1.display_name, scores.player_name),
  coalesce(
    player1.player_key,
    (select alias.canonical_player_key
     from public.community_player_aliases as alias
     where alias.alias_player_key = lower(scores.player_name)),
    lower(scores.player_name)
  ),
  not coalesce(player1.share_competition_stats, true),
  coalesce(player2.display_name, scores.opponent_name),
  coalesce(
    player2.player_key,
    (select alias.canonical_player_key
     from public.community_player_aliases as alias
     where alias.alias_player_key = lower(scores.opponent_name)),
    lower(scores.opponent_name)
  ),
  not coalesce(player2.share_competition_stats, true),
  (
    select string_agg(
      (game_el ->> 'player') || '-' || (game_el ->> 'opponent'),
      ',' order by ordinality
    )
    from jsonb_array_elements(scores.games)
      with ordinality as games(game_el, ordinality)
  ),
  btrim(events.title || ' ' || coalesce(events.season, '')),
  'pending',
  coalesce(scores.updated_at, scores.created_at)
from public.community_sltc_match_scores as scores
join public.community_sltc_events as events
  on events.event_id = scores.event_id
left join public.member_profiles as player1
  on player1.user_id = scores.player_user_id
left join public.member_profiles as player2
  on player2.user_id = scores.opponent_user_id
where scores.mirror_of_id is null
  and scores.games is not null
  and events.starts_at >= (timestamp '2026-09-01 00:00:00' at time zone 'Europe/London')
on conflict (fixture_id) do nothing;

create function public.community_sltc_export_queue_list()
returns table (
  fixture_id bigint,
  match_date date,
  match_time time,
  player1_name text,
  player1_id text,
  player1_privacy boolean,
  player2_name text,
  player2_id text,
  player2_privacy boolean,
  results text,
  matchtype text,
  group_name text,
  queued_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required to view the export queue';
  end if;

  return query
  select
    queue.fixture_id,
    queue.match_date,
    queue.match_time,
    queue.player1_name,
    queue.player1_id,
    queue.player1_privacy,
    queue.player2_name,
    queue.player2_id,
    queue.player2_privacy,
    queue.results,
    queue.matchtype,
    coalesce(groups.name, entries.team_name),
    queue.queued_at
  from public.community_sltc_export_queue as queue
  join public.community_sltc_match_scores as scores
    on scores.match_score_id = queue.fixture_id
  join public.community_sltc_entries as entries
    on entries.entry_id = scores.entry_id
  left join public.community_groups as groups
    on groups.group_id = entries.group_id
  where queue.status = 'pending'
    and (
      public.is_member_admin()
      or (
        entries.group_id is not null
        and public.community_group_role(entries.group_id)
          in ('owner', 'admin', 'captain')
      )
    )
  order by queue.match_date, queue.fixture_id;
end;
$$;

create function public.community_admin_mark_sltc_exported(
  fixture_ids bigint[]
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  marked_count integer := 0;
begin
  if not public.is_member_admin() then
    raise exception 'Site admins only can mark results exported';
  end if;

  update public.community_sltc_export_queue
  set status = 'exported', exported_at = now()
  where fixture_id = any (coalesce(fixture_ids, '{}'::bigint[]))
    and status = 'pending';
  get diagnostics marked_count = row_count;

  return marked_count;
end;
$$;

revoke all on function public.community_sltc_export_queue_list()
  from public, anon, authenticated;
revoke all on function public.community_admin_mark_sltc_exported(bigint[])
  from public, anon, authenticated;

grant execute on function public.community_sltc_export_queue_list()
  to authenticated;
grant execute on function public.community_admin_mark_sltc_exported(bigint[])
  to authenticated;

create function public.community_sltc_export_paused()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (select paused from public.community_sltc_export_state where singleton),
    false
  );
$$;

create function public.community_admin_set_sltc_export_paused(
  paused boolean
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_member_admin() then
    raise exception 'Site admins only can pause the export queue';
  end if;

  insert into public.community_sltc_export_state (singleton, paused, updated_by, updated_at)
  values (true, paused, (select auth.uid()), now())
  on conflict (singleton) do update
    set paused = excluded.paused,
      updated_by = excluded.updated_by,
      updated_at = now();

  if paused then
    return true;
  end if;

  -- Resuming: add anything recorded while paused, refresh
  -- pending payloads, and re-pend exported fixtures whose
  -- match changed after they were exported.
  insert into public.community_sltc_export_queue (
    fixture_id, match_date, match_time,
    player1_name, player1_id, player1_privacy,
    player2_name, player2_id, player2_privacy,
    results, matchtype, status, queued_at
  )
  select
    scores.match_score_id,
    (events.starts_at at time zone 'Europe/London')::date,
    (events.starts_at at time zone 'Europe/London')::time,
    coalesce(player1.display_name, scores.player_name),
    coalesce(
      player1.player_key,
      (select alias.canonical_player_key
       from public.community_player_aliases as alias
       where alias.alias_player_key = lower(scores.player_name)),
      lower(scores.player_name)
    ),
    not coalesce(player1.share_competition_stats, true),
    coalesce(player2.display_name, scores.opponent_name),
    coalesce(
      player2.player_key,
      (select alias.canonical_player_key
       from public.community_player_aliases as alias
       where alias.alias_player_key = lower(scores.opponent_name)),
      lower(scores.opponent_name)
    ),
    not coalesce(player2.share_competition_stats, true),
    (
      select string_agg(
        (game_el ->> 'player') || '-' || (game_el ->> 'opponent'),
        ',' order by ordinality
      )
      from jsonb_array_elements(scores.games)
        with ordinality as games(game_el, ordinality)
    ),
    btrim(events.title || ' ' || coalesce(events.season, '')),
    'pending',
    coalesce(scores.updated_at, scores.created_at)
  from public.community_sltc_match_scores as scores
  join public.community_sltc_events as events
    on events.event_id = scores.event_id
  left join public.member_profiles as player1
    on player1.user_id = scores.player_user_id
  left join public.member_profiles as player2
    on player2.user_id = scores.opponent_user_id
  left join public.community_sltc_export_queue as existing
    on existing.fixture_id = scores.match_score_id
  where scores.mirror_of_id is null
    and scores.games is not null
    and events.starts_at >= (timestamp '2026-09-01 00:00:00' at time zone 'Europe/London')
    and (
      existing.fixture_id is null
      or existing.status = 'pending'
      or coalesce(scores.updated_at, scores.created_at) > existing.exported_at
    )
  on conflict (fixture_id) do update
  set
    match_date = excluded.match_date,
    match_time = excluded.match_time,
    player1_name = excluded.player1_name,
    player1_id = excluded.player1_id,
    player1_privacy = excluded.player1_privacy,
    player2_name = excluded.player2_name,
    player2_id = excluded.player2_id,
    player2_privacy = excluded.player2_privacy,
    results = excluded.results,
    matchtype = excluded.matchtype,
    status = 'pending',
    queued_at = now(),
    exported_at = null;

  return false;
end;
$$;

revoke all on function public.community_sltc_export_paused()
  from public, anon, authenticated;
revoke all on function public.community_admin_set_sltc_export_paused(boolean)
  from public, anon, authenticated;

grant execute on function public.community_sltc_export_paused()
  to authenticated;
grant execute on function public.community_admin_set_sltc_export_paused(boolean)
  to authenticated;
