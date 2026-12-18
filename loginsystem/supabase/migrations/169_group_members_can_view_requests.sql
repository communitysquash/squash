-- Group members can view requests; admins manage roles (migration 169).
--
-- community_list_group_requests (068) was group-admins
-- only. The Membership tab is now its own tab that all
-- group members can view; responding to requests and
-- inviting remain group-admin-only in their existing
-- functions. This is the 068 definition with the view
-- permission widened to any effective group member
-- (including seeded claimed members via 154/168).
create or replace function public.community_list_group_requests(target_group_id uuid)
returns table (
  request_id uuid,
  user_id uuid,
  display_name text,
  player_key text,
  kind text,
  requested_by_name text,
  created_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_member_admin()
     and public.community_group_role(target_group_id) is null then
    raise exception 'Group members only can see requests for this group';
  end if;

  return query
  select
    requests.request_id,
    requests.user_id,
    coalesce(profile.display_name, public.community_member_name(requests.user_id)),
    profile.player_key,
    requests.kind,
    public.community_member_name(requests.requested_by),
    requests.created_at
  from public.community_group_requests as requests
  left join public.member_profiles as profile
    on profile.user_id = requests.user_id
  where requests.group_id = target_group_id
    and requests.status = 'pending'
  order by requests.created_at;
end;
$$;

revoke all on function public.community_list_group_requests(uuid) from public, anon, authenticated;

grant execute on function public.community_list_group_requests(uuid) to authenticated;

-- Role management moves to the Membership tab: group admins
-- (owner/admin role, or site admin) can set a member's role
-- to admin, captain or member (captain was previously
-- rejected by the 068 definition despite the UI offering
-- it). The owner/founder row itself cannot be changed here
-- (founder changes go through transfer/set-owner). Seeded
-- claimed members get a direct row with the chosen role.

create or replace function public.community_set_group_member_role(
  target_group_id uuid,
  target_user_id uuid,
  target_role text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_member_admin()
     and public.community_group_role(target_group_id) not in ('owner', 'admin') then
    raise exception 'Group admins only can change member roles';
  end if;
  if target_role not in ('admin', 'captain', 'member') then
    raise exception 'Group role must be admin, captain or member';
  end if;
  if target_user_id = (select auth.uid())
     and not public.is_member_admin() then
    raise exception 'You cannot change your own role';
  end if;
  if exists (
    select 1 from public.community_group_members
    where group_id = target_group_id
      and user_id = target_user_id
      and role = 'owner'
  ) then
    raise exception 'The group owner role cannot be changed';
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
    raise exception 'That user is not a member of this group';
  end if;

  insert into public.community_group_members (group_id, user_id, role, invited_by)
  values (target_group_id, target_user_id, target_role, (select auth.uid()))
  on conflict (group_id, user_id) do update
    set role = excluded.role;
end;
$$;

revoke all on function public.community_set_group_member_role(uuid, uuid, text)
  from public, anon, authenticated;

grant execute on function public.community_set_group_member_role(uuid, uuid, text)
  to authenticated;
