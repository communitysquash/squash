-- Last seen + recent logins for admins (migration 170).
--
-- community_player_online now also returns the player's
-- last_seen_at (max heartbeat), so admin viewers can see it
-- next to the presence pill on the profile. Privacy rules
-- are unchanged (opt-out profiles stay hidden to non-admins).
--
-- community_admin_recent_logins lists every registered
-- account once, most recent heartbeat first, for the Admin
-- page monitoring panel. Site admins only.

drop function if exists public.community_player_online(text);

create function public.community_player_online(
  target_player_key text
)
returns table (
  is_online boolean,
  last_seen_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  resolved_key text := public.community_resolve_player_key(target_player_key);
  seen_at timestamptz;
begin
  if (select auth.uid()) is null then
    return query select false, null::timestamptz;
    return;
  end if;

  if exists (
    select 1
    from public.member_profiles as profile
    where public.community_resolve_player_key(profile.player_key) = resolved_key
      and not profile.share_competition_stats
      and profile.user_id <> (select auth.uid())
  ) and not public.is_member_admin() then
    return query select false, null::timestamptz;
    return;
  end if;

  select max(presence.last_seen_at)
  into seen_at
  from public.community_presence as presence
  where presence.player_key = resolved_key;

  return query select
    seen_at is not null and seen_at >= now() - interval '15 minutes',
    seen_at;
end;
$$;

grant execute on function public.community_player_online(text)
  to authenticated;

create function public.community_admin_recent_logins()
returns table (
  user_id uuid,
  display_name text,
  player_key text,
  last_seen_at timestamptz,
  is_online boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_member_admin() then
    raise exception 'Site admins only can view recent logins';
  end if;

  return query
  select
    profile.user_id,
    public.community_member_name(profile.user_id),
    public.community_resolve_player_key(profile.player_key),
    presence.last_seen_at,
    presence.last_seen_at is not null
      and presence.last_seen_at >= now() - interval '15 minutes'
  from public.member_profiles as profile
  left join public.community_presence as presence
    on presence.user_id = profile.user_id
  order by presence.last_seen_at desc nulls last,
    lower(public.community_member_name(profile.user_id));
end;
$$;

revoke all on function public.community_admin_recent_logins()
  from public, anon, authenticated;

grant execute on function public.community_admin_recent_logins()
  to authenticated;
