-- Groups on a player profile (migration 070). See docs/groups.md.
--
-- community_player_groups returns the listed groups a player belongs to,
-- for the GROUPS box on their profile (left of the CLUBS box). Membership
-- follows the player's linked member account; merged player keys resolve
-- through community_resolve_player_key.

create or replace function public.community_player_groups(
  target_player_key text
)
returns table (
  group_id uuid,
  name text,
  slug text,
  role text
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  resolved_key text := public.community_resolve_player_key(target_player_key);
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required to view player groups';
  end if;

  if exists (
    select 1
    from public.member_profiles as profile
    where public.community_resolve_player_key(profile.player_key) = resolved_key
      and not profile.share_competition_stats
      and profile.user_id <> (select auth.uid())
  ) and not public.is_member_admin() then
    raise exception 'This player profile is not available';
  end if;

  return query
  select
    groups.group_id,
    groups.name,
    groups.slug,
    members.role
  from public.community_group_members as members
  join public.community_groups as groups
    on groups.group_id = members.group_id
  join public.member_profiles as profile
    on profile.user_id = members.user_id
  where public.community_resolve_player_key(profile.player_key) = resolved_key
  order by groups.name;
end;
$$;

revoke all on function public.community_player_groups(text)
  from public, anon, authenticated;
grant execute on function public.community_player_groups(text)
  to authenticated;
