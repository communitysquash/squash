-- Level badges in chat (migration 094).
--
-- Adds each friend's level (from player_summaries, keyed by resolved
-- player key) to community_friends_with_presence, and each sender's
-- level to community_group_chat_messages, so the friends drawer can
-- show a lime level circle next to names. No other behaviour changes.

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
  level integer
)
language sql
stable
security definer
set search_path = ''
as $$
  select *
  from (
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
    ) as level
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
  ) as friend_rows_list
  order by online desc, lower(friend_name), friend_user_id;
$$;

drop function if exists public.community_group_chat_messages(uuid, integer);
create function public.community_group_chat_messages(
  target_chat_id uuid,
  limit_count integer default 100
)
returns table (
  message_id uuid,
  sender_user_id uuid,
  sender_name text,
  sender_level integer,
  body text,
  created_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not exists (
    select 1
    from public.community_group_chat_members as members
    where members.chat_id = target_chat_id
      and members.user_id = (select auth.uid())
  ) and not public.is_member_admin() then
    raise exception 'Chat members only can view this conversation';
  end if;

  return query
  select
    recent.message_id,
    recent.sender_user_id,
    public.community_member_name(recent.sender_user_id),
    (
      select summaries.level
      from public.member_profiles as sender_profile
      join public.player_summaries as summaries
        on summaries.player_key = public.community_resolve_player_key(sender_profile.player_key)
      where sender_profile.user_id = recent.sender_user_id
    ),
    recent.body,
    recent.created_at
  from (
    select message.*
    from public.community_messages as message
    where message.group_chat_id = target_chat_id
    order by message.created_at desc, message.message_id desc
    limit greatest(1, least(coalesce(limit_count, 100), 500))
  ) as recent
  order by recent.created_at, recent.message_id;
end;
$$;

revoke all on function public.community_friends_with_presence() from public, anon, authenticated;
revoke all on function public.community_group_chat_messages(uuid, integer) from public, anon, authenticated;

grant execute on function public.community_friends_with_presence() to authenticated;
grant execute on function public.community_group_chat_messages(uuid, integer) to authenticated;
