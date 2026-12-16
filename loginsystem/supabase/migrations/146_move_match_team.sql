-- Move a match to another team entry (migration 146).
--
-- The raw-line Edit on the scorecard could correct names and
-- game scores but not the team a match sits under -- a match
-- entered with the wrong Player 1 team (or wrong opponent
-- team) could not be repaired without deleting it. This
-- redefines community_update_sltc_match_score with optional
-- new_entry_id / new_opponent_entry_id: when supplied they
-- must belong to the same event; the canonical row moves, its
-- mirror is rebuilt from the effective games under the new
-- opponent entry (or deleted when both sides end up on the
-- same entry, an internal match). Scalar rows (no games)
-- move without a recreated mirror. Derived points/Won
-- behaviour from 140 is unchanged.
-- Also adds entry_id/opponent_entry_id to scorecard game
-- objects so the editor can preselect both teams.
-- Definitions are the 145 update function and 143 scorecards
-- with only these additions.

drop function if exists public.community_update_sltc_match_score(bigint, text, text, numeric, boolean, jsonb, integer);
create function public.community_update_sltc_match_score(
  target_match_score_id bigint,
  new_player_name text,
  new_opponent_name text,
  new_score_points numeric,
  new_player_won boolean default null,
  new_games jsonb default null,
  new_target_score integer default null,
  new_entry_id uuid default null,
  new_opponent_entry_id uuid default null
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
  effective_entry_id uuid;
  effective_opponent_entry_id uuid;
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

  effective_entry_id := coalesce(new_entry_id, existing.entry_id);
  effective_opponent_entry_id := coalesce(new_opponent_entry_id, existing.opponent_entry_id);
  if new_entry_id is not null and not exists (
    select 1
    from public.community_sltc_entries as entries
    where entries.entry_id = new_entry_id
      and entries.event_id = existing.event_id
  ) then
    raise exception 'Player 1 team not found for this event';
  end if;
  if new_opponent_entry_id is not null and not exists (
    select 1
    from public.community_sltc_entries as entries
    where entries.entry_id = new_opponent_entry_id
      and entries.event_id = existing.event_id
  ) then
    raise exception 'Opponent team not found for this event';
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
      entry_id = effective_entry_id,
      opponent_entry_id = effective_opponent_entry_id,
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

    delete from public.community_sltc_match_scores as scores
    where scores.mirror_of_id = target_match_score_id;

    if effective_opponent_entry_id is not null
       and effective_opponent_entry_id <> effective_entry_id then
      select jsonb_agg(
        jsonb_build_object(
          'player', (game_item ->> 'opponent')::integer,
          'opponent', (game_item ->> 'player')::integer
        ) order by ordinality
      ) into mirrored_games
      from jsonb_array_elements(effective_games) with ordinality as games(game_item, ordinality);

      insert into public.community_sltc_match_scores (
        event_id, entry_id, player_user_id, player_name,
        opponent_user_id, opponent_name, opponent_entry_id,
        points, player_won, games, target_score, mirror_of_id, entered_by
      ) values (
        existing.event_id,
        effective_opponent_entry_id,
        existing.opponent_user_id,
        btrim(new_opponent_name),
        existing.player_user_id,
        btrim(new_player_name),
        effective_entry_id,
        games_lost,
        case
          when games_lost > games_won then true
          when games_won > games_lost then false
          else null
        end,
        mirrored_games,
        coalesce(new_target_score, existing.target_score),
        target_match_score_id,
        existing.entered_by
      );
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
    entry_id = effective_entry_id,
    opponent_entry_id = effective_opponent_entry_id,
    points = new_score_points,
    player_won = new_player_won,
    updated_at = now()
  where scores.match_score_id = target_match_score_id;

  delete from public.community_sltc_match_scores as scores
  where scores.mirror_of_id = target_match_score_id;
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
                    'played', merged.played,
                    'won', merged.won
                  )
                  order by merged.points desc nulls last, merged.name asc
                )
                from (
                  select
                    names.name,
                    coalesce(games.points, stats.points) as points,
                    coalesce(games.played, stats.played) as played,
                    games.won as won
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
                      case when count(*) = 0 then null::bigint else count(*) end as played,
                      case when count(*) = 0 then null::bigint else coalesce(sum(case when score.player_won then 1 else 0 end), 0) end as won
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
                    'entry_id', score.entry_id,
                    'opponent_entry_id', score.opponent_entry_id,
                    'player', score.player_name,
                    'player_team', entry_totals.team_name,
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
                  ) desc nulls last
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

revoke all on function public.community_update_sltc_match_score(bigint, text, text, numeric, boolean, jsonb, integer, uuid, uuid) from public, anon, authenticated;
revoke all on function public.community_sltc_scorecards() from public, anon, authenticated;

grant execute on function public.community_update_sltc_match_score(bigint, text, text, numeric, boolean, jsonb, integer, uuid, uuid) to authenticated;
grant execute on function public.community_sltc_scorecards() to authenticated;

