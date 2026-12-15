-- Match cards: game-by-game scores for SLTC results (132).
--
-- Until now a recorded match was a single row with a manually
-- entered points total. The scorecard page is where an admin
-- adjusts already-gathered scores; underneath it, this adds
-- the structure that captures a match as it is played:
--
--   * community_sltc_match_scores gains games (jsonb array of
--     {"player": 11, "opponent": 9} per game) and target_score
--     (11 or 15). Older rows keep games = null.
--   * community_record_sltc_match(...) is the captain/admin
--     capture path: same permissions and player/opponent
--     checks as community_add_sltc_match_score, but the caller
--     supplies the game scores and the target; each game is
--     validated (winner reaches the target, two clear points,
--     deuce scores stop at the margin), and the row's points
--     (= games the player won, the SLTC points for the match)
--     and player_won are derived from the games.
--   * community_update_sltc_match_score gains optional
--     new_games/new_target_score: when games are supplied they
--     are validated the same way and points/player_won are
--     re-derived; when omitted the previous scalar edit (124/126)
--     behaves as before.
--   * community_list_sltc_match_scores and
--     community_sltc_scorecards() carry games/target_score in
--     their output so every surface can show the card.
--
-- Standings and player totals are unchanged: they already sum
-- the stored points (now derived from games) and count rows
-- as matches played.

alter table public.community_sltc_match_scores
  add column if not exists games jsonb,
  add column if not exists target_score integer
    check (target_score is null or target_score in (11, 15));

drop function if exists public.community_list_sltc_match_scores(uuid);
create function public.community_list_sltc_match_scores(
  target_event_id uuid
)
returns table (
  match_score_id bigint,
  entry_id uuid,
  group_id uuid,
  group_name text,
  player_user_id uuid,
  player_name text,
  opponent_user_id uuid,
  opponent_name text,
  opponent_entry_id uuid,
  points numeric,
  player_won boolean,
  games jsonb,
  target_score integer,
  entered_by_name text,
  can_remove boolean,
  created_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  viewer_group_ids uuid[] := array(
    select members.group_id
    from public.community_group_members as members
    where members.user_id = (select auth.uid())
      and members.role in ('owner', 'admin', 'captain')
  );
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required';
  end if;

  return query
  select
    scores.match_score_id,
    scores.entry_id,
    entries.group_id,
    coalesce(groups.name, entries.team_name),
    scores.player_user_id,
    scores.player_name,
    scores.opponent_user_id,
    scores.opponent_name,
    scores.opponent_entry_id,
    scores.points,
    scores.player_won,
    scores.games,
    scores.target_score,
    public.community_member_name(scores.entered_by),
    public.is_member_admin()
      or (
        (entries.group_id = any (viewer_group_ids)
          or scores.entered_by = (select auth.uid()))
        and not events.scores_closed
        and now() >= events.starts_at
        and (events.scores_close_at is null or now() <= events.scores_close_at)
      ),
    scores.created_at
  from public.community_sltc_match_scores as scores
  join public.community_sltc_entries as entries
    on entries.entry_id = scores.entry_id
  join public.community_sltc_events as events
    on events.event_id = scores.event_id
  left join public.community_groups as groups
    on groups.group_id = entries.group_id
  where scores.event_id = target_event_id
  order by scores.created_at, scores.match_score_id;
end;
$$;

create or replace function public.community_record_sltc_match(
  target_event_id uuid,
  target_entry_id uuid,
  player_user_id uuid,
  player_name text,
  opponent_user_id uuid,
  opponent_name text,
  opponent_entry_id uuid,
  game_scores jsonb,
  target_score integer default 11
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

  if target_score not in (11, 15) then
    raise exception 'Matches are played first to 11 or first to 15';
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
    if greatest(player_game, opponent_game) < target_score
       or greatest(player_game, opponent_game) - least(player_game, opponent_game) < 2
       or (greatest(player_game, opponent_game) > target_score
           and greatest(player_game, opponent_game) - least(player_game, opponent_game) <> 2) then
      raise exception 'Invalid game score %-%: games are first to % with two clear points',
        player_game, opponent_game, target_score;
    end if;
    if player_game > opponent_game then
      games_won := games_won + 1;
    else
      games_lost := games_lost + 1;
    end if;
  end loop;

  insert into public.community_sltc_match_scores (
    event_id, entry_id, player_user_id, player_name,
    opponent_user_id, opponent_name, opponent_entry_id,
    points, player_won, games, target_score, entered_by
  ) values (
    target_event_id,
    target_entry_id,
    player_user_id,
    coalesce(
      nullif(btrim(coalesce(player_name, '')), ''),
      public.community_member_name(player_user_id),
      'Player'
    ),
    opponent_user_id,
    coalesce(
      nullif(btrim(coalesce(opponent_name, '')), ''),
      public.community_member_name(opponent_user_id),
      'Opponent'
    ),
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

  return new_score_id;
end;
$$;

drop function if exists public.community_update_sltc_match_score(bigint, text, text, numeric, boolean);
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
  effective_target integer;
  game_el jsonb;
  player_game integer;
  opponent_game integer;
  games_won integer := 0;
  games_lost integer := 0;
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

  if new_games is not null then
    effective_target := coalesce(new_target_score, existing.target_score);
    if effective_target not in (11, 15) then
      raise exception 'Matches are played first to 11 or first to 15';
    end if;
    if jsonb_typeof(new_games) is distinct from 'array'
       or jsonb_array_length(new_games) not between 1 and 9 then
      raise exception 'Enter at least one game score, like 11-9';
    end if;

    for game_el in select * from jsonb_array_elements(new_games) loop
      if coalesce(game_el ->> 'player', '') !~ '^[0-9]+$'
         or coalesce(game_el ->> 'opponent', '') !~ '^[0-9]+$' then
        raise exception 'Game scores must be whole numbers, like 11-9';
      end if;
      player_game := (game_el ->> 'player')::integer;
      opponent_game := (game_el ->> 'opponent')::integer;
      if greatest(player_game, opponent_game) < target_score
         or greatest(player_game, opponent_game) - least(player_game, opponent_game) < 2
         or (greatest(player_game, opponent_game) > target_score
             and greatest(player_game, opponent_game) - least(player_game, opponent_game) <> 2) then
        raise exception 'Invalid game score %-%: games are first to % with two clear points',
          player_game, opponent_game, effective_target;
      end if;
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
      games = new_games,
      target_score = effective_target
    where scores.match_score_id = target_match_score_id;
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

create or replace function public.community_sltc_scorecards()
returns table (
  event_id uuid,
  title text,
  starts_at timestamptz,
  season text,
  teams jsonb
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.community_has_linked_player() then
    raise exception 'A linked player profile is required to view events';
  end if;

  return query
  select
    events.event_id,
    events.title,
    events.starts_at,
    events.season,
    coalesce(
      (
        select jsonb_agg(
          team_obj
          order by
            case when team_obj->>'placement' is null then 1 else 0 end,
            (team_obj->>'placement')::integer,
            team_obj->>'team_name'
        )
        from (
          select jsonb_build_object(
            'entry_id', entry_totals.entry_id,
            'group_id', entry_totals.group_id,
            'team_name', entry_totals.team_name,
            'placement', entry_totals.placement,
            'points', entry_totals.points,
            'players', coalesce(
              (
                select jsonb_agg(
                  jsonb_build_object(
                    'name', merged.name,
                    'points', merged.points,
                    'played', merged.played
                  )
                  order by merged.points desc nulls last, merged.name asc
                )
                from (
                  select
                    names.name,
                    coalesce(games.points, stats.points) as points,
                    coalesce(games.played, stats.played) as played
                  from (
                    select
                      max(all_names.name) as name,
                      (array_agg(all_names.user_id))[1] as user_id
                    from (
                      select
                        coalesce(profile.display_name, public.community_member_name(squad_member.user_id)) as name,
                        squad_member.user_id
                      from public.community_group_members as squad_member
                      left join public.member_profiles as profile
                        on profile.user_id = squad_member.user_id
                      where squad_member.group_id = entry_totals.group_id
                        and squad_member.user_id = any (entry_totals.squad_user_ids)

                      union all

                      select
                        score.player_name,
                        score.player_user_id
                      from public.community_sltc_match_scores as score
                      where score.entry_id = entry_totals.entry_id

                      union all

                      select
                        stat.player_name,
                        null::uuid
                      from public.community_sltc_entry_player_stats as stat
                      where stat.entry_id = entry_totals.entry_id
                    ) as all_names
                    group by lower(btrim(all_names.name))
                  ) as names
                  left join lateral (
                    select
                      sum(score.points) as points,
                      case when count(*) = 0 then null::bigint else count(*) end as played
                    from public.community_sltc_match_scores as score
                    where score.entry_id = entry_totals.entry_id
                      and (
                        (names.user_id is not null and score.player_user_id = names.user_id)
                        or (names.user_id is null and lower(btrim(score.player_name)) = lower(btrim(names.name)))
                      )
                  ) as games on true
                  left join lateral (
                    select stat.points, stat.played
                    from public.community_sltc_entry_player_stats as stat
                    where stat.entry_id = entry_totals.entry_id
                      and lower(btrim(stat.player_name)) = lower(btrim(names.name))
                    order by stat.updated_at desc
                    limit 1
                  ) as stats on true
                ) as merged
              ),
              '[]'::jsonb
            ),
            'games', coalesce(
              (
                select jsonb_agg(
                  jsonb_build_object(
                    'match_score_id', score.match_score_id,
                    'player', score.player_name,
                    'opponent', score.opponent_name,
                    'opponent_team', coalesce(opponent_group.name, opponent_entry.team_name),
                    'points', score.points,
                    'player_won', score.player_won,
                    'games', score.games,
                    'target_score', score.target_score
                  )
                  order by score.created_at, score.match_score_id
                )
                from public.community_sltc_match_scores as score
                left join public.community_sltc_entries as opponent_entry
                  on opponent_entry.entry_id = score.opponent_entry_id
                left join public.community_groups as opponent_group
                  on opponent_group.group_id = opponent_entry.group_id
                where score.entry_id = entry_totals.entry_id
              ),
              '[]'::jsonb
            )
          ) as team_obj
          from (
            select
              entries.entry_id,
              entries.group_id,
              entries.squad_user_ids,
              coalesce(groups.name, entries.team_name) as team_name,
              coalesce(
                (select sum(score.points)
                  from public.community_sltc_match_scores as score
                  where score.entry_id = entries.entry_id),
                (select sum(stat.points)
                  from public.community_sltc_entry_player_stats as stat
                  where stat.entry_id = entries.entry_id)
              ) as points,
              case
                when exists (
                  select 1 from public.community_sltc_match_scores as score
                  where score.entry_id = entries.entry_id
                ) or exists (
                  select 1 from public.community_sltc_entry_player_stats as stat
                  where stat.entry_id = entries.entry_id
                )
                then rank() over (
                  order by coalesce(
                    (select sum(score.points)
                      from public.community_sltc_match_scores as score
                      where score.entry_id = entries.entry_id),
                    (select sum(stat.points)
                      from public.community_sltc_entry_player_stats as stat
                      where stat.entry_id = entries.entry_id)
                  ) desc
                )::integer
              end as placement
            from public.community_sltc_entries as entries
            left join public.community_groups as groups
              on groups.group_id = entries.group_id
            where entries.event_id = events.event_id
          ) as entry_totals
        ) as team_rows
      ),
      '[]'::jsonb
    )
  from public.community_sltc_events as events
  order by events.starts_at asc;
end;
$$;

revoke all on function public.community_list_sltc_match_scores(uuid) from public, anon, authenticated;
revoke all on function public.community_record_sltc_match(uuid, uuid, uuid, text, uuid, text, uuid, jsonb, integer) from public, anon, authenticated;
revoke all on function public.community_update_sltc_match_score(bigint, text, text, numeric, boolean, jsonb, integer) from public, anon, authenticated;
revoke all on function public.community_sltc_scorecards() from public, anon, authenticated;

grant execute on function public.community_list_sltc_match_scores(uuid) to authenticated;
grant execute on function public.community_record_sltc_match(uuid, uuid, uuid, text, uuid, text, uuid, jsonb, integer) to authenticated;
grant execute on function public.community_update_sltc_match_score(bigint, text, text, numeric, boolean, jsonb, integer) to authenticated;
grant execute on function public.community_sltc_scorecards() to authenticated;
