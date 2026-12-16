-- Correct Sam Porter September fixture (migration 147).
--
-- Sam Porter plays for Tin Men, but his 2-0 win over Craig
-- Dexter (11-9, 11-9) was entered twice under the Squashy
-- Balls September entry (rows 17 and 18, mirrors 20 and 19),
-- apparently a retained team selection plus a double submit.
-- This correction, at Paul's request while he continues
-- entering results:
--   * deletes the duplicate pair (canonical 18; its mirror
--     cascades via mirror_of_id);
--   * moves canonical 17 to the Tin Men September entry with
--     opponent entry Squashy Balls (Craig as entered);
--   * deletes the old mirror and inserts a fresh mirror under
--     Squashy Balls (Craig v Sam, games swapped, 0 pts, Lost).
-- Guarded by ids/state so re-running is harmless. If Craig's
-- team for this fixture is wrong too, a follow-up correction
-- can move it again via the scorecard Edit (146).

delete from public.community_sltc_match_scores
where match_score_id = 18;

update public.community_sltc_match_scores as scores
set
  entry_id = (
    select entries.entry_id
    from public.community_sltc_entries as entries
    where entries.event_id = scores.event_id
      and entries.group_id = (
        select groups.group_id
        from public.community_groups as groups
        where lower(btrim(groups.name)) = 'tin men'
        limit 1
      )
    limit 1
  ),
  opponent_entry_id = (
    select entries.entry_id
    from public.community_sltc_entries as entries
    where entries.event_id = scores.event_id
      and entries.group_id is null
      and entries.team_name = 'Squashy Balls'
    limit 1
  ),
  updated_at = now()
where scores.match_score_id = 17
  and scores.entry_id <> (
    select entries.entry_id
    from public.community_sltc_entries as entries
    where entries.event_id = scores.event_id
      and entries.group_id = (
        select groups.group_id
        from public.community_groups as groups
        where lower(btrim(groups.name)) = 'tin men'
        limit 1
      )
    limit 1
  );

delete from public.community_sltc_match_scores
where mirror_of_id = 17;

insert into public.community_sltc_match_scores (
  event_id, entry_id, player_user_id, player_name,
  opponent_user_id, opponent_name, opponent_entry_id,
  points, player_won, games, target_score, mirror_of_id, entered_by
)
select
  r.event_id,
  squashy.entry_id,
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
  r.match_score_id,
  r.entered_by
from public.community_sltc_match_scores as r
join public.community_sltc_entries as squashy
  on squashy.event_id = r.event_id
  and squashy.group_id is null
  and squashy.team_name = 'Squashy Balls'
join public.community_sltc_entries as tin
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
where r.match_score_id = 17
  and r.games is not null
  and not exists (
    select 1
    from public.community_sltc_match_scores as existing
    where existing.mirror_of_id = 17
  );
