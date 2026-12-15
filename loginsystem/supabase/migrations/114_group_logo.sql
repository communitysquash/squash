-- Group logos (migration 114).
--
-- community_groups gains logo_path (an object path in the existing
-- community-avatars bucket, under groups/<group_id>/). Owners and
-- group admins can set or clear it via
-- community_set_group_logo; the group profile and the entered-group
-- header show it when present, falling back to the Squash Community
-- brand otherwise. community_get_group returns logo_path.

alter table public.community_groups
  add column if not exists logo_path text;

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
  deletion_requested_by_name text,
  logo_path text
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
    public.community_member_name(groups.deletion_requested_by),
    groups.logo_path
  from public.community_groups as groups
  where groups.group_id = target_group_id;
end;
$$;

create or replace function public.community_set_group_logo(
  target_group_id uuid,
  new_logo_path text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if public.community_group_role(target_group_id) not in ('owner', 'admin')
     and not public.is_member_admin() then
    raise exception 'Only the group owner or group admins can change the group logo';
  end if;

  if new_logo_path is not null
     and new_logo_path not like 'groups/' || target_group_id::text || '/%' then
    raise exception 'Logo path must belong to this group';
  end if;

  update public.community_groups as groups
  set logo_path = nullif(btrim(coalesce(new_logo_path, '')), '')
  where groups.group_id = target_group_id;

  if not found then
    raise exception 'Group not found';
  end if;
end;
$$;

revoke all on function public.community_get_group(uuid) from public, anon, authenticated;
revoke all on function public.community_set_group_logo(uuid, text) from public, anon, authenticated;

grant execute on function public.community_get_group(uuid) to authenticated;
grant execute on function public.community_set_group_logo(uuid, text) to authenticated;
