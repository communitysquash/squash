-- Group chats (migration 086). See docs/groups.md.
--
-- A group chat is a private multi-person conversation in the Friends
-- drawer (not a community_group — those are the listed teams/clubs).
-- Creating one needs the new create_group_chat power (level 8);
-- participating needs membership only. Messages live in
-- community_messages with kind 'group_chat' and group_chat_id set, and
-- deliberately do not appear in the Messages inbox (the drawer is the
-- conversation surface; the envelope badge still counts them unread).

insert into public.community_progression_rules (
  ability_id,
  minimum_level,
  description,
  is_live
) values (
  'create_group_chat',
  8,
  'Start a group chat',
  true
)
on conflict (ability_id) do update
set
  minimum_level = excluded.minimum_level,
  description = excluded.description,
  is_live = excluded.is_live;

create table if not exists public.community_group_chats (
  chat_id uuid primary key default gen_random_uuid(),
  name text check (name is null or char_length(btrim(name)) between 1 and 80),
  created_by uuid not null references auth.users (id) on delete cascade,
  created_at timestamptz not null default now()
);

create table if not exists public.community_group_chat_members (
  chat_id uuid not null references public.community_group_chats (chat_id) on delete cascade,
  user_id uuid not null references auth.users (id) on delete cascade,
  joined_at timestamptz not null default now(),
  last_read_at timestamptz,
  primary key (chat_id, user_id)
);

alter table public.community_messages
  add column if not exists group_chat_id uuid references public.community_group_chats (chat_id) on delete cascade;

alter table public.community_messages
  drop constraint if exists community_messages_recipient_check;

alter table public.community_messages
  add constraint community_messages_recipient_check
  check (
    recipient_user_id is not null
    or recipient_player_key is not null
    or group_chat_id is not null
  );

alter table public.community_messages
  drop constraint if exists community_messages_kind_check;

alter table public.community_messages
  add constraint community_messages_kind_check
  check (kind in ('private', 'system', 'group_chat'));

create index if not exists community_messages_group_chat_idx
  on public.community_messages (group_chat_id, created_at desc)
  where group_chat_id is not null;

alter table public.community_group_chats enable row level security;
alter table public.community_group_chat_members enable row level security;
revoke all on public.community_group_chats from public, anon, authenticated;
revoke all on public.community_group_chat_members from public, anon, authenticated;

create or replace function public.community_list_my_group_chats()
returns table (
  chat_id uuid,
  name text,
  member_names text[],
  member_user_ids uuid[],
  last_message_at timestamptz,
  last_message_preview text,
  unread_count bigint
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
  with chat_rows as (
    select
      chats.chat_id,
      chats.name,
      (
        select array_agg(
          coalesce(member_profile.display_name, public.community_member_name(member_rows.user_id))
          order by lower(coalesce(member_profile.display_name, ''))
        )
        from public.community_group_chat_members as member_rows
        left join public.member_profiles as member_profile
          on member_profile.user_id = member_rows.user_id
        where member_rows.chat_id = chats.chat_id
          and member_rows.user_id <> (select auth.uid())
      ) as member_names,
      (
        select array_agg(member_rows.user_id)
        from public.community_group_chat_members as member_rows
        where member_rows.chat_id = chats.chat_id
      ) as member_user_ids,
      last_message.created_at as last_message_at,
      last_message.body as last_message_preview,
      (
        select count(*)
        from public.community_messages as message
        where message.group_chat_id = chats.chat_id
          and message.sender_user_id <> (select auth.uid())
          and (
            my_membership.last_read_at is null
            or message.created_at > my_membership.last_read_at
          )
      ) as unread_count
    from public.community_group_chats as chats
    join public.community_group_chat_members as my_membership
      on my_membership.chat_id = chats.chat_id
     and my_membership.user_id = (select auth.uid())
    left join lateral (
      select msg.created_at, msg.body
      from public.community_messages as msg
      where msg.group_chat_id = chats.chat_id
      order by msg.created_at desc, msg.message_id desc
      limit 1
    ) as last_message on true
  )
  select
    chat_rows.chat_id,
    chat_rows.name,
    coalesce(chat_rows.member_names, '{}'::text[]),
    coalesce(chat_rows.member_user_ids, '{}'::uuid[]),
    chat_rows.last_message_at,
    chat_rows.last_message_preview,
    chat_rows.unread_count
  from chat_rows
  order by chat_rows.last_message_at desc nulls last, chat_rows.chat_id;
end;
$$;

create or replace function public.community_create_group_chat(
  member_user_ids uuid[],
  chat_name text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  new_chat_id uuid;
  distinct_targets uuid[];
begin
  if not public.community_can_use('create_group_chat') then
    raise exception 'Group chats unlock at level 8';
  end if;
  if member_user_ids is null or cardinality(member_user_ids) < 1 then
    raise exception 'Pick at least one person for the group chat';
  end if;
  if cardinality(member_user_ids) > 20 then
    raise exception 'Group chats can include at most 20 people';
  end if;
  if chat_name is not null and char_length(btrim(chat_name)) not between 1 and 80 then
    raise exception 'Group chat names must be between 1 and 80 characters';
  end if;

  select array_agg(distinct target_id)
  into distinct_targets
  from unnest(member_user_ids) as target_id
  where target_id <> (select auth.uid());

  if distinct_targets is null or cardinality(distinct_targets) = 0 then
    raise exception 'Pick at least one other person for the group chat';
  end if;

  if exists (
    select 1
    from unnest(distinct_targets) as target_id
    where not exists (
      select 1
      from public.member_profiles as profile
      where profile.user_id = target_id
        and profile.player_key is not null
    )
  ) then
    raise exception 'Everyone in a group chat must have a linked player profile';
  end if;

  insert into public.community_group_chats (name, created_by)
  values (nullif(btrim(coalesce(chat_name, '')), ''), (select auth.uid()))
  returning chat_id into new_chat_id;

  insert into public.community_group_chat_members (chat_id, user_id)
  values (new_chat_id, (select auth.uid()));

  insert into public.community_group_chat_members (chat_id, user_id)
  select new_chat_id, target_id
  from unnest(distinct_targets) as target_id;

  return new_chat_id;
end;
$$;

create or replace function public.community_group_chat_messages(
  target_chat_id uuid,
  limit_count integer default 100
)
returns table (
  message_id uuid,
  sender_user_id uuid,
  sender_name text,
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

create or replace function public.community_mark_group_chat_read(
  target_chat_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.community_group_chat_members as members
  set last_read_at = now()
  where members.chat_id = target_chat_id
    and members.user_id = (select auth.uid());

  if not found then
    raise exception 'Chat members only can open this conversation';
  end if;
end;
$$;

create or replace function public.community_add_group_chat_member(
  target_chat_id uuid,
  target_user_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (
    select 1
    from public.community_group_chat_members as members
    where members.chat_id = target_chat_id
      and members.user_id = (select auth.uid())
  ) then
    raise exception 'Chat members only can add people';
  end if;
  if not exists (
    select 1
    from public.member_profiles as profile
    where profile.user_id = target_user_id
      and profile.player_key is not null
  ) then
    raise exception 'That member does not have a linked player profile';
  end if;

  insert into public.community_group_chat_members (chat_id, user_id)
  values (target_chat_id, target_user_id)
  on conflict (chat_id, user_id) do nothing;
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

revoke all on function public.community_list_my_group_chats() from public, anon, authenticated;
revoke all on function public.community_create_group_chat(uuid[], text) from public, anon, authenticated;
revoke all on function public.community_group_chat_messages(uuid, integer) from public, anon, authenticated;
revoke all on function public.community_send_group_chat_message(uuid, text) from public, anon, authenticated;
revoke all on function public.community_mark_group_chat_read(uuid) from public, anon, authenticated;
revoke all on function public.community_add_group_chat_member(uuid, uuid) from public, anon, authenticated;
revoke all on function public.community_my_unread_count() from public, anon, authenticated;

grant execute on function public.community_list_my_group_chats() to authenticated;
grant execute on function public.community_create_group_chat(uuid[], text) to authenticated;
grant execute on function public.community_group_chat_messages(uuid, integer) to authenticated;
grant execute on function public.community_send_group_chat_message(uuid, text) to authenticated;
grant execute on function public.community_mark_group_chat_read(uuid) to authenticated;
grant execute on function public.community_add_group_chat_member(uuid, uuid) to authenticated;
grant execute on function public.community_my_unread_count() to authenticated;
