-- Return any visible player's friends list for the interactive profile header panel.

create or replace function public.community_player_friends(
  target_player_key text
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_viewer_user_id uuid := (select auth.uid());
  v_resolved_key text;
  v_target_user_id uuid;
begin
  if v_viewer_user_id is null then
    raise exception 'Sign in is required to view player friends';
  end if;

  v_resolved_key := public.community_resolve_player_key(target_player_key);

  if not exists (
    select 1
    from public.competition_stats as stats
    where stats.player_key = v_resolved_key
  ) and not exists (
    select 1
    from public.team_match_stats as team
    where team.player_key = v_resolved_key
  ) then
    raise exception 'Player profile not found';
  end if;

  if exists (
    select 1
    from public.member_profiles as profile
    where profile.player_key = v_resolved_key
      and not profile.share_competition_stats
  ) then
    raise exception 'This player profile is not available';
  end if;

  select profile.user_id
  into v_target_user_id
  from public.member_profiles as profile
  where profile.player_key = v_resolved_key;

  if v_target_user_id is null then
    return '[]'::jsonb;
  end if;

  return coalesce(
    (
      with friend_rows as (
        select
          friendship.friend_user_id,
          public.community_resolve_player_key(
            coalesce(friendship.friend_player_key, profile.player_key)
          ) as resolved_friend_key,
          profile.user_id is null as is_unregistered,
          coalesce(profile.share_competition_stats, true) as share_competition_stats,
          profile.display_name
        from public.community_friends as friendship
        left join public.member_profiles as profile
          on profile.user_id = friendship.friend_user_id
        where friendship.user_id = v_target_user_id
      ),
      enriched as (
        select
          row_data.friend_user_id,
          row_data.resolved_friend_key,
          row_data.is_unregistered,
          row_data.share_competition_stats,
          coalesce(summary.level, 1)::integer as member_level,
          coalesce(summary.total_points, 0)::numeric as total_points,
          summary.rank as member_rank,
          case
            when row_data.is_unregistered or row_data.share_competition_stats then
              coalesce(
                (
                  select min(stats.player_name)
                  from public.competition_stats as stats
                  where stats.player_key = row_data.resolved_friend_key
                ),
                (
                  select min(team.player_name)
                  from public.team_match_stats as team
                  where team.player_key = row_data.resolved_friend_key
                ),
                row_data.display_name,
                'Community player'
              )
            else coalesce(row_data.display_name, 'Community member')
          end as friend_name,
          avatar.object_path as approved_avatar_path
        from friend_rows as row_data
        left join public.player_summaries as summary
          on summary.player_key = row_data.resolved_friend_key
        left join lateral (
          select community_avatar.object_path
          from public.community_avatars as community_avatar
          where community_avatar.user_id = row_data.friend_user_id
            and community_avatar.status = 'approved'
          order by community_avatar.reviewed_at desc nulls last
          limit 1
        ) as avatar on true
      )
      select jsonb_agg(
        jsonb_build_object(
          'player_key', case
            when friend.resolved_friend_key is not null
              and (friend.is_unregistered or friend.share_competition_stats)
              then friend.resolved_friend_key
            else null
          end,
          'profile_available',
            friend.resolved_friend_key is not null
              and (friend.is_unregistered or friend.share_competition_stats),
          'friend_name', friend.friend_name,
          'member_level', friend.member_level,
          'total_points', friend.total_points,
          'member_rank', friend.member_rank,
          'approved_avatar_path', friend.approved_avatar_path
        )
        order by lower(friend.friend_name), friend.resolved_friend_key
      )
      from enriched as friend
    ),
    '[]'::jsonb
  );
end;
$$;

revoke all on function public.community_player_friends(text)
  from public, anon, authenticated;
grant execute on function public.community_player_friends(text)
  to authenticated;
