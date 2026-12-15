-- Raw match data on scorecards: matches won per player (136).
--
-- Adds 'won' (matches won) to each player in
-- community_sltc_scorecards() team player lists, counted from
-- recorded games' player_won flags (mirrored rows from 135
-- credit each side). Players whose figures come only from
-- entered totals (no match rows) get won = null, so the
-- scorecard shows raw match data only where matches exist.
-- Previous definitions: 127 (played fix) -> 132 (games fields)
-- -> 135 (rank nulls last); this is the 135 definition with
-- the won count added. Run after 135.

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

revoke all on function public.community_sltc_scorecards() from public, anon, authenticated;
grant execute on function public.community_sltc_scorecards() to authenticated;
