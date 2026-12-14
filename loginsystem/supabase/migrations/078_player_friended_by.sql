-- People who friended a player (migration 078).
--
-- community_player_friended_by mirrors community_player_friends: where
-- that returns the target player's outgoing friends, this returns the
-- members whose friends lists include the target ("friended by"), in the
-- same shape, for the second section of the profile friends panel.

create or replace function public.community_player_friended_by(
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

  return coalesce(
    (
      with friender_rows as (
        select
          friendship.user_id as friender_user_id,
          public.community_resolve_player_key(profile.player_key) as resolved_friender_key,
          coalesce(profile.share_competition_stats, true) as share_competition_stats,
          profile.display_name
        from public.community_friends as friendship
        join public.member_profiles as profile
          on profile.user_id = friendship.user_id
        where public.community_resolve_player_key(
                coalesce(friendship.friend_player_key, profile.player_key)
              ) = v_resolved_key
           or (
                friendship.friend_player_key is null
                and profile.player_key is not null
                and public.community_resolve_player_key(profile.player_key) = v_resolved_key
              )
      ),
      enriched as (
        select
          row_data.friender_user_id,
          row_data.resolved_friender_key,
          row_data.share_competition_stats,
          coalesce(summary.level, 1)::integer as member_level,
          coalesce(summary.total_points, 0)::numeric as total_points,
          summary.rank as member_rank,
          case
            when row_data.share_competition_stats then
              coalesce(
                (
                  select min(stats.player_name)
                  from public.competition_stats as stats
                  where stats.player_key = row_data.resolved_friender_key
                ),
                (
                  select min(team.player_name)
                  from public.team_match_stats as team
                  where team.player_key = row_data.resolved_friender_key
                ),
                row_data.display_name,
                'Community player'
              )
            else coalesce(row_data.display_name, 'Community member')
          end as friend_name,
          avatar.object_path as approved_avatar_path
        from friender_rows as row_data
        left join public.player_summaries as summary
          on summary.player_key = row_data.resolved_friender_key
        left join lateral (
          select community_avatar.object_path
          from public.community_avatars as community_avatar
          where community_avatar.user_id = row_data.friender_user_id
            and community_avatar.status = 'approved'
          order by community_avatar.reviewed_at desc nulls last
          limit 1
        ) as avatar on true
      )
      select jsonb_agg(
        jsonb_build_object(
          'player_key', case
            when friend.resolved_friender_key is not null
              and friend.share_competition_stats
              then friend.resolved_friender_key
            else null
          end,
          'profile_available',
            friend.resolved_friender_key is not null
              and friend.share_competition_stats,
          'friend_name', friend.friend_name,
          'member_level', friend.member_level,
          'total_points', friend.total_points,
          'member_rank', friend.member_rank,
          'approved_avatar_path', friend.approved_avatar_path
        )
        order by lower(friend.friend_name), friend.resolved_friender_key
      )
      from enriched as friend
    ),
    '[]'::jsonb
  );
end;
$$;

revoke all on function public.community_player_friended_by(text)
  from public, anon, authenticated;
grant execute on function public.community_player_friended_by(text)
  to authenticated;
