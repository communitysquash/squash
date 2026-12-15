-- Moderator flag in the stats-bar lists (migration 105).
--
-- community_list_online_members and community_list_registered_members
-- gain is_moderator so the popovers can label moderators "Mod" beside
-- admins' "Admin". Ordering becomes admins first, then moderators,
-- then alphabetical. Bodies copy 103/104 with only this added.

drop function if exists public.community_list_online_members();
create function public.community_list_online_members()
returns table (
  user_id uuid,
  display_name text,
  player_key text,
  is_admin boolean,
  is_moderator boolean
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
    coalesce(profile.is_moderator, false)
  from public.community_presence as presence
  join public.member_profiles as profile
    on profile.user_id = presence.user_id
  where presence.last_seen_at >= now() - interval '15 minutes'
  order by profile.role = 'admin' desc,
           coalesce(profile.is_moderator, false) desc,
           lower(public.community_member_name(profile.user_id));
$$;

drop function if exists public.community_list_registered_members();
create function public.community_list_registered_members()
returns table (
  user_id uuid,
  display_name text,
  player_key text,
  is_admin boolean,
  online boolean,
  is_moderator boolean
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
    ),
    coalesce(profile.is_moderator, false)
  from public.member_profiles as profile
  order by profile.role = 'admin' desc,
           coalesce(profile.is_moderator, false) desc,
           lower(public.community_member_name(profile.user_id));
$$;

revoke all on function public.community_list_online_members() from public, anon, authenticated;
revoke all on function public.community_list_registered_members() from public, anon, authenticated;

grant execute on function public.community_list_online_members() to authenticated;
grant execute on function public.community_list_registered_members() to authenticated;
