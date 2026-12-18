-- One-off direct-add for claimed seeded players (migration 164).
--
-- Revives the deleted unapplied 153: site admins only.
-- Adds an existing member (must have a linked player profile)
-- directly to a group, for the one-off seeding of players who
-- represented the group and already have accounts (seeded
-- profiles from 154 cover unclaimed players; this makes
-- claimed seeded players full direct members too, so they
-- appear in Manage members and can be promoted). Any pending
-- invite or application from that member is settled as
-- accepted. Returns true when newly added, false if already
-- a direct member.

create function public.community_admin_add_group_member(
  target_group_id uuid,
  target_user_id uuid
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  added_count integer := 0;
begin
  if not public.is_member_admin() then
    raise exception 'Site admins only can seed group members';
  end if;
  if not exists (
    select 1 from public.community_groups
    where group_id = target_group_id
  ) then
    raise exception 'Group not found';
  end if;
  if not exists (
    select 1 from public.member_profiles
    where user_id = target_user_id and player_key is not null
  ) then
    raise exception 'That member does not have a linked player profile';
  end if;

  update public.community_group_requests
  set
    status = 'accepted',
    responded_at = now(),
    responded_by = (select auth.uid())
  where group_id = target_group_id
    and user_id = target_user_id
    and status = 'pending';

  insert into public.community_group_members (group_id, user_id, role, invited_by)
  values (target_group_id, target_user_id, 'member', (select auth.uid()))
  on conflict (group_id, user_id) do nothing;
  get diagnostics added_count = row_count;

  return added_count > 0;
end;
$$;

revoke all on function public.community_admin_add_group_member(uuid, uuid)
  from public, anon, authenticated;

grant execute on function public.community_admin_add_group_member(uuid, uuid)
  to authenticated;
