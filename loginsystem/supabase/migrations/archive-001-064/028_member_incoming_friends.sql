-- List members who have added the signed-in member as a friend.

create or replace function public.community_list_incoming_friends()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'friend_user_id', profile.user_id,
        'player_key',
          case
            when coalesce(profile.share_competition_stats, true)
              then profile.player_key
            else null
          end,
        'linked_player', profile.player_key is not null,
        'profile_available',
          coalesce(profile.share_competition_stats, true)
          and profile.player_key is not null,
        'friend_name',
          case
            when coalesce(profile.share_competition_stats, true) then coalesce(
              (
                select min(stats.player_name)
                from public.competition_stats as stats
                where stats.player_key = profile.player_key
              ),
              profile.display_name,
              'Community member'
            )
            else coalesce(profile.display_name, 'Community member')
          end,
        'member_level', coalesce(summary.level, 1),
        'total_points',
          case
            when coalesce(profile.share_competition_stats, true)
              then coalesce(summary.total_points, 0)
            else null
          end,
        'member_rank',
          case
            when coalesce(profile.share_competition_stats, true)
              then summary.rank
            else null
          end,
        'approved_avatar_path', avatar.object_path
      )
      order by lower(
        case
          when coalesce(profile.share_competition_stats, true) then coalesce(
            (
              select min(stats.player_name)
              from public.competition_stats as stats
              where stats.player_key = profile.player_key
            ),
            profile.display_name,
            'Community member'
          )
          else coalesce(profile.display_name, 'Community member')
        end
      ), profile.user_id
    ),
    '[]'::jsonb
  )
  from public.community_friends as friendship
  join public.member_profiles as profile
    on profile.user_id = friendship.user_id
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
  where friendship.friend_user_id = (select auth.uid())
    and (select auth.uid()) is not null;
$$;

revoke all on function public.community_list_incoming_friends()
  from public, anon, authenticated;
grant execute on function public.community_list_incoming_friends()
  to authenticated;
