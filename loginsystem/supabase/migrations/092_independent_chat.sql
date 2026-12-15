-- Independent chat system (migration 092).
--
-- Friends-drawer 1:1 chats previously borrowed the private-message
-- system (kind 'private'), so chat messages also appeared in the
-- Messages page inbox/sent lists and the envelope count. Chat is now
-- its own stream (kind 'chat', like group chats):
--   * drawer sends use community_send_chat_message /
--     community_send_chat_message_to_player;
--   * existing drawer threads (private rows with the drawer's fixed
--     subject 'Message') are converted to kind 'chat';
--   * the Messages inbox, sent list and envelope unread count exclude
--     kind 'chat' (formal PMs composed on the Messages page and system
--     messages are unchanged);
--   * conversation reads, mark-read and per-friend unread counts in the
--     drawer only count kind 'chat'.
-- Chat unread notifications live in the friends system itself: the
-- per-friend badges, the drawer header badge and the Friends button
-- badge.

alter table public.community_messages
  drop constraint if exists community_messages_kind_check;

alter table public.community_messages
  add constraint community_messages_kind_check
  check (kind in ('private', 'system', 'group_chat', 'chat'));

update public.community_messages
set kind = 'chat'
where kind = 'private'
  and subject = 'Message';

create or replace function public.community_send_chat_message(
  recipient_user_id uuid,
  message_subject text,
  message_body text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_recipient_id alias for $1;
  subject_text alias for $2;
  body_text alias for $3;
  new_message_id uuid;
begin
  if not public.community_can_use('private_messages') then
    raise exception 'Private messaging unlocks at level 6';
  end if;
  if target_recipient_id = (select auth.uid()) then
    raise exception 'You cannot message yourself';
  end if;
  if not exists (
    select 1
    from public.member_profiles as profile
    where profile.user_id = target_recipient_id
      and profile.player_key is not null
  ) then
    raise exception 'That member cannot receive messages';
  end if;
  if char_length(trim(subject_text)) not between 1 and 120 then
    raise exception 'Subjects must be between 1 and 120 characters';
  end if;
  if char_length(trim(body_text)) not between 1 and 5000 then
    raise exception 'Messages must be between 1 and 5000 characters';
  end if;

  select message.message_id into new_message_id
  from public.community_messages as message
  where message.sender_user_id = (select auth.uid())
    and message.recipient_user_id = target_recipient_id
    and message.kind = 'chat'
    and message.body = trim(body_text)
    and message.created_at > now() - interval '3 seconds'
  order by message.created_at desc
  limit 1;
  if new_message_id is not null then
    return new_message_id;
  end if;

  insert into public.community_messages (
    sender_user_id,
    recipient_user_id,
    kind,
    subject,
    body
  ) values (
    (select auth.uid()),
    target_recipient_id,
    'chat',
    'Message',
    trim(body_text)
  )
  returning message_id into new_message_id;

  return new_message_id;
end;
$$;

create or replace function public.community_send_chat_message_to_player(
  target_player_key text,
  message_subject text,
  message_body text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_key alias for $1;
  subject_text alias for $2;
  body_text alias for $3;
  new_message_id uuid;
  resolved_target text := public.community_resolve_player_key(target_key);
  sender_player_key text;
begin
  if not public.community_can_use('private_messages') then
    raise exception 'Private messaging unlocks at level 6';
  end if;

  select public.community_resolve_player_key(profile.player_key)
  into sender_player_key
  from public.member_profiles as profile
  where profile.user_id = (select auth.uid())
    and profile.player_key is not null;

  if sender_player_key is not null and sender_player_key = resolved_target then
    raise exception 'You cannot message yourself';
  end if;

  if resolved_target is null or resolved_target = '' or not (
    exists (
      select 1 from public.community_players as players
      where players.player_key = resolved_target
    )
    or exists (
      select 1 from public.competition_stats as stats
      where public.community_resolve_player_key(stats.player_key) = resolved_target
    )
    or exists (
      select 1 from public.team_match_stats as stats
      where public.community_resolve_player_key(stats.player_key) = resolved_target
    )
  ) then
    raise exception 'Player not found';
  end if;

  if char_length(trim(subject_text)) not between 1 and 120 then
    raise exception 'Subjects must be between 1 and 120 characters';
  end if;
  if char_length(trim(body_text)) not between 1 and 5000 then
    raise exception 'Messages must be between 1 and 5000 characters';
  end if;

  select message.message_id into new_message_id
  from public.community_messages as message
  where message.sender_user_id = (select auth.uid())
    and message.recipient_player_key = resolved_target
    and message.kind = 'chat'
    and message.body = trim(body_text)
    and message.created_at > now() - interval '3 seconds'
  order by message.created_at desc
  limit 1;
  if new_message_id is not null then
    return new_message_id;
  end if;

  insert into public.community_messages (
    sender_user_id,
    recipient_user_id,
    recipient_player_key,
    kind,
    subject,
    body
  ) values (
    (select auth.uid()),
    null,
    resolved_target,
    'chat',
    'Message',
    trim(body_text)
  )
  returning message_id into new_message_id;

  return new_message_id;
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
    where message.kind = 'chat'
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
    where message.kind = 'chat'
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
  where message.kind = 'chat'
    and message.sender_user_id = target_user_id
    and message.recipient_user_id = (select auth.uid())
    and message.read_at is null;
  get diagnostics updated_count = row_count;
  return updated_count;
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
        and message.kind <> 'chat'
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
  where message.kind in ('private', 'system')
    and message.recipient_deleted_at is null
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
      where message.kind = 'chat'
        and message.sender_user_id = friendship.friend_user_id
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

revoke all on function public.community_send_chat_message(uuid, text, text) from public, anon, authenticated;
revoke all on function public.community_send_chat_message_to_player(text, text, text) from public, anon, authenticated;
revoke all on function public.community_conversation_with(uuid, integer) from public, anon, authenticated;
revoke all on function public.community_conversation_with_player(text, integer) from public, anon, authenticated;
revoke all on function public.community_mark_conversation_read(uuid) from public, anon, authenticated;
revoke all on function public.community_my_unread_count() from public, anon, authenticated;
revoke all on function public.community_list_my_messages(integer) from public, anon, authenticated;
revoke all on function public.community_friends_with_presence() from public, anon, authenticated;

grant execute on function public.community_send_chat_message(uuid, text, text) to authenticated;
grant execute on function public.community_send_chat_message_to_player(text, text, text) to authenticated;
grant execute on function public.community_conversation_with(uuid, integer) to authenticated;
grant execute on function public.community_conversation_with_player(text, integer) to authenticated;
grant execute on function public.community_mark_conversation_read(uuid) to authenticated;
grant execute on function public.community_my_unread_count() to authenticated;
grant execute on function public.community_list_my_messages(integer) to authenticated;
grant execute on function public.community_friends_with_presence() to authenticated;
