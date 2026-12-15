-- Season 3 also ran on 24 July 2026 (migration 125).
--
-- Adds the opening Season 3 fixture (Friday 24 July 2026,
-- 18:20 Europe/London) if not already present. Event lists and
-- scorecards order soonest first, so this becomes the first
-- Season 3 date everywhere it is listed. Re-runnable: the
-- insert is guarded by starts_at + season.

insert into public.community_sltc_events (title, event_date, starts_at, entry_deadline, notes, season, scores_close_at)
select
  'Squash Levels Team Challenge',
  (fixture.starts_at at time zone 'Europe/London')::date,
  fixture.starts_at,
  fixture.starts_at,
  'Fridays 18:20-21:00. £5 for members / £8.75 for non-members, payable at the venue.',
  'Season 3',
  ((fixture.starts_at at time zone 'Europe/London')::date + interval '1 day' - interval '1 second')
    at time zone 'Europe/London'
from (
  values
    ((timestamp '2026-07-24 18:20:00' at time zone 'Europe/London'))
) as fixture(starts_at)
where not exists (
  select 1
  from public.community_sltc_events as events
  where events.starts_at = fixture.starts_at
    and events.season = 'Season 3'
);
