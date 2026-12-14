-- Private messages and system messages (migration 068 follow-up: 071).
-- See docs/groups.md.
--
-- community_messages holds private messages between linked members and
-- system messages (sender null). Group invites/applications/responses and
-- role changes generate system messages via triggers below, each linking
-- back into the members area (link_page is a page id, e.g. 'groups').

create table public.community_messages (
  message_id uuid primary key default gen_random_uuid(),
  sender_user_id uuid references auth.users (id) on delete set null,
  recipient_user_id uuid not null references auth.users (id) on delete cascade,
  kind text not null check (kind in ('private', 'system')),
  subject text not null check (char_length(btrim(subject)) between 1 and 120),
  body text not null check (char_length(btrim(body)) between 1 and 5000),
  link_page text,
  link_label text,
  group_id uuid references public.community_groups (group_id) on delete cascade,
  created_at timestamptz not null default now(),
  read_at timestamptz
);

create index if not exists community_messages_recipient_idx
  on public.community_messages (recipient_user_id, created_at desc);

create index if not exists community_messages_unread_idx
  on public.community_messages (recipient_user_id)
  where read_at is null;

alter table public.community_messages enable row level security;
revoke all on public.community_messages from public, anon, authenticated;

create or replace function public.community_my_unread_count()
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select count(*)
  from public.community_messages as message
  where message.recipient_user_id = (select auth.uid())
    and message.read_at is null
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
begin
  update public.community_messages
  set read_at = now()
  where recipient_user_id = (select auth.uid())
    and read_at is null;
  get diagnostics updated_count = row_count;
  return updated_count;
end;
$$;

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
  if not public.community_has_linked_player() then
    raise exception 'A linked player profile is required to send messages';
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

create or replace function public.community_group_message_notify()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  group_name_value text;
  actor_name text;
  notify_user_id uuid;
begin
  select groups.name into group_name_value
  from public.community_groups as groups
  where groups.group_id = new.group_id;

  if tg_op = 'INSERT' then
    if new.kind = 'invite' then
      insert into public.community_messages (
        sender_user_id, recipient_user_id, kind, subject, body, link_page, link_label, group_id
      ) values (
        null,
        new.user_id,
        'system',
        'Group invitation',
        format(
          '%s invited you to join %s. Open Groups to accept or decline.',
          public.community_member_name(new.requested_by),
          group_name_value
        ),
        'groups',
        'Open Groups',
        new.group_id
      );
    else
      for notify_user_id in
        select members.user_id
        from public.community_group_members as members
        where members.group_id = new.group_id
          and members.role in ('owner', 'admin')
      loop
        insert into public.community_messages (
          sender_user_id, recipient_user_id, kind, subject, body, link_page, link_label, group_id
        ) values (
          null,
          notify_user_id,
          'system',
          'New group application',
          format(
            '%s applied to join %s. Open Groups to approve or decline.',
            public.community_member_name(new.user_id),
            group_name_value
          ),
          'groups',
          'Open Groups',
          new.group_id
        );
      end loop;
    end if;
    return new;
  end if;

  -- UPDATE: a pending request was answered.
  if old.status = 'pending' and new.status <> 'pending' then
    notify_user_id := case
      when new.kind = 'invite' then new.requested_by
      else new.user_id
    end;
    actor_name := public.community_member_name(new.responded_by);

    if notify_user_id is not null and notify_user_id <> new.responded_by then
      insert into public.community_messages (
        sender_user_id, recipient_user_id, kind, subject, body, link_page, link_label, group_id
      ) values (
        null,
        notify_user_id,
        'system',
        case new.kind
          when 'invite' then
            case new.status
              when 'accepted' then 'Group invitation accepted'
              else 'Group invitation declined'
            end
          else
            case new.status
              when 'accepted' then 'Group application approved'
              else 'Group application declined'
            end
        end,
        format(
          '%s %s your %s for %s.',
          actor_name,
          case new.status when 'accepted' then 'accepted' else 'declined' end,
          case new.kind when 'invite' then 'invitation' else 'application' end,
          group_name_value
        ),
        'groups',
        'Open Groups',
        new.group_id
      );
    end if;
  end if;

  return new;
end;
$$;

drop trigger if exists community_group_request_messages
  on public.community_group_requests;
create trigger community_group_request_messages
after insert or update on public.community_group_requests
for each row execute function public.community_group_message_notify();

create or replace function public.community_group_role_message()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  group_name_value text;
begin
  if tg_op <> 'UPDATE' or old.role = new.role then
    return new;
  end if;

  select groups.name into group_name_value
  from public.community_groups as groups
  where groups.group_id = new.group_id;

  insert into public.community_messages (
    sender_user_id, recipient_user_id, kind, subject, body, link_page, link_label, group_id
  ) values (
    null,
    new.user_id,
    'system',
    'Group role updated',
    format(
      'You are now %s in %s.',
      case new.role when 'owner' then 'the owner' when 'admin' then 'a group admin' else 'a member' end,
      group_name_value
    ),
    'groups',
    'Open Groups',
    new.group_id
  );

  return new;
end;
$$;

drop trigger if exists community_group_role_messages
  on public.community_group_members;
create trigger community_group_role_messages
after update of role on public.community_group_members
for each row execute function public.community_group_role_message();

revoke all on function public.community_my_unread_count() from public, anon, authenticated;
revoke all on function public.community_list_my_messages(integer) from public, anon, authenticated;
revoke all on function public.community_mark_messages_read() from public, anon, authenticated;
revoke all on function public.community_send_private_message(uuid, text, text) from public, anon, authenticated;
revoke all on function public.community_group_message_notify() from public, anon, authenticated;
revoke all on function public.community_group_role_message() from public, anon, authenticated;

grant execute on function public.community_my_unread_count() to authenticated;
grant execute on function public.community_list_my_messages(integer) to authenticated;
grant execute on function public.community_mark_messages_read() to authenticated;
grant execute on function public.community_send_private_message(uuid, text, text) to authenticated;
