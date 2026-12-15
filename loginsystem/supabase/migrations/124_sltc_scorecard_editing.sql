-- SLTC scorecard editing (migration 124).
--
-- The dedicated scorecards page reads community_sltc_scorecards()
-- (123, redefined here only to include each game's
-- match_score_id so admins can edit that exact row) and, for
-- site admins only, writes back to the database:
--
--   * community_update_sltc_match_score edits one recorded
--     game's player name, opponent name and points. Player /
--     opponent user links and the opponent entry are kept;
--     the display names stored on the score row are what the
--     scorecards and totals-by-name read.
--   * community_admin_upsert_sltc_season_player fills missing
--     fields on older seeded seasons: it sets (or adds) one
--     player's points/played inside community_sltc_team_results
--     squad_points, keeping any field left null, and adds the
--     player to squad_names when new. Team totals are unchanged.
--
-- Adding whole games and team entries on the scorecard page
-- reuses community_add_sltc_match_score and
-- community_admin_create_sltc_entry (112/118), which already
-- allow site admins outside the scoring window. All functions
-- here are site-admin only and re-runnable.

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
                    'name', player_rows.player_name,
                    'points', player_rows.points,
                    'played', player_rows.played
                  )
                  order by player_rows.player_kind, player_rows.joined_at nulls last, player_rows.player_name
                )
                from (
                  select
                    0 as player_kind,
                    coalesce(profile.display_name, public.community_member_name(squad_member.user_id)) as player_name,
                    (select sum(score.points) from public.community_sltc_match_scores as score
                      where score.entry_id = entry_totals.entry_id
                        and score.player_user_id = squad_member.user_id) as points,
                    (select count(*) from public.community_sltc_match_scores as score
                      where score.entry_id = entry_totals.entry_id
                        and score.player_user_id = squad_member.user_id) as played,
                    squad_member.joined_at
                  from public.community_group_members as squad_member
                  left join public.member_profiles as profile
                    on profile.user_id = squad_member.user_id
                  where squad_member.group_id = entry_totals.group_id
                    and squad_member.user_id = any (entry_totals.squad_user_ids)

                  union all

                  select
                    1 as player_kind,
                    score.player_name,
                    sum(score.points),
                    count(*),
                    null::timestamptz
                  from public.community_sltc_match_scores as score
                  where score.entry_id = entry_totals.entry_id
                    and score.player_user_id is null
                  group by score.player_name
                ) as player_rows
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
                    'points', score.points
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
              (select sum(score.points)
                from public.community_sltc_match_scores as score
                where score.entry_id = entries.entry_id) as points,
              case
                when exists (
                  select 1 from public.community_sltc_match_scores as score
                  where score.entry_id = entries.entry_id
                )
                then rank() over (
                  order by (
                    select sum(score.points)
                    from public.community_sltc_match_scores as score
                    where score.entry_id = entries.entry_id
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

create or replace function public.community_update_sltc_match_score(
  target_match_score_id bigint,
  new_player_name text,
  new_opponent_name text,
  new_score_points numeric
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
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
  if new_score_points is null or new_score_points < -100 or new_score_points > 100 then
    raise exception 'Points per game must be between -100 and 100';
  end if;

  update public.community_sltc_match_scores as scores
  set
    player_name = btrim(new_player_name),
    opponent_name = btrim(new_opponent_name),
    points = new_score_points
  where scores.match_score_id = target_match_score_id;

  if not found then
    raise exception 'Match score not found';
  end if;
end;
$$;

create or replace function public.community_admin_upsert_sltc_season_player(
  target_season text,
  target_team_name text,
  player_display_name text,
  player_points numeric default null,
  player_played integer default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  team_row record;
  element jsonb;
  new_squad_points jsonb := '[]'::jsonb;
  player_found boolean := false;
  clean_name text := btrim(coalesce(player_display_name, ''));
begin
  if not public.is_member_admin() then
    raise exception 'Site admins only can edit SLTC season players';
  end if;
  if char_length(btrim(coalesce(target_season, ''))) = 0
     or char_length(btrim(coalesce(target_team_name, ''))) = 0 then
    raise exception 'Season and team are required';
  end if;
  if char_length(clean_name) not between 1 and 120 then
    raise exception 'Player name is required';
  end if;
  if player_points is not null and (player_points < -1000 or player_points > 1000) then
    raise exception 'Player points must be between -1000 and 1000';
  end if;
  if player_played is not null and (player_played < 0 or player_played > 10000) then
    raise exception 'Games played must be between 0 and 10000';
  end if;

  select * into team_row
  from public.community_sltc_team_results as results
  where results.season = btrim(target_season)
    and lower(btrim(results.team_name)) = lower(btrim(target_team_name))
  limit 1;

  if not found then
    raise exception 'Season team not found';
  end if;

  for element in
    select * from jsonb_array_elements(coalesce(team_row.squad_points, '[]'::jsonb))
  loop
    if lower(btrim(element->>'name')) = lower(clean_name) then
      player_found := true;
      new_squad_points := new_squad_points || jsonb_strip_nulls(
        jsonb_build_object(
          'name', element->>'name',
          'points', coalesce(player_points, (element->>'points')::numeric),
          'played', coalesce(player_played, (element->>'played')::integer)
        )
      );
    else
      new_squad_points := new_squad_points || element;
    end if;
  end loop;

  if not player_found then
    new_squad_points := new_squad_points || jsonb_strip_nulls(
      jsonb_build_object(
        'name', clean_name,
        'points', player_points,
        'played', player_played
      )
    );
  end if;

  update public.community_sltc_team_results as results
  set
    squad_points = new_squad_points,
    squad_names = case
      when exists (
        select 1 from unnest(team_row.squad_names) as existing_names(name)
        where lower(btrim(existing_names.name)) = lower(clean_name)
      )
      then team_row.squad_names
      else array_append(team_row.squad_names, clean_name)
    end
  where results.result_id = team_row.result_id;
end;
$$;

revoke all on function public.community_sltc_scorecards() from public, anon, authenticated;
revoke all on function public.community_update_sltc_match_score(bigint, text, text, numeric) from public, anon, authenticated;
revoke all on function public.community_admin_upsert_sltc_season_player(text, text, text, numeric, integer) from public, anon, authenticated;

grant execute on function public.community_sltc_scorecards() to authenticated;
grant execute on function public.community_update_sltc_match_score(bigint, text, text, numeric) to authenticated;
grant execute on function public.community_admin_upsert_sltc_season_player(text, text, text, numeric, integer) to authenticated;
