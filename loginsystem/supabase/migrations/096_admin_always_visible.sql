-- Admins are always in everyone's friends list (migration 096).
--
-- So members can always see when an admin (e.g. Paul) is online and
-- message them straight from the friends drawer, site admins are added
-- to every member's friends list *virtually*: the read functions union
-- admin profiles in at query time (skipping admins the user has already
-- friended for real). No community_friends rows are created, so admin
-- presence never counts toward anyone's friend limit, cannot be
-- removed, and future admins (or demotions) take effect immediately.
--
-- community_friends_with_presence gains is_admin and sorts admins
-- first within the online/offline groups; community_list_friends gains
-- is_admin in its JSON (friends_used still counts real rows only).

drop function if exists public.community_friends_with_presence();
create function public.community_friends_with_presence()
returns table (
  friend_user_id uuid,
  friend_key text,
  friend_name text,
  player_key text,
  profile_available boolean,
  online boolean,
  unread_count bigint,
  level integer,
  is_admin boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  with real_rows as (
  select
    friendship.friend_user_id,
    coalesce(friendship.friend_player_key, profile.player_key) as friend_key,
    case
      when profile.user_id is null or profile.share_competition_stats then
        coalesce(
          (
            select min(stats.player_name)
            from public.competition_stats as stats
            where stats.player_key = coalesce(
              friendship.friend_player_key,
              profile.player_key
            )
          ),
          profile.display_name,
          'Community player'
        )
      else coalesce(profile.display_name, 'Community member')
    end as friend_name,
    case
      when coalesce(friendship.friend_player_key, profile.player_key) is not null
        and (profile.user_id is null or profile.share_competition_stats)
        then coalesce(friendship.friend_player_key, profile.player_key)
      else null
    end as player_key,
    coalesce(friendship.friend_player_key, profile.player_key) is not null
      and (profile.user_id is null or profile.share_competition_stats) as profile_available,
    exists (
      select 1
      from public.community_presence as presence
      where presence.last_seen_at >= now() - interval '15 minutes'
        and (
          presence.user_id = friendship.friend_user_id
          or (
            coalesce(friendship.friend_player_key, profile.player_key) is not null
            and presence.player_key = public.community_resolve_player_key(
              coalesce(friendship.friend_player_key, profile.player_key)
            )
          )
        )
    ) as online,
    (
      select count(*)
      from public.community_messages as message
      where message.kind = 'chat'
        and message.sender_user_id = friendship.friend_user_id
        and message.recipient_user_id = (select auth.uid())
        and message.read_at is null
        and message.recipient_deleted_at is null
    ) as unread_count,
    (
      select summaries.level
      from public.player_summaries as summaries
      where summaries.player_key = public.community_resolve_player_key(
        coalesce(friendship.friend_player_key, profile.player_key)
      )
    ) as level,
    coalesce(profile.role = 'admin', false) as is_admin
  from public.community_friends as friendship
  left join public.member_profiles as profile
    on profile.user_id = friendship.friend_user_id
  where friendship.user_id = (select auth.uid())
    and (
      exists (
        select 1
        from public.competition_stats as stats
        where stats.player_key = coalesce(
          friendship.friend_player_key,
          profile.player_key
        )
      )
      or friendship.friend_user_id is not null
    )
  ),
  admin_rows as (
  select
    profile.user_id as friend_user_id,
    profile.player_key as friend_key,
    case
      when profile.share_competition_stats then
        coalesce(
          (
            select min(stats.player_name)
            from public.competition_stats as stats
            where stats.player_key = profile.player_key
          ),
          profile.display_name,
          'Community member'
        )
      else coalesce(profile.display_name, 'Community member')
    end as friend_name,
    case
      when profile.player_key is not null and profile.share_competition_stats
        then profile.player_key
      else null
    end as player_key,
    profile.player_key is not null
      and coalesce(profile.share_competition_stats, false) as profile_available,
    exists (
      select 1
      from public.community_presence as presence
      where presence.last_seen_at >= now() - interval '15 minutes'
        and (
          presence.user_id = profile.user_id
          or (
            profile.player_key is not null
            and presence.player_key = public.community_resolve_player_key(
              profile.player_key
            )
          )
        )
    ) as online,
    (
      select count(*)
      from public.community_messages as message
      where message.kind = 'chat'
        and message.sender_user_id = profile.user_id
        and message.recipient_user_id = (select auth.uid())
        and message.read_at is null
        and message.recipient_deleted_at is null
    ) as unread_count,
    (
      select summaries.level
      from public.player_summaries as summaries
      where summaries.player_key = public.community_resolve_player_key(
        profile.player_key
      )
    ) as level,
    true as is_admin
  from public.member_profiles as profile
  where profile.role = 'admin'
    and profile.user_id <> (select auth.uid())
    and not exists (
      select 1
      from public.community_friends as friendship
      where friendship.user_id = (select auth.uid())
        and friendship.friend_user_id = profile.user_id
    )
  )
  select * from (
    select * from real_rows
    union all
    select * from admin_rows
  ) as combined_rows
  order by online desc, is_admin desc, lower(friend_name), friend_user_id;
$$;

drop function public.community_list_friends();
create function public.community_list_friends()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with viewer as (
    select
      coalesce(summary.level, 1)::integer as member_level,
      (
        select count(*)
        from public.community_friends as friendship
        where friendship.user_id = profile.user_id
      )::integer as friends_used
    from public.member_profiles as profile
    left join public.player_summaries as summary
      on summary.player_key = profile.player_key
    where profile.user_id = (select auth.uid())
  ),
  real_friend_rows as (
    select
      friendship.friend_user_id,
      coalesce(friendship.friend_player_key, profile.player_key) as friend_player_key,
      profile.user_id is null as is_unregistered,
      coalesce(profile.share_competition_stats, true) as share_competition_stats,
      coalesce(summary.level, 1)::integer as member_level,
      coalesce(summary.total_points, 0)::numeric as total_points,
      summary.rank as member_rank,
      case
        when profile.user_id is null or profile.share_competition_stats then
          coalesce(
            (
              select min(stats.player_name)
              from public.competition_stats as stats
              where stats.player_key = coalesce(
                friendship.friend_player_key,
                profile.player_key
              )
            ),
            profile.display_name,
            'Community player'
          )
        else coalesce(profile.display_name, 'Community member')
      end as friend_name,
      avatar.object_path as approved_avatar_path,
      friendship.created_at as friendship_created_at,
      coalesce(profile.role = 'admin', false) as is_admin
    from public.community_friends as friendship
    left join public.member_profiles as profile
      on profile.user_id = friendship.friend_user_id
    left join public.player_summaries as summary
      on summary.player_key = coalesce(friendship.friend_player_key, profile.player_key)
    left join lateral (
      select community_avatar.object_path
      from public.community_avatars as community_avatar
      where community_avatar.user_id = friendship.friend_user_id
        and community_avatar.status = 'approved'
      order by community_avatar.reviewed_at desc nulls last
      limit 1
    ) as avatar on true
    where friendship.user_id = (select auth.uid())
      and (
        exists (
          select 1
          from public.competition_stats as stats
          where stats.player_key = friendship.friend_player_key
        )
        or (
        friendship.user_id = (select auth.uid())
        and friendship.friend_player_key is null
        and friendship.friend_user_id is not null
        )
      )
  ),
  admin_friend_rows as (
    select
      profile.user_id as friend_user_id,
      profile.player_key as friend_player_key,
      false as is_unregistered,
      coalesce(profile.share_competition_stats, true) as share_competition_stats,
      coalesce(summary.level, 1)::integer as member_level,
      coalesce(summary.total_points, 0)::numeric as total_points,
      summary.rank as member_rank,
      case
        when profile.share_competition_stats then
          coalesce(
            (
              select min(stats.player_name)
              from public.competition_stats as stats
              where stats.player_key = profile.player_key
            ),
            profile.display_name,
            'Community member'
          )
        else coalesce(profile.display_name, 'Community member')
      end as friend_name,
      avatar.object_path as approved_avatar_path,
      now() as friendship_created_at,
      true as is_admin
    from public.member_profiles as profile
    left join public.player_summaries as summary
      on summary.player_key = profile.player_key
    left join lateral (
      select community_avatar.object_path
      from public.community_avatars as community_avatar
      where community_avatar.user_id = profile.user_id
        and community_avatar.status = 'approved'
      order by community_avatar.reviewed_at desc nulls last
      limit 1
    ) as avatar on true
    where profile.role = 'admin'
      and profile.user_id <> (select auth.uid())
      and not exists (
        select 1
        from public.community_friends as friendship
        where friendship.user_id = (select auth.uid())
          and friendship.friend_user_id = profile.user_id
      )
  ),
  friend_rows as (
    select * from real_friend_rows
    union all
    select * from admin_friend_rows
  )
  select jsonb_build_object(
    'member_level', coalesce((select viewer.member_level from viewer), 1),
    'friends_used', coalesce((select viewer.friends_used from viewer), 0),
    'friend_limit', coalesce((select viewer.member_level from viewer), 1) * 2 + 5,
    'friends', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'friend_user_id', friend.friend_user_id,
            'friend_key', friend.friend_player_key,
            'player_key', case
              when friend.friend_player_key is not null
                and (friend.is_unregistered or friend.share_competition_stats)
                then friend.friend_player_key
              else null
            end,
            'profile_available',
              friend.friend_player_key is not null
                and (friend.is_unregistered or friend.share_competition_stats),
            'friend_name', friend.friend_name,
            'member_level', friend.member_level,
            'total_points', friend.total_points,
            'member_rank', friend.member_rank,
            'approved_avatar_path', friend.approved_avatar_path,
            'friendship_created_at', friend.friendship_created_at,
            'is_admin', friend.is_admin
          )
          order by friend.is_admin desc, lower(friend.friend_name), friend.friend_player_key
        )
        from friend_rows as friend
      ),
      '[]'::jsonb
    )
  )
  where (select auth.uid()) is not null;
$$;

revoke all on function public.community_friends_with_presence() from public, anon, authenticated;
revoke all on function public.community_list_friends() from public, anon, authenticated;

grant execute on function public.community_friends_with_presence() to authenticated;
grant execute on function public.community_list_friends() to authenticated;
