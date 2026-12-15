-- Per-person message deletion (migration 088).
--
-- Deleting a message used to delete the shared row, removing it from the
-- other person's chat thread and inbox copy as well. Deletion is now
-- per-person: recipient_deleted_at / sender_deleted_at hide the message
-- only for the person who deleted it. Lists, conversations and unread
-- counts filter accordingly.

alter table public.community_messages
  add column if not exists recipient_deleted_at timestamptz,
  add column if not exists sender_deleted_at timestamptz;

create or replace function public.community_delete_my_message(
  target_message_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.community_messages as message
  set recipient_deleted_at = now()
  where message.message_id = target_message_id
    and message.recipient_user_id = (select auth.uid())
    and message.recipient_deleted_at is null;

  if found then
    return;
  end if;

  update public.community_messages as message
  set sender_deleted_at = now()
  where message.message_id = target_message_id
    and message.sender_user_id = (select auth.uid())
    and message.sender_deleted_at is null;

  if not found then
    raise exception 'Message not found';
  end if;
end;
$$;

create or replace function public.community_my_unread_count()
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select
    (
      select count(*)
      from public.community_messages as message
      where message.read_at is null
        and message.recipient_deleted_at is null
        and (
          message.recipient_user_id = (select auth.uid())
          or message.recipient_player_key = (
            select public.community_resolve_player_key(profile.player_key)
            from public.member_profiles as profile
            where profile.user_id = (select auth.uid())
              and profile.player_key is not null
          )
        )
    )
    +
    (
      select count(*)
      from public.community_messages as message
      join public.community_group_chat_members as members
        on members.chat_id = message.group_chat_id
       and members.user_id = (select auth.uid())
      where message.group_chat_id is not null
        and message.sender_user_id <> (select auth.uid())
        and (
          members.last_read_at is null
          or message.created_at > members.last_read_at
        )
    )
$$;

create or replace function public.community_list_my_messages(
  limit_count integer default 20
)
returns table (
  message_id uuid,
  sender_user_id uuid,
  sender_name text,
  kind text,
  subject text,
  body text,
  link_page text,
  link_label text,
  group_id uuid,
  created_at timestamptz,
  read_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  viewer_player_key text := (
    select public.community_resolve_player_key(profile.player_key)
    from public.member_profiles as profile
    where profile.user_id = (select auth.uid())
      and profile.player_key is not null
  );
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required to view messages';
  end if;

  return query
  select
    message.message_id,
    message.sender_user_id,
    case
      when message.sender_user_id is null then 'System'
      else public.community_member_name(message.sender_user_id)
    end,
    message.kind,
    message.subject,
    message.body,
    message.link_page,
    message.link_label,
    message.group_id,
    message.created_at,
    message.read_at
  from public.community_messages as message
  where message.recipient_deleted_at is null
    and (
      message.recipient_user_id = (select auth.uid())
      or (
        viewer_player_key is not null
        and message.recipient_player_key is not null
        and public.community_resolve_player_key(message.recipient_player_key) = viewer_player_key
      )
    )
  order by message.created_at desc, message.message_id desc
  limit greatest(1, least(coalesce(limit_count, 20), 100));
end;
$$;

create or replace function public.community_list_my_sent_messages(
  limit_count integer default 20
)
returns table (
  message_id uuid,
  recipient_user_id uuid,
  recipient_name text,
  subject text,
  body text,
  created_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required to view sent messages';
  end if;

  return query
  select
    message.message_id,
    message.recipient_user_id,
    case
      when message.recipient_user_id is not null
        then public.community_member_name(message.recipient_user_id)
      else coalesce(
        (
          select players.display_name
          from public.community_players as players
          where players.player_key
            = public.community_resolve_player_key(message.recipient_player_key)
        ),
        message.recipient_player_key
      )
    end,
    message.subject,
    message.body,
    message.created_at
  from public.community_messages as message
  where message.sender_user_id = (select auth.uid())
    and message.kind = 'private'
    and message.sender_deleted_at is null
  order by message.created_at desc, message.message_id desc
  limit greatest(1, least(coalesce(limit_count, 20), 100));
end;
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
      and (message.sender_user_id <> (select auth.uid()) or message.sender_deleted_at is null)
      and (message.recipient_user_id <> (select auth.uid()) or message.recipient_deleted_at is null)
    order by message.created_at desc, message.message_id desc
    limit greatest(1, least(coalesce(limit_count, 100), 500))
  ) as recent
  order by recent.created_at, recent.message_id;
end;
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
      and (message.sender_user_id <> (select auth.uid()) or message.sender_deleted_at is null)
      and (message.recipient_user_id <> (select auth.uid()) or message.recipient_deleted_at is null)
    order by message.created_at desc, message.message_id desc
    limit greatest(1, least(coalesce(limit_count, 100), 500))
  ) as recent
  order by recent.created_at, recent.message_id;
end;
$$;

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
        and message.recipient_deleted_at is null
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

revoke all on function public.community_delete_my_message(uuid) from public, anon, authenticated;
revoke all on function public.community_my_unread_count() from public, anon, authenticated;
revoke all on function public.community_list_my_messages(integer) from public, anon, authenticated;
revoke all on function public.community_list_my_sent_messages(integer) from public, anon, authenticated;
revoke all on function public.community_conversation_with(uuid, integer) from public, anon, authenticated;
revoke all on function public.community_conversation_with_player(text, integer) from public, anon, authenticated;
revoke all on function public.community_friends_with_presence() from public, anon, authenticated;

grant execute on function public.community_delete_my_message(uuid) to authenticated;
grant execute on function public.community_my_unread_count() to authenticated;
grant execute on function public.community_list_my_messages(integer) to authenticated;
grant execute on function public.community_list_my_sent_messages(integer) to authenticated;
grant execute on function public.community_conversation_with(uuid, integer) to authenticated;
grant execute on function public.community_conversation_with_player(text, integer) to authenticated;
grant execute on function public.community_friends_with_presence() to authenticated;
