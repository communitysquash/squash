-- Group members can view requests (migration 169).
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
