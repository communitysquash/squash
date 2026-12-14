-- Player presence (migration 075). See docs/architecture.md.
--
-- Signed-in members heartbeat their activity into community_presence;
-- a player counts as online when their last heartbeat is within
-- 15 minutes. Presence is only surfaced on their player profile, and
-- hidden profiles (share_competition_stats off) stay hidden.

create table public.community_presence (
  user_id uuid primary key references auth.users (id) on delete cascade,
  player_key text not null,
  last_seen_at timestamptz not null default now()
);

alter table public.community_presence enable row level security;
revoke all on public.community_presence from public, anon, authenticated;

create or replace function public.community_heartbeat()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  linked_player_key text;
begin
  select public.community_resolve_player_key(profile.player_key)
  into linked_player_key
  from public.member_profiles as profile
  where profile.user_id = (select auth.uid())
    and profile.player_key is not null;

  if linked_player_key is null then
    return;
  end if;

  insert into public.community_presence (user_id, player_key, last_seen_at)
  values ((select auth.uid()), linked_player_key, now())
  on conflict (user_id) do update
  set
    player_key = excluded.player_key,
    last_seen_at = now();
end;
$$;

create or replace function public.community_player_online(
  target_player_key text
)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  resolved_key text := public.community_resolve_player_key(target_player_key);
begin
  if (select auth.uid()) is null then
    return false;
  end if;

  if exists (
    select 1
    from public.member_profiles as profile
    where public.community_resolve_player_key(profile.player_key) = resolved_key
      and not profile.share_competition_stats
      and profile.user_id <> (select auth.uid())
  ) and not public.is_member_admin() then
    return false;
  end if;

  return exists (
    select 1
    from public.community_presence as presence
    where presence.player_key = resolved_key
      and presence.last_seen_at >= now() - interval '15 minutes'
  );
end;
$$;

revoke all on function public.community_heartbeat() from public, anon, authenticated;
revoke all on function public.community_player_online(text) from public, anon, authenticated;
grant execute on function public.community_heartbeat() to authenticated;
grant execute on function public.community_player_online(text) to authenticated;
