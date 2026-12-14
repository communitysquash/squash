-- Private messages to players without accounts yet (migration 074).
-- See docs/groups.md.
--
-- A private message can now be addressed to a player_key instead of a
-- user account: it waits (unread) until that player is linked to a
-- member account, at which point it appears in their inbox. Inbox,
-- unread-count, mark-read and sent listings match on either the account
-- or the resolved player key, so alias spellings route correctly too.

alter table public.community_messages
  alter column recipient_user_id drop not null,
  add column if not exists recipient_player_key text;

alter table public.community_messages
  add constraint community_messages_recipient_check
  check (recipient_user_id is not null or recipient_player_key is not null);

create index if not exists community_messages_recipient_player_idx
  on public.community_messages (recipient_player_key, created_at desc)
  where recipient_player_key is not null;

create or replace function public.community_my_unread_count()
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select count(*)
  from public.community_messages as message
  where message.read_at is null
    and (
      message.recipient_user_id = (select auth.uid())
      or message.recipient_player_key = (
        select public.community_resolve_player_key(profile.player_key)
        from public.member_profiles as profile
        where profile.user_id = (select auth.uid())
          and profile.player_key is not null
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
  where message.recipient_user_id = (select auth.uid())
     or (
       viewer_player_key is not null
       and message.recipient_player_key is not null
       and public.community_resolve_player_key(message.recipient_player_key) = viewer_player_key
     )
  order by message.created_at desc, message.message_id desc
  limit greatest(1, least(coalesce(limit_count, 20), 100));
end;
$$;

create or replace function public.community_mark_messages_read()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  updated_count integer;
  viewer_player_key text := (
    select public.community_resolve_player_key(profile.player_key)
    from public.member_profiles as profile
    where profile.user_id = (select auth.uid())
      and profile.player_key is not null
  );
begin
  update public.community_messages as message
  set read_at = now()
  where message.read_at is null
    and (
      message.recipient_user_id = (select auth.uid())
      or (
        viewer_player_key is not null
        and message.recipient_player_key is not null
        and public.community_resolve_player_key(message.recipient_player_key) = viewer_player_key
      )
    );
  get diagnostics updated_count = row_count;
  return updated_count;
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
  order by message.created_at desc, message.message_id desc
  limit greatest(1, least(coalesce(limit_count, 20), 100));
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

revoke all on function public.community_my_unread_count() from public, anon, authenticated;
revoke all on function public.community_list_my_messages(integer) from public, anon, authenticated;
revoke all on function public.community_mark_messages_read() from public, anon, authenticated;
revoke all on function public.community_list_my_sent_messages(integer) from public, anon, authenticated;
revoke all on function public.community_send_private_message_to_player(text, text, text) from public, anon, authenticated;

grant execute on function public.community_my_unread_count() to authenticated;
grant execute on function public.community_list_my_messages(integer) to authenticated;
grant execute on function public.community_mark_messages_read() to authenticated;
grant execute on function public.community_list_my_sent_messages(integer) to authenticated;
grant execute on function public.community_send_private_message_to_player(text, text, text) to authenticated;
