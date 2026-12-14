-- Friends drawer: presence-aware friend list and conversations (migration 076).
-- See docs/architecture.md (presence) and docs/groups.md (messages).

create or replace function public.community_friends_with_presence()
returns table (
  friend_user_id uuid,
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
  select
    friendship.friend_user_id,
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
    end as player_key,
    profile.share_competition_stats and profile.player_key is not null as profile_available,
    exists (
      select 1
      from public.community_presence as presence
      where presence.user_id = friendship.friend_user_id
        and presence.last_seen_at >= now() - interval '15 minutes'
    ) as online,
    (
      select count(*)
      from public.community_messages as message
      where message.sender_user_id = friendship.friend_user_id
        and message.recipient_user_id = (select auth.uid())
        and message.read_at is null
    ) as unread_count
  from public.community_friends as friendship
  join public.member_profiles as profile
    on profile.user_id = friendship.friend_user_id
  where friendship.user_id = (select auth.uid())
  order by online desc, lower(coalesce(profile.display_name, '')), friendship.friend_user_id;
$$;

create or replace function public.community_conversation_with(
  target_user_id uuid,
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
    where message.kind = 'private'
      and (
        (message.sender_user_id = (select auth.uid()) and message.recipient_user_id = target_user_id)
        or
        (message.sender_user_id = target_user_id and message.recipient_user_id = (select auth.uid()))
      )
    order by message.created_at desc, message.message_id desc
    limit greatest(1, least(coalesce(limit_count, 100), 500))
  ) as recent
  order by recent.created_at, recent.message_id;
end;
$$;

create or replace function public.community_mark_conversation_read(
  target_user_id uuid
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  updated_count integer;
begin
  update public.community_messages as message
  set read_at = now()
  where message.sender_user_id = target_user_id
    and message.recipient_user_id = (select auth.uid())
    and message.read_at is null;
  get diagnostics updated_count = row_count;
  return updated_count;
end;
$$;

revoke all on function public.community_friends_with_presence() from public, anon, authenticated;
revoke all on function public.community_conversation_with(uuid, integer) from public, anon, authenticated;
revoke all on function public.community_mark_conversation_read(uuid) from public, anon, authenticated;

grant execute on function public.community_friends_with_presence() to authenticated;
grant execute on function public.community_conversation_with(uuid, integer) to authenticated;
grant execute on function public.community_mark_conversation_read(uuid) to authenticated;
