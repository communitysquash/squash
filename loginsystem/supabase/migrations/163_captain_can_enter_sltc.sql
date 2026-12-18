-- Captains can enter SLTC squads (migration 163).
--
-- community_enter_sltc (from 068) only allowed group
-- owner/admins; captains run the team on the night and
-- now select the squad too (1-5 players) on the group
-- SLTC entry panel. Squad membership also accepts seeded
-- claimed players (migration 154) whose linked profile is
-- in the group, not only direct member rows.
-- Otherwise identical to the 068 definition.
create or replace function public.community_enter_sltc(
  target_event_id uuid,
  target_group_id uuid,
  squad_user_ids uuid[]
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  event_record record;
  new_entry_id uuid;
begin
  if not (public.is_member_admin() or public.community_group_role(target_group_id) in ('owner', 'admin', 'captain')) then
    raise exception 'Group admins and captains only can enter a group into an event';
  end if;

  select * into event_record
  from public.community_sltc_events
  where event_id = target_event_id;
  if not found then
    raise exception 'Event not found';
  end if;
  if now() > event_record.entry_deadline then
    raise exception 'Entry for this event has closed';
  end if;
  if squad_user_ids is null or cardinality(squad_user_ids) not between 1 and 5 then
    raise exception 'Squads must have between 1 and 5 players';
  end if;
  if cardinality(squad_user_ids)
    <> (select count(distinct squad_id) from unnest(squad_user_ids) as squad_id) then
    raise exception 'Squads cannot list the same player twice';
  end if;
  if exists (
    select 1
    from unnest(squad_user_ids) as squad_id
    where not exists (
      select 1 from public.community_group_members as members
      where (members.group_id = target_group_id
        and members.user_id = squad_id)
         or exists (
           select 1
           from public.community_group_players as seeded
           join public.member_profiles as profile
             on profile.user_id = squad_id
           where seeded.group_id = target_group_id
             and seeded.player_key =
               public.community_resolve_player_key(profile.player_key)
         )
    )
  ) then
    raise exception 'Every squad player must be a member of the group';
  end if;

  insert into public.community_sltc_entries (
    event_id,
    group_id,
    entered_by,
    squad_user_ids,
    entered_at,
    updated_at
  ) values (
    target_event_id,
    target_group_id,
    (select auth.uid()),
    squad_user_ids,
    now(),
    now()
  )
  on conflict (event_id, group_id) do update
  set
    entered_by = excluded.entered_by,
    squad_user_ids = excluded.squad_user_ids,
    updated_at = now()
  returning entry_id into new_entry_id;

  return new_entry_id;
end;
$$;

revoke all on function public.community_enter_sltc(uuid, uuid, uuid[]) from public, anon, authenticated;

grant execute on function public.community_enter_sltc(uuid, uuid, uuid[]) to authenticated;
