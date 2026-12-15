-- Sharing competition stats is the default (migration 134).
--
-- Signup already defaults to sharing (opt-out checkbox in
-- loginsystem, DB default true since 004); this reaffirms the
-- column default for any future signup path. It deliberately
-- does NOT change any existing account: members who chose to
-- hide their name (share_competition_stats = false) stay
-- hidden -- their choice stands, and stats views keep showing
-- them as "Anonymous player". (An earlier draft of this
-- migration also flipped one recently merged account to
-- sharing; that was wrong -- she had chosen not to share, so
-- the update was removed before this was ever applied.)

alter table public.member_profiles
  alter column share_competition_stats set default true;
