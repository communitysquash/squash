-- Stats bar: all-time peak and full registered list (migration 104).
--
-- community_platform_stats now reports the all-time highest
-- simultaneous-online count (max over the daily peaks maintained by
-- community_heartbeat since 103, plus the current count) instead of
-- today's peak. community_list_registered_members returns every
-- registered member for the Registered users popover, with online
-- flags and profile links only when stats are shared.

drop function if exists public.community_platform_stats();
create function public.community_platform_stats()
returns table (
  registered_count bigint,
  online_count bigint,
  peak_all_time integer
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  current_online bigint;
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required';
  end if;

  select count(*)
  into current_online
  from public.community_presence as presence
  where presence.last_seen_at >= now() - interval '15 minutes';

  return query
  select
    (select count(*) from public.member_profiles),
    current_online,
    greatest(
      coalesce((select max(peaks.peak_online) from public.community_online_peaks as peaks), 0),
      current_online::integer
    );
end;
$$;

create or replace function public.community_list_registered_members()
returns table (
  user_id uuid,
  display_name text,
  player_key text,
  is_admin boolean,
  online boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    profile.user_id,
    public.community_member_name(profile.user_id),
    case
      when coalesce(profile.share_competition_stats, true)
        then public.community_resolve_player_key(profile.player_key)
      else null
    end,
    profile.role = 'admin',
    exists (
      select 1
      from public.community_presence as presence
      where presence.last_seen_at >= now() - interval '15 minutes'
        and (
          presence.user_id = profile.user_id
          or (
            profile.player_key is not null
            and presence.player_key = public.community_resolve_player_key(profile.player_key)
          )
        )
    )
  from public.member_profiles as profile
  order by profile.role = 'admin' desc,
           lower(public.community_member_name(profile.user_id));
$$;

revoke all on function public.community_platform_stats() from public, anon, authenticated;
revoke all on function public.community_list_registered_members() from public, anon, authenticated;

grant execute on function public.community_platform_stats() to authenticated;
grant execute on function public.community_list_registered_members() to authenticated;
