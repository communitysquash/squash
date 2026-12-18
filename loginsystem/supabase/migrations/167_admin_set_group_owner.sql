-- Admin change of group founder (migration 167).
--
-- Site admins only. Sets the target member as group owner
-- (founder): any current owner is demoted to group admin
-- (as in 069 transfer), and the target gets a direct owner
-- row even if they were only a seeded claimed member
-- (154). The target must be an effective member of the
-- group (direct, or seeded via their linked profile) with
-- a linked player profile. Pending invite/application
-- requests from the target are settled as accepted.
-- Returns true when ownership actually changed hands.

create function public.community_admin_set_group_owner(
  target_group_id uuid,
  target_user_id uuid
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  was_owner boolean := false;
begin
  if not public.is_member_admin() then
    raise exception 'Site admins only can change a group founder';
  end if;
  if not exists (
    select 1 from public.community_groups
    where group_id = target_group_id
  ) then
    raise exception 'Group not found';
  end if;
  if not exists (
    select 1
    from public.member_profiles
    where user_id = target_user_id and player_key is not null
  ) then
    raise exception 'That member does not have a linked player profile';
  end if;
  if not exists (
    select 1
    from public.community_group_members as members
    where members.group_id = target_group_id
      and members.user_id = target_user_id
  ) and not exists (
    select 1
    from public.community_group_players as seeded
    join public.member_profiles as profile
      on profile.user_id = target_user_id
    where seeded.group_id = target_group_id
      and seeded.player_key =
        public.community_resolve_player_key(profile.player_key)
  ) then
    raise exception 'The new founder must be a member of the group';
  end if;

  select exists (
    select 1
    from public.community_group_members as members
    where members.group_id = target_group_id
      and members.user_id = target_user_id
      and members.role = 'owner'
  ) into was_owner;

  update public.community_group_requests
  set
    status = 'accepted',
    responded_at = now(),
    responded_by = (select auth.uid())
  where group_id = target_group_id
    and user_id = target_user_id
    and status = 'pending';

  update public.community_group_members
  set role = 'admin'
  where group_id = target_group_id
    and role = 'owner';

  insert into public.community_group_members (group_id, user_id, role, invited_by)
  values (target_group_id, target_user_id, 'owner', (select auth.uid()))
  on conflict (group_id, user_id) do update
    set role = 'owner';

  return not was_owner;
end;
$$;

revoke all on function public.community_admin_set_group_owner(uuid, uuid)
  from public, anon, authenticated;

grant execute on function public.community_admin_set_group_owner(uuid, uuid)
  to authenticated;
