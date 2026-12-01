-- Administrators can maintain friend lists without the member-level capacity cap.

create or replace function public.community_add_friend(target_player_key text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_user_id uuid;
  viewer_player_key text;
  viewer_level integer := 1;
  current_friend_count bigint;
  friend_cap integer;
begin
  if not public.community_can_use('add_friend') then
    raise exception 'A linked player profile and level 1 are required to add friends';
  end if;

  if not exists (
    select 1
    from public.competition_stats as stats
    where stats.player_key = $1
  ) then
    raise exception 'Player profile not found';
  end if;

  if exists (
    select 1
    from public.member_profiles as profile
    where profile.player_key = $1
      and not profile.share_competition_stats
  ) then
    raise exception 'This player profile is not available';
  end if;

  select profile.user_id
  into target_user_id
  from public.member_profiles as profile
  where profile.player_key = $1
    and profile.share_competition_stats;

  select profile.player_key, coalesce(summary.level, 1)
  into viewer_player_key, viewer_level
  from public.member_profiles as profile
  left join public.player_summaries as summary
    on summary.player_key = profile.player_key
  where profile.user_id = (select auth.uid())
  for update of profile;

  if $1 = viewer_player_key then
    raise exception 'You cannot add yourself as a friend';
  end if;

  update public.community_friends as friendship
  set friend_player_key = $1
  where friendship.user_id = (select auth.uid())
    and friendship.friend_user_id = target_user_id
    and friendship.friend_player_key is null;
  if found then
    return;
  end if;

  if exists (
    select 1
    from public.community_friends as friendship
    where friendship.user_id = (select auth.uid())
      and friendship.friend_player_key = $1
  ) then
    return;
  end if;

  if not public.is_member_admin() then
    friend_cap := coalesce(viewer_level, 1) * 2 + 5;
    select count(*)
    into current_friend_count
    from public.community_friends as friendship
    where friendship.user_id = (select auth.uid());
    if current_friend_count >= friend_cap then
      raise exception 'Your friends list is full for your current level';
    end if;
  end if;

  insert into public.community_friends (
    user_id, friend_user_id, friend_player_key
  )
  values ((select auth.uid()), target_user_id, $1)
  on conflict (user_id, friend_player_key) do nothing;
end;
$$;

revoke all on function public.community_add_friend(text)
  from public, anon, authenticated;
grant execute on function public.community_add_friend(text)
  to authenticated;
