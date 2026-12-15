-- One team, one spelling: Independants (138).
--
-- The seeded July entry uses the spreadsheet spelling
-- "Independants"; the September entry auto-created from typed
-- text on the Enter Results page uses "Independents". Exact-name
-- grouping therefore split the team in season standings
-- (25 pts July + 1 pt September as separate rows). Rename any
-- ad-hoc entered team with the typed spelling to the seeded
-- spelling so all dates aggregate as one team. Re-runnable;
-- linked-group entries (group_id set) are untouched because
-- their display name comes from the group.

update public.community_sltc_entries as entries
set team_name = 'Independants'
where entries.group_id is null
  and lower(btrim(entries.team_name)) = 'independents';
