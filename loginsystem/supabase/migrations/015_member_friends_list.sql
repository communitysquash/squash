-- Return the signed-in member's friends with profile and approved avatar data.

create or replace function public.community_list_friends()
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
  friend_rows as (
    select
      friendship.friend_user_id,
      profile.player_key,
      profile.share_competition_stats,
      coalesce(summary.level, 1)::integer as member_level,
      coalesce(summary.total_points, 0)::numeric as total_points,
      summary.rank as member_rank,
      coalesce(
        case
          when profile.share_competition_stats then (
            select min(stats.player_name)
            from public.competition_stats as stats
            where stats.player_key = profile.player_key
          )
        end,
        profile.display_name,
        'Community member'
      ) as friend_name,
      case
        when profile.share_competition_stats then profile.player_key
        else null
      end as public_player_key,
      avatar.object_path as approved_avatar_path,
      friendship.created_at as friendship_created_at
    from public.community_friends as friendship
    join public.member_profiles as profile
      on profile.user_id = friendship.friend_user_id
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
    where friendship.user_id = (select auth.uid())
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
            'player_key', friend.public_player_key,
            'profile_available',
              friend.share_competition_stats and friend.player_key is not null,
            'friend_name', friend.friend_name,
            'member_level', friend.member_level,
            'total_points', friend.total_points,
            'member_rank', friend.member_rank,
            'approved_avatar_path', friend.approved_avatar_path,
            'friendship_created_at', friend.friendship_created_at
          )
          order by lower(friend.friend_name), friend.friend_user_id
        )
        from friend_rows as friend
      ),
      '[]'::jsonb
    )
  )
  where (select auth.uid()) is not null;
$$;

revoke all on function public.community_list_friends()
  from public, anon, authenticated;
grant execute on function public.community_list_friends()
  to authenticated;
