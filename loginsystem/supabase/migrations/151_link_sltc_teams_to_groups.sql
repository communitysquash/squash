-- Link ad-hoc SLTC team entries to their groups (migration 151).
--
-- Independents, Squashy Balls, Racket Rebels and Dobbinators
-- now exist as community groups (created via
-- community_create_group), but their historical SLTC entries
-- are ad-hoc rows (group_id null, team_name text) and their
-- seeded season rows have group_id null. Link them by exact
-- team/group name so standings carry group_id (names link to
-- group profiles), group history matches by group, and future
-- entries entered through the group page attach directly.
-- Guarded: entries only link when the group has no entry for
-- that event yet, and only null group_ids are touched, so
-- re-running is harmless. Points/results are unchanged.

update public.community_sltc_entries as entries
set
  group_id = groups.group_id,
  team_name = null
from public.community_groups as groups
where entries.group_id is null
  and lower(btrim(entries.team_name)) = lower(btrim(groups.name))
  and not exists (
    select 1
    from public.community_sltc_entries as existing
    where existing.event_id = entries.event_id
      and existing.group_id = groups.group_id
  );

update public.community_sltc_team_results as results
set group_id = groups.group_id
from public.community_groups as groups
where results.group_id is null
  and lower(btrim(results.team_name)) = lower(btrim(groups.name));
