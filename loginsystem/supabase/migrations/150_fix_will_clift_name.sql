-- One William Clift, not two (migration 150).
--
-- The Baxter Madden v Will Clift September match (row 33 and
-- its mirror from 149) was entered with the opponent typed as
-- "Will Clift", while every other William Clift record uses
-- his full name. Scorecards therefore list him twice
-- (William Clift P4 and Will Clift P1). Rename the typed
-- variant to the full name on that fixture and its mirror;
-- points and results are unchanged. Guarded by the old
-- spelling, so re-running is harmless.

update public.community_sltc_match_scores as scores
set
  opponent_name = 'William Clift',
  updated_at = now()
where scores.match_score_id = 33
  and scores.opponent_name = 'Will Clift';

update public.community_sltc_match_scores as scores
set
  player_name = 'William Clift',
  updated_at = now()
where scores.mirror_of_id = 33
  and scores.player_name = 'Will Clift';
