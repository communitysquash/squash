-- Friends with presence, including unregistered friends (migration 077).
--
-- community_friends_with_presence (076) inner-joined member_profiles, so
-- friends without accounts (friend_player_key set, friend_user_id null)
-- were missing. This rebuilds it on the same friend_rows logic as
-- community_list_friends (migration 016): left join accounts, fall back
-- to the friend's player key and stats name. Also adds
-- community_conversation_with_player for chatting with a friend who has
-- no account yet (messages addressed to their player key, migration 074).

drop function if exists public.community_friends_with_presence();

create function public.community_friends_with_presence()
returns table (
  friend_user_id uuid,
  friend_key text,
  friend_name text,
  player_key text,
  profile_available boolean,
  online boolean,
  unread_count bigint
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
      where message.sender_user_id = friendship.friend_user_id
        and message.recipient_user_id = (select auth.uid())
        and message.read_at is null
    ) as unread_count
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

create or replace function public.community_conversation_with_player(
  target_player_key text,
  limit_count integer default 100
)
returns table (
  message_id uuid,
  sender_user_id uuid,
  subject text,
  body text,
  created_at timestamptz,
  read_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  resolved_target text := public.community_resolve_player_key(target_player_key);
begin
  if not public.community_has_linked_player() then
    raise exception 'A linked player profile is required to chat';
  end if;

  return query
  select
    recent.message_id,
    recent.sender_user_id,
    recent.subject,
    recent.body,
    recent.created_at,
    recent.read_at
  from (
    select message.*
    from public.community_messages as message
    left join public.member_profiles as sender_profile
      on sender_profile.user_id = message.sender_user_id
    where message.kind = 'private'
      and (
        (
          message.sender_user_id = (select auth.uid())
          and message.recipient_player_key is not null
          and public.community_resolve_player_key(message.recipient_player_key) = resolved_target
        )
        or (
          message.recipient_user_id = (select auth.uid())
          and sender_profile.player_key is not null
          and public.community_resolve_player_key(sender_profile.player_key) = resolved_target
        )
      )
    order by message.created_at desc, message.message_id desc
    limit greatest(1, least(coalesce(limit_count, 100), 500))
  ) as recent
  order by recent.created_at, recent.message_id;
end;
$$;

revoke all on function public.community_friends_with_presence() from public, anon, authenticated;
revoke all on function public.community_conversation_with_player(text, integer) from public, anon, authenticated;
grant execute on function public.community_friends_with_presence() to authenticated;
grant execute on function public.community_conversation_with_player(text, integer) to authenticated;
