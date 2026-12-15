-- Backfill the September mirror row (migration 137).
--
-- Match 1 (Jon Ramsey v Alwyn Lewis, 25 Sep 2026) was recorded
-- before mirror-on-record existed (135), and 135's DO-block
-- backfill did not insert its mirror (cause not reproduced;
-- the direct INSERT..SELECT below supersedes it). This inserts
-- Alwyn's mirrored row under the auto-created Independents
-- September entry -- games swapped, 1 game won, Lost -- guarded
-- by not-exists so re-running is harmless. Future matches
-- mirror at record time via community_record_sltc_match (135).

insert into public.community_sltc_match_scores (
  event_id, entry_id, player_user_id, player_name,
  opponent_user_id, opponent_name, opponent_entry_id,
  points, player_won, games, target_score, entered_by
)
select
  r.event_id,
  ind.entry_id,
  r.opponent_user_id,
  r.opponent_name,
  r.player_user_id,
  r.player_name,
  tin.entry_id,
  agg.mirror_points,
  case
    when agg.mirror_points > agg.total_games - agg.mirror_points then true
    when agg.total_games - agg.mirror_points > agg.mirror_points then false
    else null
  end,
  agg.mirrored_games,
  r.target_score,
  r.entered_by
from public.community_sltc_match_scores as r
join public.community_sltc_entries as ind
  on ind.event_id = r.event_id
  and ind.group_id is null
  and ind.team_name = 'Independents'
left join public.community_sltc_entries as tin
  on tin.event_id = r.event_id
  and tin.group_id = (
    select groups.group_id
    from public.community_groups as groups
    where lower(btrim(groups.name)) = 'tin men'
    limit 1
  )
cross join lateral (
  select
    count(*) filter (
      where (game_el ->> 'opponent')::integer > (game_el ->> 'player')::integer
    ) as mirror_points,
    count(*) as total_games,
    jsonb_agg(
      jsonb_build_object(
        'player', (game_el ->> 'opponent')::integer,
        'opponent', (game_el ->> 'player')::integer
      ) order by ordinality
    ) as mirrored_games
  from jsonb_array_elements(r.games) with ordinality as games(game_el, ordinality)
) as agg
where r.match_score_id = 1
  and r.games is not null
  and not exists (
    select 1
    from public.community_sltc_match_scores as existing
    where existing.entry_id = ind.entry_id
      and existing.player_name = r.opponent_name
      and existing.opponent_name = r.player_name
  );
