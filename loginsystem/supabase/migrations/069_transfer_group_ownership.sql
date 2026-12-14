-- Transfer group ownership (migration 069). See docs/groups.md.
--
-- The current owner (or a site admin) hands ownership to another member
-- of the group; the previous owner becomes a group admin, keeping their
-- admin abilities in the group. This is how a founder passes a team
-- group to the person who runs it.

create or replace function public.community_transfer_group_ownership(
  target_group_id uuid,
  target_user_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_owner_id uuid;
begin
  if coalesce(public.community_group_role(target_group_id), '') <> 'owner'
    and not public.is_member_admin() then
    raise exception 'Only the group owner can transfer ownership';
  end if;

  if not exists (
    select 1
    from public.community_group_members
    where group_id = target_group_id
      and user_id = target_user_id
  ) then
    raise exception 'The new owner must be a member of the group';
  end if;

  select members.user_id into current_owner_id
  from public.community_group_members as members
  where members.group_id = target_group_id
    and members.role = 'owner';

  if current_owner_id = target_user_id then
    raise exception 'They already own this group';
  end if;

  update public.community_group_members
  set role = 'admin'
  where group_id = target_group_id
    and role = 'owner';

  update public.community_group_members
  set role = 'owner'
  where group_id = target_group_id
    and user_id = target_user_id;
end;
$$;

revoke all on function public.community_transfer_group_ownership(uuid, uuid)
  from public, anon, authenticated;
grant execute on function public.community_transfer_group_ownership(uuid, uuid)
  to authenticated;
