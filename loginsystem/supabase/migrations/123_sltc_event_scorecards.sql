-- Per-event SLTC scorecards (migration 123).
--
-- community_sltc_scorecards() builds, in the database, one
-- scorecard per event (soonest first): each entered team/group
-- with its derived placement and points, its players (entered
-- squad members plus any typed names from recorded games, with
-- per-player points/games played where games exist), and its
-- games (player, opponent, opponent team where known, points).
--
-- Lower-quality data degrades gracefully rather than failing:
-- an entry with no recorded games still lists its squad with
-- null points/played; an ad-hoc entry with no squad and no
-- games lists as a team with no players; typed-only players
-- appear from the game rows. Older seeded seasons have no
-- per-event detail in the database and are rendered on the
-- stats page from community_sltc_team_standings() instead,
-- showing whatever fields those rows hold.
--
-- Readable by any signed-in member with a linked player, like
-- the event list. Returns one row per event even when nothing
-- has been entered for it yet (teams = []).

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

revoke all on function public.community_sltc_scorecards() from public, anon, authenticated;
grant execute on function public.community_sltc_scorecards() to authenticated;
