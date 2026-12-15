-- Fix ambiguous column reference in community_send_private_message
-- (migration 090, fixes 089).
--
-- Migration 089's duplicate check compared
--   message.recipient_user_id = recipient_user_id
-- where the right-hand side is the function parameter. PostgreSQL
-- reported: column reference "recipient_user_id" is ambiguous, because
-- the parameter name matches the column. The parameter keeps its public
-- name (so the site's calls are unchanged) but the body now uses
-- positional aliases with distinct names. Behaviour is identical to 089.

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
    and message.kind = 'private'
    and message.subject = trim(subject_text)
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
    'private',
    trim(subject_text),
    trim(body_text)
  )
  returning message_id into new_message_id;

  return new_message_id;
end;
$$;

revoke all on function public.community_send_private_message(uuid, text, text) from public, anon, authenticated;
grant execute on function public.community_send_private_message(uuid, text, text) to authenticated;

-- The same alias hardening for the other two send paths from 089, so no
-- send route can hit an ambiguous reference:
-- community_send_private_message_to_player and
-- community_send_group_chat_message, behaviour unchanged.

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
    and message.kind = 'private'
    and message.subject = trim(subject_text)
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
    'private',
    trim(subject_text),
    trim(body_text)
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
  target_id alias for $1;
  body_text alias for $2;
  new_message_id uuid;
begin
  if not exists (
    select 1
    from public.community_group_chat_members as members
    where members.chat_id = target_id
      and members.user_id = (select auth.uid())
  ) then
    raise exception 'Chat members only can post in this conversation';
  end if;
  if char_length(trim(body_text)) not between 1 and 5000 then
    raise exception 'Messages must be between 1 and 5000 characters';
  end if;

  select message.message_id into new_message_id
  from public.community_messages as message
  where message.sender_user_id = (select auth.uid())
    and message.group_chat_id = target_id
    and message.kind = 'group_chat'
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
    body,
    group_chat_id
  ) values (
    (select auth.uid()),
    null,
    'group_chat',
    'Group chat',
    trim(body_text),
    target_id
  )
  returning message_id into new_message_id;

  update public.community_group_chat_members as members
  set last_read_at = now()
  where members.chat_id = target_id
    and members.user_id = (select auth.uid());

  return new_message_id;
end;
$$;

revoke all on function public.community_send_private_message_to_player(text, text, text) from public, anon, authenticated;
revoke all on function public.community_send_group_chat_message(uuid, text) from public, anon, authenticated;
grant execute on function public.community_send_private_message_to_player(text, text, text) to authenticated;
grant execute on function public.community_send_group_chat_message(uuid, text) to authenticated;
