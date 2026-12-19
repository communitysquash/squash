-- Queue carries each player's club; feed matchtype fixed (migration 174).
--
-- Club per player = primary club tag (most points, general
-- excluded): Lee sends as 'Lee On Solent' to match the
-- existing SquashLevels club, other clubs by display
-- name, and players with no club tag as 'Lee On Solent'.
-- Feed Matchtype is the existing SquashLevels matchtype
-- name 'Levels Team Challenge' (their matchtype 43894),
-- so results land on that competition, not a new one.

alter table public.community_sltc_export_queue
  add column if not exists club1 text,
  add column if not exists club2 text;

update public.community_sltc_export_queue as q
set matchtype = 'Levels Team Challenge',
    club1 = coalesce((select case when pc.club_id = 'lee' then 'Lee On Solent' else c.display_name end from (select stats.club_id from public.competition_stats as stats where public.community_resolve_player_key(stats.player_key) = q.player1_id and stats.club_id <> 'general' and stats.points > 0 group by stats.club_id order by sum(stats.points) desc, case stats.club_id when 'lee' then 0 when 'abshot' then 1 else 2 end limit 1) as pc left join public.clubs as c on c.club_id = pc.club_id), 'Lee On Solent'),
    club2 = coalesce((select case when pc.club_id = 'lee' then 'Lee On Solent' else c.display_name end from (select stats.club_id from public.competition_stats as stats where public.community_resolve_player_key(stats.player_key) = q.player2_id and stats.club_id <> 'general' and stats.points > 0 group by stats.club_id order by sum(stats.points) desc, case stats.club_id when 'lee' then 0 when 'abshot' then 1 else 2 end limit 1) as pc left join public.clubs as c on c.club_id = pc.club_id), 'Lee On Solent');

create or replace function public.community_sync_sltc_export_queue()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  event_row record;
  payload record;
  club1_text text;
  club2_text text;
begin
  if new.mirror_of_id is not null or new.games is null then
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
    'Levels Team Challenge' as matchtype
  into payload
  from (select 1) as dummy
  left join public.member_profiles as player1 on player1.user_id = new.player_user_id
  left join public.member_profiles as player2 on player2.user_id = new.opponent_user_id;

  select coalesce((select case when pc.club_id = 'lee' then 'Lee On Solent' else c.display_name end from (select stats.club_id from public.competition_stats as stats where public.community_resolve_player_key(stats.player_key) = payload.player1_id and stats.club_id <> 'general' and stats.points > 0 group by stats.club_id order by sum(stats.points) desc, case stats.club_id when 'lee' then 0 when 'abshot' then 1 else 2 end limit 1) as pc left join public.clubs as c on c.club_id = pc.club_id), 'Lee On Solent') into club1_text;
  select coalesce((select case when pc.club_id = 'lee' then 'Lee On Solent' else c.display_name end from (select stats.club_id from public.competition_stats as stats where public.community_resolve_player_key(stats.player_key) = payload.player2_id and stats.club_id <> 'general' and stats.points > 0 group by stats.club_id order by sum(stats.points) desc, case stats.club_id when 'lee' then 0 when 'abshot' then 1 else 2 end limit 1) as pc left join public.clubs as c on c.club_id = pc.club_id), 'Lee On Solent') into club2_text;

  insert into public.community_sltc_export_queue (
    fixture_id, match_date, match_time,
    player1_name, player1_id, player1_privacy,
    player2_name, player2_id, player2_privacy,
    club1, club2, results, matchtype, status, queued_at, exported_at
  ) values (
    new.match_score_id, payload.match_date, payload.match_time,
    payload.player1_name, payload.player1_id, payload.player1_privacy,
    payload.player2_name, payload.player2_id, payload.player2_privacy,
    club1_text, club2_text, payload.results, payload.matchtype, 'pending', now(), null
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
    club1 = excluded.club1,
    club2 = excluded.club2,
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


drop function if exists public.community_sltc_export_queue_list();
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
  club1 text,
  club2 text,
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
    queue.club1,
    queue.club2,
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


drop function if exists public.community_sltc_results_feed(integer);
create function public.community_sltc_results_feed(
  days_count integer default 3
)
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
  club1 text,
  club2 text,
  results text,
  matchtype text,
  feed_updated_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from public.community_sltc_export_state
    where singleton and paused
  ) then
    return;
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
    queue.club1,
    queue.club2,
    queue.results,
    'Levels Team Challenge',
    queue.queued_at
  from public.community_sltc_export_queue as queue
  where queue.status = 'pending'
  order by queue.match_date, queue.fixture_id;
end;
$$;

revoke all on function public.community_sltc_export_queue_list()
  from public, anon, authenticated;

grant execute on function public.community_sltc_export_queue_list()
  to authenticated;

revoke all on function public.community_sltc_results_feed(integer)
  from public, anon, authenticated;

grant execute on function public.community_sltc_results_feed(integer)
  to service_role;
