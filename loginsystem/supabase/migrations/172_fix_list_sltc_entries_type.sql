-- Fix entries list placement type (migration 172).
--
-- 169 replaced community_list_sltc_entries with a copy
-- whose placement expression returns bigint instead of the
-- declared integer, breaking the function (42804). This
-- restores the 118 definition with an explicit ::integer
-- cast on placement. Nothing else changes.
drop function if exists public.community_list_sltc_entries(uuid);
create function public.community_list_sltc_entries(target_event_id uuid)
returns table (
  entry_id uuid,
  group_id uuid,
  group_name text,
  entered_by_name text,
  squad_names text[],
  entered_at timestamptz,
  updated_at timestamptz,
  placement integer,
  points numeric
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.community_has_linked_player() then
    raise exception 'A linked player profile is required to view entries';
  end if;

  return query
  select
    entries.entry_id,
    entries.group_id,
    coalesce(groups.name, entries.team_name),
    public.community_member_name(entries.entered_by),
    coalesce(
      (
        select array_agg(
          coalesce(profile.display_name, public.community_member_name(squad_member.user_id))
          order by squad_member.joined_at
        )
        from public.community_group_members as squad_member
        left join public.member_profiles as profile
          on profile.user_id = squad_member.user_id
        where squad_member.group_id = entries.group_id
          and squad_member.user_id = any (entries.squad_user_ids)
      ),
      '{}'::text[]
    ) || coalesce(
      (
        select array_agg(
          coalesce(players.display_name, seeded.key)
          order by seeded.keypos
        )
        from unnest(entries.squad_player_keys)
          with ordinality as seeded(key, keypos)
        left join public.community_players as players
          on players.player_key = seeded.key
      ),
      '{}'::text[]
    ),
    entries.entered_at,
    entries.updated_at,
    ((
      select 1 + count(*)
      from public.community_sltc_entries as other_entries
      where other_entries.event_id = entries.event_id
        and other_entries.entry_id <> entries.entry_id
        and coalesce(
          (select sum(other_scores.points) from public.community_sltc_match_scores as other_scores where other_scores.entry_id = other_entries.entry_id),
          0
        ) > coalesce(
          (select sum(my_scores.points) from public.community_sltc_match_scores as my_scores where my_scores.entry_id = entries.entry_id),
          0
        )
    ) * (case when exists (select 1 from public.community_sltc_match_scores as any_scores where any_scores.entry_id = entries.entry_id) then 1 else 0 end))::integer,
    (select sum(entry_scores.points) from public.community_sltc_match_scores as entry_scores where entry_scores.entry_id = entries.entry_id)
  from public.community_sltc_entries as entries
  left join public.community_groups as groups
    on groups.group_id = entries.group_id
  where entries.event_id = target_event_id
    and (
      public.is_member_admin()
      or public.community_is_group_admin(entries.group_id)
    )
  order by coalesce(groups.name, entries.team_name);
end;
$$;

revoke all on function public.community_list_sltc_entries(uuid) from public, anon, authenticated;

grant execute on function public.community_list_sltc_entries(uuid) to authenticated;
