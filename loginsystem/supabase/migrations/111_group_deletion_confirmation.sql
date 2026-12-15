-- Two-key group deletion (migration 111).
--
-- Deleting a group is no longer a single click by its owner. The
-- owner (or a site admin) flags the group for deletion; a site admin
-- must then confirm before the group is disbanded. Either side can
-- cancel the flag. community_leave_group no longer deletes directly:
-- a sole-member owner leaving flags the group for deletion and
-- removes their membership, leaving the flagged shell for an admin
-- to confirm or cancel. Owners with other members still cannot
-- leave -- they transfer ownership first, or flag for deletion.
-- community_get_group gains the flag fields for the profile banner.

alter table public.community_groups
  add column if not exists deletion_requested_at timestamptz,
  add column if not exists deletion_requested_by uuid
    references auth.users (id) on delete set null;

drop function if exists public.community_get_group(uuid);
create function public.community_get_group(target_group_id uuid)
returns table (
  group_id uuid,
  name text,
  slug text,
  description text,
  creator_name text,
  member_count bigint,
  my_role text,
  my_request_status text,
  created_at timestamptz,
  deletion_requested_at timestamptz,
  deletion_requested_by uuid,
  deletion_requested_by_name text
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.community_has_linked_player() then
    raise exception 'A linked player profile is required to view groups';
  end if;

  return query
  select
    groups.group_id,
    groups.name,
    groups.slug,
    groups.description,
    public.community_member_name(groups.created_by),
    (select count(*) from public.community_group_members as members
      where members.group_id = groups.group_id),
    public.community_group_role(groups.group_id),
    (
      select requests.kind || ':' || requests.status
      from public.community_group_requests as requests
      where requests.group_id = groups.group_id
        and requests.user_id = (select auth.uid())
      order by requests.created_at desc
      limit 1
    ),
    groups.created_at,
    groups.deletion_requested_at,
    groups.deletion_requested_by,
    public.community_member_name(groups.deletion_requested_by)
  from public.community_groups as groups
  where groups.group_id = target_group_id;
end;
$$;

create or replace function public.community_flag_group_for_deletion(
  target_group_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if public.community_group_role(target_group_id) is distinct from 'owner'
     and not public.is_member_admin() then
    raise exception 'Only the group owner can flag a group for deletion';
  end if;

  update public.community_groups as groups
  set
    deletion_requested_at = coalesce(groups.deletion_requested_at, now()),
    deletion_requested_by = coalesce(groups.deletion_requested_by, (select auth.uid()))
  where groups.group_id = target_group_id;

  if not found then
    raise exception 'Group not found';
  end if;
end;
$$;

create or replace function public.community_cancel_group_deletion(
  target_group_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  requester_id uuid;
begin
  select groups.deletion_requested_by
  into requester_id
  from public.community_groups as groups
  where groups.group_id = target_group_id;

  if not found then
    raise exception 'Group not found';
  end if;

  if public.community_group_role(target_group_id) not in ('owner', 'admin')
     and not public.is_member_admin()
     and requester_id is distinct from (select auth.uid()) then
    raise exception 'Only the group owner, group admins, the requester, or site admins can cancel a deletion request';
  end if;

  update public.community_groups as groups
  set deletion_requested_at = null, deletion_requested_by = null
  where groups.group_id = target_group_id;
end;
$$;

create or replace function public.community_confirm_group_deletion(
  target_group_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_member_admin() then
    raise exception 'Site admins only can confirm group deletion';
  end if;

  delete from public.community_groups as groups
  where groups.group_id = target_group_id;

  if not found then
    raise exception 'Group not found';
  end if;
end;
$$;

create or replace function public.community_leave_group(target_group_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  my_role text := public.community_group_role(target_group_id);
  member_total integer;
begin
  if my_role is null then
    raise exception 'You are not a member of this group';
  end if;

  if my_role = 'owner' then
    select count(*) into member_total
    from public.community_group_members
    where group_id = target_group_id;
    if member_total > 1 then
      raise exception 'The group owner cannot leave while the group has other members. Transfer ownership first, or flag the group for deletion for a site admin to confirm';
    end if;

    -- Sole-member owner: flag for deletion (a site admin confirms
    -- before anything is disbanded) and remove their membership.
    update public.community_groups as groups
    set
      deletion_requested_at = coalesce(groups.deletion_requested_at, now()),
      deletion_requested_by = coalesce(groups.deletion_requested_by, (select auth.uid()))
    where groups.group_id = target_group_id;

    delete from public.community_group_members
    where group_id = target_group_id
      and user_id = (select auth.uid());
    return;
  end if;

  delete from public.community_group_members
  where group_id = target_group_id
    and user_id = (select auth.uid());
end;
$$;

revoke all on function public.community_get_group(uuid) from public, anon, authenticated;
revoke all on function public.community_flag_group_for_deletion(uuid) from public, anon, authenticated;
revoke all on function public.community_cancel_group_deletion(uuid) from public, anon, authenticated;
revoke all on function public.community_confirm_group_deletion(uuid) from public, anon, authenticated;
revoke all on function public.community_leave_group(uuid) from public, anon, authenticated;

grant execute on function public.community_get_group(uuid) to authenticated;
grant execute on function public.community_flag_group_for_deletion(uuid) to authenticated;
grant execute on function public.community_cancel_group_deletion(uuid) to authenticated;
grant execute on function public.community_confirm_group_deletion(uuid) to authenticated;
grant execute on function public.community_leave_group(uuid) to authenticated;
