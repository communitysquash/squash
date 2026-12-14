-- Groups, group forum and Squash Levels Team Challenge entry (migration 068).
-- See docs/groups.md.
--
--   * New progression power `create_group` at level 10.
--   * Groups are listed inside the members area (not public outside it),
--     each with its own page. Anyone linked can apply to join; group
--     owners/admins (a group-local role, unrelated to site admins) can
--     invite, approve applications, set roles and remove members.
--   * The forum gains group-scoped topics (`group_id` null = global forum,
--     unchanged behaviour there).
--   * SLTC events carry entries per group: a group admin picks up to five
--     squad members and enters the group; entries close when the event
--     starts ("on the night"). Seeded with Fri 29 Jan 2027 18:20.

insert into public.community_progression_rules (
  ability_id,
  minimum_level,
  description,
  is_live
) values (
  'create_group',
  10,
  'Create a group',
  true
)
on conflict (ability_id) do update
set
  minimum_level = excluded.minimum_level,
  description = excluded.description,
  is_live = excluded.is_live;

create table public.community_groups (
  group_id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(btrim(name)) between 3 and 80),
  slug text not null unique check (slug <> ''),
  description text not null default '' check (char_length(description) <= 500),
  created_by uuid not null references auth.users (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.community_group_members (
  group_id uuid not null references public.community_groups (group_id) on delete cascade,
  user_id uuid not null references auth.users (id) on delete cascade,
  role text not null check (role in ('owner', 'admin', 'member')),
  joined_at timestamptz not null default now(),
  invited_by uuid references auth.users (id),
  primary key (group_id, user_id)
);

create table public.community_group_requests (
  request_id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.community_groups (group_id) on delete cascade,
  user_id uuid not null references auth.users (id) on delete cascade,
  kind text not null check (kind in ('invite', 'application')),
  requested_by uuid not null references auth.users (id),
  status text not null default 'pending' check (status in ('pending', 'accepted', 'declined')),
  created_at timestamptz not null default now(),
  responded_at timestamptz,
  responded_by uuid references auth.users (id)
);

create unique index if not exists community_group_pending_request_idx
  on public.community_group_requests (group_id, user_id, kind)
  where status = 'pending';

alter table public.community_topics
  add column if not exists group_id uuid references public.community_groups (group_id) on delete cascade;

create index if not exists community_topics_group_activity_idx
  on public.community_topics (group_id, is_sticky desc, updated_at desc);

create table public.community_sltc_events (
  event_id uuid primary key default gen_random_uuid(),
  title text not null,
  event_date date not null,
  starts_at timestamptz not null,
  entry_deadline timestamptz not null,
  notes text not null default '',
  created_at timestamptz not null default now()
);

create table public.community_sltc_entries (
  entry_id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.community_sltc_events (event_id) on delete cascade,
  group_id uuid not null references public.community_groups (group_id) on delete cascade,
  entered_by uuid not null references auth.users (id),
  squad_user_ids uuid[] not null check (cardinality(squad_user_ids) between 1 and 5),
  entered_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (event_id, group_id)
);

alter table public.community_groups enable row level security;
alter table public.community_group_members enable row level security;
alter table public.community_group_requests enable row level security;
alter table public.community_sltc_events enable row level security;
alter table public.community_sltc_entries enable row level security;

revoke all on public.community_groups from public, anon, authenticated;
revoke all on public.community_group_members from public, anon, authenticated;
revoke all on public.community_group_requests from public, anon, authenticated;
revoke all on public.community_sltc_events from public, anon, authenticated;
revoke all on public.community_sltc_entries from public, anon, authenticated;

insert into public.community_sltc_events (title, event_date, starts_at, entry_deadline, notes)
values (
  'Squash Levels Team Challenge',
  '2027-01-29',
  '2027-01-29 18:20:00 Europe/London',
  '2027-01-29 18:20:00 Europe/London',
  'Fridays 18:20-21:00. £5 for members / £8.75 for non-members, payable at the venue.'
),
(
  'Squash Levels Team Challenge',
  '2027-03-19',
  '2027-03-19 18:20:00 Europe/London',
  '2027-03-19 18:20:00 Europe/London',
  'Fridays 18:20-21:00. £5 for members / £8.75 for non-members, payable at the venue.'
);

create or replace function public.community_group_role(target_group_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select members.role
  from public.community_group_members as members
  where members.group_id = target_group_id
    and members.user_id = (select auth.uid())
$$;

create or replace function public.community_is_group_admin(target_group_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select public.is_member_admin()
    or coalesce(public.community_group_role(target_group_id), '') in ('owner', 'admin')
$$;

revoke all on function public.community_group_role(uuid) from public, anon, authenticated;
revoke all on function public.community_is_group_admin(uuid) from public, anon, authenticated;

create or replace function public.community_list_groups()
returns table (
  group_id uuid,
  name text,
  slug text,
  description text,
  creator_name text,
  member_count bigint,
  my_role text,
  my_request_status text,
  created_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.community_has_linked_player() then
    raise exception 'A linked player profile is required to view groups';
  end if;

  return query
  select
    groups.group_id,
    groups.name,
    groups.slug,
    groups.description,
    public.community_member_name(groups.created_by),
    (select count(*) from public.community_group_members as members
      where members.group_id = groups.group_id),
    public.community_group_role(groups.group_id),
    (
      select requests.kind || ':' || requests.status
      from public.community_group_requests as requests
      where requests.group_id = groups.group_id
        and requests.user_id = (select auth.uid())
      order by requests.created_at desc
      limit 1
    ),
    groups.created_at
  from public.community_groups as groups
  order by groups.name;
end;
$$;

create or replace function public.community_create_group(
  group_name text,
  group_description text default ''
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  new_group_id uuid;
  new_slug text;
  slug_candidate text;
  slug_suffix integer := 2;
begin
  if not public.community_can_use('create_group') then
    raise exception 'Creating a group needs a linked player account at level 10';
  end if;
  if char_length(btrim(group_name)) not between 3 and 80 then
    raise exception 'Group names must be between 3 and 80 characters';
  end if;
  if char_length(coalesce(group_description, '')) > 500 then
    raise exception 'Group descriptions must be at most 500 characters';
  end if;

  slug_candidate := trim(
    both '-'
    from regexp_replace(lower(btrim(group_name)), '[^a-z0-9]+', '-', 'g')
  );
  if slug_candidate = '' then
    slug_candidate := 'group';
  end if;
  new_slug := slug_candidate;
  while exists (select 1 from public.community_groups where slug = new_slug) loop
    new_slug := slug_candidate || '-' || slug_suffix;
    slug_suffix := slug_suffix + 1;
  end loop;

  insert into public.community_groups (name, slug, description, created_by)
  values (btrim(group_name), new_slug, coalesce(group_description, ''), (select auth.uid()))
  returning group_id into new_group_id;

  insert into public.community_group_members (group_id, user_id, role, invited_by)
  values (new_group_id, (select auth.uid()), 'owner', (select auth.uid()));

  return new_group_id;
end;
$$;

create or replace function public.community_get_group(target_group_id uuid)
returns table (
  group_id uuid,
  name text,
  slug text,
  description text,
  creator_name text,
  member_count bigint,
  my_role text,
  my_request_status text,
  created_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.community_has_linked_player() then
    raise exception 'A linked player profile is required to view groups';
  end if;

  return query
  select
    groups.group_id,
    groups.name,
    groups.slug,
    groups.description,
    public.community_member_name(groups.created_by),
    (select count(*) from public.community_group_members as members
      where members.group_id = groups.group_id),
    public.community_group_role(groups.group_id),
    (
      select requests.kind || ':' || requests.status
      from public.community_group_requests as requests
      where requests.group_id = groups.group_id
        and requests.user_id = (select auth.uid())
      order by requests.created_at desc
      limit 1
    ),
    groups.created_at
  from public.community_groups as groups
  where groups.group_id = target_group_id;
end;
$$;

create or replace function public.community_list_group_members(target_group_id uuid)
returns table (
  user_id uuid,
  display_name text,
  player_key text,
  role text,
  level integer,
  joined_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.community_has_linked_player() then
    raise exception 'A linked player profile is required to view groups';
  end if;
  if not exists (select 1 from public.community_groups where group_id = target_group_id) then
    raise exception 'Group not found';
  end if;

  return query
  select
    members.user_id,
    coalesce(profile.display_name, public.community_member_name(members.user_id)),
    profile.player_key,
    members.role,
    coalesce(summary.level, 1),
    members.joined_at
  from public.community_group_members as members
  left join public.member_profiles as profile
    on profile.user_id = members.user_id
  left join public.player_summaries as summary
    on summary.player_key = public.community_resolve_player_key(profile.player_key)
  where members.group_id = target_group_id
  order by
    case members.role when 'owner' then 0 when 'admin' then 1 else 2 end,
    profile.display_name;
end;
$$;

create or replace function public.community_request_to_join(target_group_id uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  new_request_id uuid;
begin
  if not public.community_has_linked_player() then
    raise exception 'A linked player profile is required to join groups';
  end if;
  if not exists (select 1 from public.community_groups where group_id = target_group_id) then
    raise exception 'Group not found';
  end if;
  if public.community_group_role(target_group_id) is not null then
    raise exception 'You are already a member of this group';
  end if;
  if exists (
    select 1 from public.community_group_requests
    where group_id = target_group_id
      and user_id = (select auth.uid())
      and status = 'pending'
  ) then
    raise exception 'You already have a pending request for this group';
  end if;

  insert into public.community_group_requests (group_id, user_id, kind, requested_by)
  values (target_group_id, (select auth.uid()), 'application', (select auth.uid()))
  returning request_id into new_request_id;
  return new_request_id;
end;
$$;

create or replace function public.community_invite_group_member(
  target_group_id uuid,
  target_user_id uuid
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  new_request_id uuid;
begin
  if not public.community_is_group_admin(target_group_id) then
    raise exception 'Group admins only can invite members';
  end if;
  if not exists (
    select 1 from public.member_profiles
    where user_id = target_user_id and player_key is not null
  ) then
    raise exception 'That member does not have a linked player profile';
  end if;
  if exists (
    select 1 from public.community_group_members
    where group_id = target_group_id and user_id = target_user_id
  ) then
    raise exception 'They are already a member of this group';
  end if;
  if exists (
    select 1 from public.community_group_requests
    where group_id = target_group_id
      and user_id = target_user_id
      and kind = 'invite'
      and status = 'pending'
  ) then
    raise exception 'They already have a pending invitation to this group';
  end if;

  insert into public.community_group_requests (group_id, user_id, kind, requested_by)
  values (target_group_id, target_user_id, 'invite', (select auth.uid()))
  returning request_id into new_request_id;
  return new_request_id;
end;
$$;

create or replace function public.community_respond_group_request(
  target_request_id uuid,
  accept_request boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  request_record record;
begin
  select * into request_record
  from public.community_group_requests
  where request_id = target_request_id;

  if not found then
    raise exception 'Group request not found';
  end if;
  if request_record.status <> 'pending' then
    raise exception 'This group request has already been answered';
  end if;

  if request_record.kind = 'invite' then
    if request_record.user_id <> (select auth.uid()) then
      raise exception 'Only the invited member can answer this invitation';
    end if;
  else
    if not public.community_is_group_admin(request_record.group_id) then
      raise exception 'Group admins only can approve join applications';
    end if;
  end if;

  update public.community_group_requests
  set
    status = case when accept_request then 'accepted' else 'declined' end,
    responded_at = now(),
    responded_by = (select auth.uid())
  where request_id = target_request_id;

  if accept_request then
    insert into public.community_group_members (group_id, user_id, role, invited_by)
    values (
      request_record.group_id,
      request_record.user_id,
      'member',
      request_record.requested_by
    )
    on conflict (group_id, user_id) do nothing;
  end if;
end;
$$;

create or replace function public.community_list_group_requests(target_group_id uuid)
returns table (
  request_id uuid,
  user_id uuid,
  display_name text,
  player_key text,
  kind text,
  requested_by_name text,
  created_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.community_is_group_admin(target_group_id) then
    raise exception 'Group admins only can see requests for this group';
  end if;

  return query
  select
    requests.request_id,
    requests.user_id,
    coalesce(profile.display_name, public.community_member_name(requests.user_id)),
    profile.player_key,
    requests.kind,
    public.community_member_name(requests.requested_by),
    requests.created_at
  from public.community_group_requests as requests
  left join public.member_profiles as profile
    on profile.user_id = requests.user_id
  where requests.group_id = target_group_id
    and requests.status = 'pending'
  order by requests.created_at;
end;
$$;

create or replace function public.community_my_group_requests()
returns table (
  request_id uuid,
  group_id uuid,
  group_name text,
  kind text,
  status text,
  requested_by_name text,
  created_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.community_has_linked_player() then
    raise exception 'A linked player profile is required to view groups';
  end if;

  return query
  select
    requests.request_id,
    requests.group_id,
    groups.name,
    requests.kind,
    requests.status,
    public.community_member_name(requests.requested_by),
    requests.created_at
  from public.community_group_requests as requests
  join public.community_groups as groups
    on groups.group_id = requests.group_id
  where requests.user_id = (select auth.uid())
  order by requests.created_at desc;
end;
$$;

create or replace function public.community_set_group_member_role(
  target_group_id uuid,
  target_user_id uuid,
  target_role text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if coalesce(public.community_group_role(target_group_id), '') <> 'owner'
    and not public.is_member_admin() then
    raise exception 'Only the group owner can appoint group admins';
  end if;
  if target_role not in ('admin', 'member') then
    raise exception 'Group role must be admin or member';
  end if;
  if exists (
    select 1 from public.community_group_members
    where group_id = target_group_id
      and user_id = target_user_id
      and role = 'owner'
  ) then
    raise exception 'The group owner role cannot be changed';
  end if;

  update public.community_group_members
  set role = target_role
  where group_id = target_group_id
    and user_id = target_user_id;

  if not found then
    raise exception 'That user is not a member of this group';
  end if;
end;
$$;

create or replace function public.community_remove_group_member(
  target_group_id uuid,
  target_user_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.community_is_group_admin(target_group_id) then
    raise exception 'Group admins only can remove members';
  end if;
  if exists (
    select 1 from public.community_group_members
    where group_id = target_group_id
      and user_id = target_user_id
      and role = 'owner'
  ) then
    raise exception 'The group owner cannot be removed';
  end if;

  delete from public.community_group_members
  where group_id = target_group_id
    and user_id = target_user_id;

  if not found then
    raise exception 'That user is not a member of this group';
  end if;
end;
$$;

create or replace function public.community_leave_group(target_group_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  my_role text := public.community_group_role(target_group_id);
  member_total integer;
begin
  if my_role is null then
    raise exception 'You are not a member of this group';
  end if;

  if my_role = 'owner' then
    select count(*) into member_total
    from public.community_group_members
    where group_id = target_group_id;
    if member_total > 1 then
      raise exception 'The group owner cannot leave while the group has other members';
    end if;
    delete from public.community_groups where group_id = target_group_id;
    return;
  end if;

  delete from public.community_group_members
  where group_id = target_group_id
    and user_id = (select auth.uid());
end;
$$;

create or replace function public.community_list_group_topics(target_group_id uuid)
returns table (
  topic_id uuid,
  title text,
  author_name text,
  created_at timestamptz,
  post_count bigint,
  latest_post_at timestamptz,
  latest_author_name text,
  is_locked boolean,
  is_sticky boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if public.community_group_role(target_group_id) is null
    and not public.is_member_admin() then
    raise exception 'Group members only can view this forum';
  end if;

  return query
  select
    topic.topic_id,
    topic.title,
    public.community_member_name(topic.created_by),
    topic.created_at,
    (
      select count(*)
      from public.community_posts as posts
      where posts.topic_id = topic.topic_id
        and not posts.is_removed
    ),
    latest.created_at,
    public.community_member_name(latest.author_user_id),
    topic.is_locked,
    topic.is_sticky
  from public.community_topics as topic
  join lateral (
    select posts.created_at, posts.author_user_id
    from public.community_posts as posts
    where posts.topic_id = topic.topic_id
      and not posts.is_removed
    order by posts.created_at desc, posts.post_id desc
    limit 1
  ) as latest on true
  where topic.group_id = target_group_id
  order by topic.is_sticky desc, topic.updated_at desc, topic.topic_id;
end;
$$;

create or replace function public.community_create_group_topic(
  target_group_id uuid,
  topic_title text,
  first_post text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  new_topic_id uuid;
begin
  if public.community_group_role(target_group_id) is null
    and not public.is_member_admin() then
    raise exception 'Group members only can post in this forum';
  end if;
  if not public.community_can_use('create_topic') then
    raise exception 'A linked player account and the required level are needed to create topics';
  end if;
  if char_length(trim(topic_title)) not between 3 and 120 then
    raise exception 'Topic titles must be between 3 and 120 characters';
  end if;
  if char_length(trim(first_post)) not between 1 and 10000 then
    raise exception 'Posts must be between 1 and 10000 characters';
  end if;

  insert into public.community_topics (title, created_by, group_id)
  values (trim(topic_title), (select auth.uid()), target_group_id)
  returning topic_id into new_topic_id;

  insert into public.community_posts (topic_id, author_user_id, body)
  values (new_topic_id, (select auth.uid()), trim(first_post));

  return new_topic_id;
end;
$$;

create or replace function public.community_add_group_post(
  target_topic_id uuid,
  post_body text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  new_post_id uuid;
  topic_record record;
begin
  select * into topic_record
  from public.community_topics
  where topic_id = target_topic_id;

  if not found or topic_record.group_id is null then
    raise exception 'Group topic not found';
  end if;
  if public.community_group_role(topic_record.group_id) is null
    and not public.is_member_admin() then
    raise exception 'Group members only can post in this forum';
  end if;
  if not public.community_can_use('reply_to_topic') then
    raise exception 'A linked player account and the required level are needed to reply';
  end if;
  if char_length(trim(post_body)) not between 1 and 10000 then
    raise exception 'Posts must be between 1 and 10000 characters';
  end if;
  if topic_record.is_locked then
    raise exception 'This topic is locked';
  end if;

  insert into public.community_posts (topic_id, author_user_id, body)
  values (target_topic_id, (select auth.uid()), trim(post_body))
  returning post_id into new_post_id;

  update public.community_topics
  set updated_at = now()
  where topic_id = target_topic_id;

  return new_post_id;
end;
$$;

create or replace function public.community_remove_group_post(target_post_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  topic_group_id uuid;
begin
  select topic.group_id into topic_group_id
  from public.community_posts as posts
  join public.community_topics as topic
    on topic.topic_id = posts.topic_id
  where posts.post_id = target_post_id;

  if topic_group_id is null then
    raise exception 'Group post not found';
  end if;
  if not public.community_is_group_admin(topic_group_id)
    and not public.community_is_moderator() then
    raise exception 'Group admins or moderators only can remove posts';
  end if;

  update public.community_posts
  set is_removed = true,
      removed_at = now(),
      removed_by = (select auth.uid())
  where post_id = target_post_id
    and not is_removed;

  if not found then
    raise exception 'Group post not found';
  end if;
end;
$$;

create or replace function public.community_list_sltc_events()
returns table (
  event_id uuid,
  title text,
  event_date date,
  starts_at timestamptz,
  entry_deadline timestamptz,
  notes text,
  entry_count bigint
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.community_has_linked_player() then
    raise exception 'A linked player profile is required to view events';
  end if;

  return query
  select
    events.event_id,
    events.title,
    events.event_date,
    events.starts_at,
    events.entry_deadline,
    events.notes,
    (select count(*) from public.community_sltc_entries as entries
      where entries.event_id = events.event_id)
  from public.community_sltc_events as events
  order by events.starts_at desc;
end;
$$;

create or replace function public.community_enter_sltc(
  target_event_id uuid,
  target_group_id uuid,
  squad_user_ids uuid[]
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  event_record record;
  new_entry_id uuid;
begin
  if not public.community_is_group_admin(target_group_id) then
    raise exception 'Group admins only can enter a group into an event';
  end if;

  select * into event_record
  from public.community_sltc_events
  where event_id = target_event_id;
  if not found then
    raise exception 'Event not found';
  end if;
  if now() > event_record.entry_deadline then
    raise exception 'Entry for this event has closed';
  end if;
  if squad_user_ids is null or cardinality(squad_user_ids) not between 1 and 5 then
    raise exception 'Squads must have between 1 and 5 players';
  end if;
  if cardinality(squad_user_ids)
    <> (select count(distinct squad_id) from unnest(squad_user_ids) as squad_id) then
    raise exception 'Squads cannot list the same player twice';
  end if;
  if exists (
    select 1
    from unnest(squad_user_ids) as squad_id
    where not exists (
      select 1 from public.community_group_members as members
      where members.group_id = target_group_id
        and members.user_id = squad_id
    )
  ) then
    raise exception 'Every squad player must be a member of the group';
  end if;

  insert into public.community_sltc_entries (
    event_id,
    group_id,
    entered_by,
    squad_user_ids,
    entered_at,
    updated_at
  ) values (
    target_event_id,
    target_group_id,
    (select auth.uid()),
    squad_user_ids,
    now(),
    now()
  )
  on conflict (event_id, group_id) do update
  set
    entered_by = excluded.entered_by,
    squad_user_ids = excluded.squad_user_ids,
    updated_at = now()
  returning entry_id into new_entry_id;

  return new_entry_id;
end;
$$;

create or replace function public.community_list_sltc_entries(target_event_id uuid)
returns table (
  entry_id uuid,
  group_id uuid,
  group_name text,
  entered_by_name text,
  squad_names text[],
  entered_at timestamptz,
  updated_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.community_has_linked_player() then
    raise exception 'A linked player profile is required to view entries';
  end if;

  return query
  select
    entries.entry_id,
    entries.group_id,
    groups.name,
    public.community_member_name(entries.entered_by),
    (
      select array_agg(
        coalesce(profile.display_name, public.community_member_name(squad_member.user_id))
        order by squad_member.joined_at
      )
      from public.community_group_members as squad_member
      left join public.member_profiles as profile
        on profile.user_id = squad_member.user_id
      where squad_member.group_id = entries.group_id
        and squad_member.user_id = any (entries.squad_user_ids)
    ),
    entries.entered_at,
    entries.updated_at
  from public.community_sltc_entries as entries
  join public.community_groups as groups
    on groups.group_id = entries.group_id
  where entries.event_id = target_event_id
    and (
      public.is_member_admin()
      or public.community_is_group_admin(entries.group_id)
    )
  order by groups.name;
end;
$$;

-- Global forum keeps to global topics: list excludes group topics, and
-- posting/reading a group topic through the global functions requires
-- membership (handled by the group-scoped functions for posting).
drop function if exists public.community_list_topics();
create function public.community_list_topics()
returns table (
  topic_id uuid,
  title text,
  author_name text,
  created_at timestamptz,
  post_count bigint,
  latest_post_at timestamptz,
  latest_author_name text,
  is_locked boolean,
  is_sticky boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.community_has_linked_player() then
    raise exception 'A linked player profile is required to enter the forum';
  end if;

  return query
  select
    topic.topic_id,
    topic.title,
    public.community_member_name(topic.created_by),
    topic.created_at,
    (
      select count(*)
      from public.community_posts as posts
      where posts.topic_id = topic.topic_id
        and not posts.is_removed
    ),
    latest.created_at,
    public.community_member_name(latest.author_user_id),
    topic.is_locked,
    topic.is_sticky
  from public.community_topics as topic
  join lateral (
    select posts.created_at, posts.author_user_id
    from public.community_posts as posts
    where posts.topic_id = topic.topic_id
      and not posts.is_removed
    order by posts.created_at desc, posts.post_id desc
    limit 1
  ) as latest on true
  where topic.group_id is null
  order by topic.is_sticky desc, topic.updated_at desc, topic.topic_id;
end;
$$;

create or replace function public.community_add_post(
  target_topic_id uuid,
  post_body text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  new_post_id uuid;
begin
  if not public.community_can_use('reply_to_topic') then
    raise exception 'A linked player account and the required level are needed to reply';
  end if;
  if char_length(trim(post_body)) not between 1 and 10000 then
    raise exception 'Posts must be between 1 and 10000 characters';
  end if;
  if not exists (
    select 1
    from public.community_topics as topic
    where topic.topic_id = target_topic_id
      and not topic.is_locked
      and topic.group_id is null
  ) then
    raise exception 'This topic is locked or could not be found';
  end if;

  insert into public.community_posts (topic_id, author_user_id, body)
  values (target_topic_id, (select auth.uid()), trim(post_body))
  returning post_id into new_post_id;

  update public.community_topics
  set updated_at = now()
  where topic_id = target_topic_id;

  return new_post_id;
end;
$$;

revoke all on function public.community_list_groups() from public, anon, authenticated;
revoke all on function public.community_create_group(text, text) from public, anon, authenticated;
revoke all on function public.community_get_group(uuid) from public, anon, authenticated;
revoke all on function public.community_list_group_members(uuid) from public, anon, authenticated;
revoke all on function public.community_request_to_join(uuid) from public, anon, authenticated;
revoke all on function public.community_invite_group_member(uuid, uuid) from public, anon, authenticated;
revoke all on function public.community_respond_group_request(uuid, boolean) from public, anon, authenticated;
revoke all on function public.community_list_group_requests(uuid) from public, anon, authenticated;
revoke all on function public.community_my_group_requests() from public, anon, authenticated;
revoke all on function public.community_set_group_member_role(uuid, uuid, text) from public, anon, authenticated;
revoke all on function public.community_remove_group_member(uuid, uuid) from public, anon, authenticated;
revoke all on function public.community_leave_group(uuid) from public, anon, authenticated;
revoke all on function public.community_list_group_topics(uuid) from public, anon, authenticated;
revoke all on function public.community_create_group_topic(uuid, text, text) from public, anon, authenticated;
revoke all on function public.community_add_group_post(uuid, text) from public, anon, authenticated;
revoke all on function public.community_remove_group_post(uuid) from public, anon, authenticated;
revoke all on function public.community_list_sltc_events() from public, anon, authenticated;
revoke all on function public.community_enter_sltc(uuid, uuid, uuid[]) from public, anon, authenticated;
revoke all on function public.community_list_sltc_entries(uuid) from public, anon, authenticated;
revoke all on function public.community_list_topics() from public, anon, authenticated;
revoke all on function public.community_add_post(uuid, text) from public, anon, authenticated;

grant execute on function public.community_list_groups() to authenticated;
grant execute on function public.community_create_group(text, text) to authenticated;
grant execute on function public.community_get_group(uuid) to authenticated;
grant execute on function public.community_list_group_members(uuid) to authenticated;
grant execute on function public.community_request_to_join(uuid) to authenticated;
grant execute on function public.community_invite_group_member(uuid, uuid) to authenticated;
grant execute on function public.community_respond_group_request(uuid, boolean) to authenticated;
grant execute on function public.community_list_group_requests(uuid) to authenticated;
grant execute on function public.community_my_group_requests() to authenticated;
grant execute on function public.community_set_group_member_role(uuid, uuid, text) to authenticated;
grant execute on function public.community_remove_group_member(uuid, uuid) to authenticated;
grant execute on function public.community_leave_group(uuid) to authenticated;
grant execute on function public.community_list_group_topics(uuid) to authenticated;
grant execute on function public.community_create_group_topic(uuid, text, text) to authenticated;
grant execute on function public.community_add_group_post(uuid, text) to authenticated;
grant execute on function public.community_remove_group_post(uuid) to authenticated;
grant execute on function public.community_list_sltc_events() to authenticated;
grant execute on function public.community_enter_sltc(uuid, uuid, uuid[]) to authenticated;
grant execute on function public.community_list_sltc_entries(uuid) to authenticated;
grant execute on function public.community_list_topics() to authenticated;
grant execute on function public.community_add_post(uuid, text) to authenticated;
