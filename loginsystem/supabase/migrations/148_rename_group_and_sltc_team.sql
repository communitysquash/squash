-- Group and SLTC team name changes (migration 148).
--
--   * community_update_group_name(group, new name): the group
--     owner, a group admin, or a site admin renames a group
--     (Manage tab form). Duplicate names across groups are
--     rejected. Linked SLTC entries follow automatically
--     because they display the group name.
--   * community_rename_sltc_team(old name, new name): site
--     admins only. Renames an ad-hoc SLTC team consistently
--     everywhere it is recorded under that exact name:
--     entries (group_id null), the seeded/computed season row
--     in team_results, and the team label inside archived
--     sltc competition_stats details (points unchanged).
--     Refuses when the new name already exists for a season
--     the old name has results in, or for the same event as an
--     old-name entry, so two teams can never merge by accident.
-- Returns the number of entries renamed.

create or replace function public.community_update_group_name(
  target_group_id uuid,
  new_group_name text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  clean_name text := btrim(coalesce(new_group_name, ''));
begin
  if not (
    public.is_member_admin()
    or public.community_group_role(target_group_id) in ('owner', 'admin')
  ) then
    raise exception 'Only group owners, group admins and site admins can rename this group';
  end if;
  if char_length(clean_name) not between 1 and 100 then
    raise exception 'Group name must be between 1 and 100 characters';
  end if;
  if exists (
    select 1
    from public.community_groups as groups
    where groups.group_id <> target_group_id
      and lower(btrim(groups.name)) = lower(clean_name)
  ) then
    raise exception 'Another group already uses that name';
  end if;

  update public.community_groups as groups
  set name = clean_name
  where groups.group_id = target_group_id;

  if not found then
    raise exception 'Group not found';
  end if;
end;
$$;

create or replace function public.community_rename_sltc_team(
  old_team_name text,
  new_team_name text
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  old_clean text := btrim(coalesce(old_team_name, ''));
  new_clean text := btrim(coalesce(new_team_name, ''));
  updated_count integer := 0;
begin
  if not public.is_member_admin() then
    raise exception 'Site admins only can rename SLTC teams';
  end if;
  if char_length(old_clean) not between 1 and 100
     or char_length(new_clean) not between 1 and 100 then
    raise exception 'Both team names must be between 1 and 100 characters';
  end if;
  if old_clean = new_clean then
    return 0;
  end if;
  if exists (
    select 1
    from public.community_sltc_team_results as results
    where lower(btrim(results.team_name)) = lower(new_clean)
      and results.season in (
        select distinct old_results.season
        from public.community_sltc_team_results as old_results
        where lower(btrim(old_results.team_name)) = lower(old_clean)
      )
  ) then
    raise exception 'A team with the new name already has results in the same season';
  end if;
  if exists (
    select 1
    from public.community_sltc_entries as old_entries
    join public.community_sltc_entries as new_entries
      on new_entries.event_id = old_entries.event_id
     and new_entries.group_id is null
     and lower(btrim(new_entries.team_name)) = lower(new_clean)
    where old_entries.group_id is null
      and lower(btrim(old_entries.team_name)) = lower(old_clean)
  ) then
    raise exception 'The new name is already entered for the same event';
  end if;

  update public.community_sltc_entries as entries
  set team_name = new_clean
  where entries.group_id is null
    and lower(btrim(entries.team_name)) = lower(old_clean);
  get diagnostics updated_count = row_count;

  update public.community_sltc_team_results as results
  set team_name = new_clean
  where lower(btrim(results.team_name)) = lower(old_clean);

  update public.competition_stats as stats
  set details = stats.details || jsonb_build_object('team', new_clean)
  where stats.competition = 'sltc'
    and lower(btrim(stats.details ->> 'team')) = lower(old_clean);

  return updated_count;
end;
$$;

revoke all on function public.community_update_group_name(uuid, text) from public, anon, authenticated;
revoke all on function public.community_rename_sltc_team(text, text) from public, anon, authenticated;

grant execute on function public.community_update_group_name(uuid, text) to authenticated;
grant execute on function public.community_rename_sltc_team(text, text) to authenticated;
