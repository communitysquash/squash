-- The first-entered match row is the source of truth (140).
--
-- Architecture: when a captain/admin records a match on the
-- Enter Results page, that first entry creates the canonical
-- match row (player, opponent, game scores). Everything else
-- is derived from it: the raw matches list, each team's match
-- card lines, player boxes (played/won/games won/points), the
-- mirrored opponent row, season standings and Compute. Edits
-- happen on the raw match line (scorecard page, admin only)
-- and flow everywhere because they update the canonical row.
--
-- This migration makes that airtight:
--   * Backfill: canonical rows recorded before mirroring
--     existed (opponent_entry_id null) get their opponent
--     entry linked from their mirror row, identified by the
--     reversed fixture.
--   * community_update_sltc_match_score: when the stored row
--     has games, edits always re-derive points/player_won from
--     the games (effective games = supplied games, else the
--     stored games) and re-sync the mirror -- the old scalar
--     points path can no longer leave a mirror stale. Rows
--     with no games (pre-132 scalar entries) keep the scalar
--     path unchanged.
-- Mirror creation at record time is unchanged (135).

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
      target_score = coalesce(new_target_score, existing.target_score)
    where scores.match_score_id = target_match_score_id;

    if existing.opponent_entry_id is not null
       and existing.opponent_entry_id <> existing.entry_id then
      select jsonb_agg(
        jsonb_build_object(
          'player', (game_el ->> 'opponent')::integer,
          'opponent', (game_el ->> 'player')::integer
        ) order by ordinality
      ) into mirrored_games
      from jsonb_array_elements(effective_games) with ordinality as games(game_el, ordinality);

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
        target_score = coalesce(new_target_score, existing.target_score)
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
    player_won = new_player_won
  where scores.match_score_id = target_match_score_id;
end;
$$;

do $$
declare
  r record;
  m record;
  swapped jsonb;
begin
  for r in
    select *
    from public.community_sltc_match_scores as scores
    where scores.opponent_entry_id is null
      and scores.games is not null
  loop
    select jsonb_agg(
      jsonb_build_object(
        'player', (game_el ->> 'opponent')::integer,
        'opponent', (game_el ->> 'player')::integer
      ) order by ordinality
    ) into swapped
    from jsonb_array_elements(r.games) with ordinality as games(game_el, ordinality);

    select * into m
    from public.community_sltc_match_scores as scores
    where scores.event_id = r.event_id
      and scores.entry_id <> r.entry_id
      and scores.player_name = r.opponent_name
      and scores.opponent_name = r.player_name
      and scores.games = swapped
    limit 1;

    if found then
      update public.community_sltc_match_scores as scores
      set opponent_entry_id = m.entry_id
      where scores.match_score_id = r.match_score_id;
    end if;
  end loop;
end;
$$;

revoke all on function public.community_update_sltc_match_score(bigint, text, text, numeric, boolean, jsonb, integer) from public, anon, authenticated;
grant execute on function public.community_update_sltc_match_score(bigint, text, text, numeric, boolean, jsonb, integer) to authenticated;
