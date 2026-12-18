-- Player profile Groups box includes seeded profiles (migration 165).
--
-- community_player_groups (070) only returned direct member
-- rows, so a seeded profile (154) that has been claimed by a
-- registered user -- e.g. Jon Ramsey in Tin Men -- showed no
-- group on their player profile even though they start with
-- group access through their linked profile. This redefinition
-- also returns groups where the player's canonical key is
-- seeded, with role 'member' unless a direct membership gives
-- a stronger role. Unclaimed seeded profiles show the group
-- on their (public) player profile too.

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
    coalesce(direct.role, 'member') as role
  from public.community_groups as groups
  left join lateral (
    select members.role
    from public.community_group_members as members
    join public.member_profiles as profile
      on profile.user_id = members.user_id
    where members.group_id = groups.group_id
      and public.community_resolve_player_key(profile.player_key) =
        resolved_key
    limit 1
  ) as direct on true
  where direct.role is not null
     or exists (
       select 1
       from public.community_group_players as seeded
       where seeded.group_id = groups.group_id
         and seeded.player_key = resolved_key
     )
  order by groups.name;
end;
$$;

revoke all on function public.community_player_groups(text)
  from public, anon, authenticated;
grant execute on function public.community_player_groups(text)
  to authenticated;
