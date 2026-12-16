-- SquashLevels results feed support (migration 145).
--
-- SquashLevels pulls a CSV feed from an endpoint we provide
-- (see the sltc-results-feed Edge Function), filtered by a
-- days window on submitted/updated time. This migration adds
-- the database side:
--   * mirror_of_id on match scores marks derived mirror rows
--     (set at record time in the redefined record function;
--     backfilled below by reversed fixture) so the feed can
--     return each fixture once, from its canonical row.
--   * updated_at on match scores, bumped by both record
--     paths and by every update path, so corrections to old
--     matches re-enter the feed window.
--   * community_sltc_results_feed(days) returns canonical
--     (non-mirror) matches from Sep 2026 onwards with games,
--     player identities resolved to canonical player keys,
--     and each linked member's sharing choice as the feed
--     privacy flag. Service-role only (the Edge Function
--     calls it); no anon/authenticated access.
-- Record/update definitions are the 142/140 versions with
-- mirror_of_id set on mirror inserts and updated_at bumped
-- on every write.

alter table public.community_sltc_match_scores
  add column if not exists mirror_of_id bigint
    references public.community_sltc_match_scores (match_score_id) on delete cascade;

alter table public.community_sltc_match_scores
  add column if not exists updated_at timestamptz not null default now();

update public.community_sltc_match_scores as m
set mirror_of_id = c.match_score_id
from public.community_sltc_match_scores as c
where m.mirror_of_id is null
  and m.games is not null
  and c.match_score_id < m.match_score_id
  and c.event_id = m.event_id
  and c.entry_id <> m.entry_id
  and c.player_name = m.opponent_name
  and c.opponent_name = m.player_name
  and m.games = (
    select jsonb_agg(
      jsonb_build_object(
        'player', (game_el ->> 'opponent')::integer,
        'opponent', (game_el ->> 'player')::integer
      ) order by ordinality
    )
    from jsonb_array_elements(c.games) with ordinality as games(game_el, ordinality)
  );

create or replace function public.community_sltc_results_feed(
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
  return query
  select
    scores.match_score_id,
    (events.starts_at at time zone 'Europe/London')::date,
    (events.starts_at at time zone 'Europe/London')::time,
    coalesce(player1.display_name, scores.player_name),
    coalesce(
      player1.player_key,
      (
        select alias.canonical_player_key
        from public.community_player_aliases as alias
        where alias.alias_player_key = lower(scores.player_name)
      ),
      lower(scores.player_name)
    ),
    not coalesce(player1.share_competition_stats, true),
    coalesce(player2.display_name, scores.opponent_name),
    coalesce(
      player2.player_key,
      (
        select alias.canonical_player_key
        from public.community_player_aliases as alias
        where alias.alias_player_key = lower(scores.opponent_name)
      ),
      lower(scores.opponent_name)
    ),
    not coalesce(player2.share_competition_stats, true),
    (
      select string_agg(
        (game_el ->> 'player') || '-' || (game_el ->> 'opponent'),
        ',' order by ordinality
      )
      from jsonb_array_elements(scores.games) with ordinality as games(game_el, ordinality)
    ),
    btrim(events.title || ' ' || coalesce(events.season, '')),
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
    and coalesce(scores.updated_at, scores.created_at) >=
      now() - ((greatest(1, least(coalesce(days_count, 3), 3650)))::text || ' days')::interval
  order by coalesce(scores.updated_at, scores.created_at) asc, scores.match_score_id asc;
end;
$$;

drop function if exists public.community_record_sltc_match(uuid, uuid, uuid, text, uuid, text, uuid, jsonb, integer);
create function public.community_record_sltc_match(
  target_event_id uuid,
  target_entry_id uuid,
  player_user_id uuid,
  player_name text,
  opponent_user_id uuid,
  opponent_name text,
  opponent_entry_id uuid,
  game_scores jsonb,
  target_score integer default null
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  entry_row record;
  new_score_id bigint;
  game_el jsonb;
  player_game integer;
  opponent_game integer;
  games_won integer := 0;
  games_lost integer := 0;
  stored_player_name text;
  stored_opponent_name text;
  mirrored_games jsonb;
begin
  select * into entry_row
  from public.community_sltc_entries as entries
  where entries.entry_id = target_entry_id
    and entries.event_id = target_event_id;

  if not found then
    raise exception 'SLTC entry not found for this event';
  end if;

  if not public.community_can_enter_sltc_scores(target_event_id, entry_row.group_id) then
    raise exception 'Score entry is only open to the team captain, group admins and site admins during the event';
  end if;

  if player_user_id is not null and not (player_user_id = any (entry_row.squad_user_ids)) then
    raise exception 'That player is not in the entered squad (use the ad-hoc name option for a late player)';
  end if;
  if player_user_id is null and char_length(btrim(coalesce(player_name, ''))) = 0 then
    raise exception 'Choose a squad player or type a name for a late player';
  end if;
  if opponent_entry_id is not null and not exists (
    select 1
    from public.community_sltc_entries as opponent_entries
    where opponent_entries.entry_id = opponent_entry_id
      and opponent_entries.event_id = target_event_id
  ) then
    raise exception 'Opponent entry not found for this event';
  end if;
  if opponent_user_id is not null and opponent_entry_id is not null and not exists (
    select 1
    from public.community_sltc_entries as opponent_entries
    where opponent_entries.entry_id = opponent_entry_id
      and opponent_user_id = any (opponent_entries.squad_user_ids)
  ) then
    raise exception 'That opponent is not in the entered squad (use the ad-hoc name option for a late player)';
  end if;
  if opponent_user_id is null and char_length(btrim(coalesce(opponent_name, ''))) = 0 then
    raise exception 'Choose an opponent or type a name for a late opponent';
  end if;

  if jsonb_typeof(game_scores) is distinct from 'array'
     or jsonb_array_length(game_scores) not between 1 and 9 then
    raise exception 'Enter at least one game score, like 11-9';
  end if;

  for game_el in select * from jsonb_array_elements(game_scores) loop
    if coalesce(game_el ->> 'player', '') !~ '^[0-9]+$'
       or coalesce(game_el ->> 'opponent', '') !~ '^[0-9]+$' then
      raise exception 'Game scores must be whole numbers, like 11-9';
    end if;
    player_game := (game_el ->> 'player')::integer;
    opponent_game := (game_el ->> 'opponent')::integer;
    if player_game > opponent_game then
      games_won := games_won + 1;
    else
      games_lost := games_lost + 1;
    end if;
  end loop;

  stored_player_name := coalesce(
    nullif(btrim(coalesce(player_name, '')), ''),
    public.community_member_name(player_user_id),
    'Player'
  );
  stored_opponent_name := coalesce(
    nullif(btrim(coalesce(opponent_name, '')), ''),
    public.community_member_name(opponent_user_id),
    'Opponent'
  );

  insert into public.community_sltc_match_scores (
    event_id, entry_id, player_user_id, player_name,
    opponent_user_id, opponent_name, opponent_entry_id,
    points, player_won, games, target_score, entered_by
  ) values (
    target_event_id,
    target_entry_id,
    player_user_id,
    stored_player_name,
    opponent_user_id,
    stored_opponent_name,
    opponent_entry_id,
    games_won,
    case
      when games_won > games_lost then true
      when games_lost > games_won then false
      else null
    end,
    game_scores,
    target_score,
    (select auth.uid())
  )
  returning match_score_id into new_score_id;

  if opponent_entry_id is not null and opponent_entry_id <> target_entry_id then
    select jsonb_agg(
      jsonb_build_object(
        'player', (game_item ->> 'opponent')::integer,
        'opponent', (game_item ->> 'player')::integer
      ) order by ordinality
    ) into mirrored_games
    from jsonb_array_elements(game_scores) with ordinality as games(game_item, ordinality);

    insert into public.community_sltc_match_scores (
      event_id, entry_id, player_user_id, player_name,
      opponent_user_id, opponent_name, opponent_entry_id,
      points, player_won, games, target_score, mirror_of_id, entered_by
    ) values (
      target_event_id,
      opponent_entry_id,
      opponent_user_id,
      stored_opponent_name,
      player_user_id,
      stored_player_name,
      target_entry_id,
      games_lost,
      case
        when games_lost > games_won then true
        when games_won > games_lost then false
        else null
      end,
      mirrored_games,
      target_score,
      new_score_id,
      (select auth.uid())
    );
  end if;

  return new_score_id;
end;
$$;

drop function if exists public.community_update_sltc_match_score(bigint, text, text, numeric, boolean, jsonb, integer);
create function public.community_update_sltc_match_score(
  target_match_score_id bigint,
  new_player_name text,
  new_opponent_name text,
  new_score_points numeric,
  new_player_won boolean default null,
  new_games jsonb default null,
  new_target_score integer default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  existing record;
  effective_games jsonb;
  game_el jsonb;
  player_game integer;
  opponent_game integer;
  games_won integer := 0;
  games_lost integer := 0;
  mirrored_games jsonb;
begin
  if not public.is_member_admin() then
    raise exception 'Site admins only can edit SLTC match scores';
  end if;
  if char_length(btrim(coalesce(new_player_name, ''))) not between 1 and 120 then
    raise exception 'Player name is required';
  end if;
  if char_length(btrim(coalesce(new_opponent_name, ''))) not between 1 and 120 then
    raise exception 'Opponent name is required';
  end if;

  select * into existing
  from public.community_sltc_match_scores as scores
  where scores.match_score_id = target_match_score_id;
  if not found then
    raise exception 'Match score not found';
  end if;

  effective_games := coalesce(new_games, existing.games);

  if effective_games is not null then
    if jsonb_typeof(effective_games) is distinct from 'array'
       or jsonb_array_length(effective_games) not between 1 and 9 then
      raise exception 'Enter at least one game score, like 11-9';
    end if;

    for game_el in select * from jsonb_array_elements(effective_games) loop
      if coalesce(game_el ->> 'player', '') !~ '^[0-9]+$'
         or coalesce(game_el ->> 'opponent', '') !~ '^[0-9]+$' then
        raise exception 'Game scores must be whole numbers, like 11-9';
      end if;
      player_game := (game_el ->> 'player')::integer;
      opponent_game := (game_el ->> 'opponent')::integer;
      if player_game > opponent_game then
        games_won := games_won + 1;
      else
        games_lost := games_lost + 1;
      end if;
    end loop;

    update public.community_sltc_match_scores as scores
    set
      player_name = btrim(new_player_name),
      opponent_name = btrim(new_opponent_name),
      points = games_won,
      player_won = case
        when games_won > games_lost then true
        when games_lost > games_won then false
        else null
      end,
      games = effective_games,
      target_score = coalesce(new_target_score, existing.target_score),
      updated_at = now()
    where scores.match_score_id = target_match_score_id;

    if existing.opponent_entry_id is not null
       and existing.opponent_entry_id <> existing.entry_id then
      select jsonb_agg(
        jsonb_build_object(
          'player', (game_item ->> 'opponent')::integer,
          'opponent', (game_item ->> 'player')::integer
        ) order by ordinality
      ) into mirrored_games
      from jsonb_array_elements(effective_games) with ordinality as games(game_item, ordinality);

      update public.community_sltc_match_scores as scores
      set
        player_name = btrim(new_opponent_name),
        opponent_name = btrim(new_player_name),
        points = games_lost,
        player_won = case
          when games_lost > games_won then true
          when games_won > games_lost then false
          else null
        end,
        games = mirrored_games,
        target_score = coalesce(new_target_score, existing.target_score),
        updated_at = now()
      where scores.event_id = existing.event_id
        and scores.entry_id = existing.opponent_entry_id
        and scores.player_name = existing.opponent_name
        and scores.opponent_name = existing.player_name
        and scores.match_score_id <> target_match_score_id;
    end if;
    return;
  end if;

  if new_score_points is null or new_score_points < -100 or new_score_points > 100 then
    raise exception 'Points per game must be between -100 and 100';
  end if;

  update public.community_sltc_match_scores as scores
  set
    player_name = btrim(new_player_name),
    opponent_name = btrim(new_opponent_name),
    points = new_score_points,
    player_won = new_player_won,
    updated_at = now()
  where scores.match_score_id = target_match_score_id;
end;
$$;

revoke all on function public.community_record_sltc_match(uuid, uuid, uuid, text, uuid, text, uuid, jsonb, integer) from public, anon, authenticated;
revoke all on function public.community_update_sltc_match_score(bigint, text, text, numeric, boolean, jsonb, integer) from public, anon, authenticated;
revoke all on function public.community_sltc_results_feed(integer) from public, anon, authenticated;

grant execute on function public.community_record_sltc_match(uuid, uuid, uuid, text, uuid, text, uuid, jsonb, integer) to authenticated;
grant execute on function public.community_update_sltc_match_score(bigint, text, text, numeric, boolean, jsonb, integer) to authenticated;
grant execute on function public.community_sltc_results_feed(integer) to service_role;

