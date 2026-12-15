-- Duplicate-send guard for chat/private messages (migration 089).
--
-- A double-clicking mouse (or Enter plus a click) could submit the same
-- chat message twice before the thread re-rendered. The three send
-- functions now check for an identical message from the same sender to
-- the same destination within the last 3 seconds and return its id
-- instead of inserting a copy. Genuine repeats after 3 seconds are
-- unaffected.

create or replace function public.community_send_private_message(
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
  new_message_id uuid;
begin
  if not public.community_can_use('private_messages') then
    raise exception 'Private messaging unlocks at level 6';
  end if;
  if recipient_user_id = (select auth.uid()) then
    raise exception 'You cannot message yourself';
  end if;
  if not exists (
    select 1
    from public.member_profiles as profile
    where profile.user_id = recipient_user_id
      and profile.player_key is not null
  ) then
    raise exception 'That member cannot receive messages';
  end if;
  if char_length(trim(message_subject)) not between 1 and 120 then
    raise exception 'Subjects must be between 1 and 120 characters';
  end if;
  if char_length(trim(message_body)) not between 1 and 5000 then
    raise exception 'Messages must be between 1 and 5000 characters';
  end if;

  select message.message_id into new_message_id
  from public.community_messages as message
  where message.sender_user_id = (select auth.uid())
    and message.recipient_user_id = recipient_user_id
    and message.kind = 'private'
    and message.subject = trim(message_subject)
    and message.body = trim(message_body)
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
    recipient_user_id,
    'private',
    trim(message_subject),
    trim(message_body)
  )
  returning message_id into new_message_id;

  return new_message_id;
end;
$$;

create or replace function public.community_send_private_message_to_player(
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
  new_message_id uuid;
  resolved_target text := public.community_resolve_player_key(target_player_key);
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

  if char_length(trim(message_subject)) not between 1 and 120 then
    raise exception 'Subjects must be between 1 and 120 characters';
  end if;
  if char_length(trim(message_body)) not between 1 and 5000 then
    raise exception 'Messages must be between 1 and 5000 characters';
  end if;

  select message.message_id into new_message_id
  from public.community_messages as message
  where message.sender_user_id = (select auth.uid())
    and message.recipient_player_key = resolved_target
    and message.kind = 'private'
    and message.subject = trim(message_subject)
    and message.body = trim(message_body)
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
    'private',
    trim(message_subject),
    trim(message_body)
  )
  returning message_id into new_message_id;

  return new_message_id;
end;
$$;

create or replace function public.community_send_group_chat_message(
  target_chat_id uuid,
  message_body text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  new_message_id uuid;
begin
  if not exists (
    select 1
    from public.community_group_chat_members as members
    where members.chat_id = target_chat_id
      and members.user_id = (select auth.uid())
  ) then
    raise exception 'Chat members only can post in this conversation';
  end if;
  if char_length(trim(message_body)) not between 1 and 5000 then
    raise exception 'Messages must be between 1 and 5000 characters';
  end if;

  select message.message_id into new_message_id
  from public.community_messages as message
  where message.sender_user_id = (select auth.uid())
    and message.group_chat_id = target_chat_id
    and message.kind = 'group_chat'
    and message.body = trim(message_body)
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
    body,
    group_chat_id
  ) values (
    (select auth.uid()),
    null,
    'group_chat',
    'Group chat',
    trim(message_body),
    target_chat_id
  )
  returning message_id into new_message_id;

  update public.community_group_chat_members as members
  set last_read_at = now()
  where members.chat_id = target_chat_id
    and members.user_id = (select auth.uid());

  return new_message_id;
end;
$$;

revoke all on function public.community_send_private_message(uuid, text, text) from public, anon, authenticated;
revoke all on function public.community_send_private_message_to_player(text, text, text) from public, anon, authenticated;
revoke all on function public.community_send_group_chat_message(uuid, text) from public, anon, authenticated;

grant execute on function public.community_send_private_message(uuid, text, text) to authenticated;
grant execute on function public.community_send_private_message_to_player(text, text, text) to authenticated;
grant execute on function public.community_send_group_chat_message(uuid, text) to authenticated;
