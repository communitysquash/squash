-- Registry display names for merged players (migration 066).
--
-- The stage-1 seed (065) chose each player's display name as their most
-- common spelling in the data. For players who were merged with the
-- Admin tool, the correct spelling is the canonical name already stored
-- on their alias rows — that must win regardless of counts. This sets
-- the registry display name from the aliases for every merged player
-- (most frequent canonical name if several alias rows disagree, then
-- alphabetical). Unmerged players are untouched.

update public.community_players as players
set display_name = (
  select alias.canonical_player_name
  from public.community_player_aliases as alias
  where alias.canonical_player_key = players.player_key
  group by alias.canonical_player_name
  order by count(*) desc, alias.canonical_player_name
  limit 1
)
where exists (
  select 1
  from public.community_player_aliases as alias
  where alias.canonical_player_key = players.player_key
);
