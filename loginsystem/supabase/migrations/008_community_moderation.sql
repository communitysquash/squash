-- Add moderator accounts and topic moderation controls.

alter table public.member_profiles
  add column if not exists is_moderator boolean not null default false;

alter table public.community_topics
  add column if not exists is_locked boolean not null default false,
  add column if not exists is_sticky boolean not null default false,
  add column if not exists updated_at timestamptz not null default now();

create index if not exists community_topics_sticky_activity_idx
  on public.community_topics (is_sticky desc, updated_at desc);

create or replace function public.community_is_moderator()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.member_profiles as profile
    where profile.user_id = (select auth.uid())
      and (profile.role = 'admin' or profile.is_moderator)
  );
$$;

create or replace function public.community_forum_access()
returns table (
  can_enter boolean,
  member_level integer,
  post_count bigint,
  can_create_topic boolean,
  can_reply boolean,
  can_edit boolean,
  is_moderator boolean,
  posting_level integer,
  reply_level integer,
  edit_level integer
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    public.community_has_linked_player(),
    coalesce(summary.level, 1),
    (
      select count(*)
      from public.community_posts as posts
      where posts.author_user_id = profile.user_id
        and not posts.is_removed
    ),
    public.community_can_use('create_topic'),
    public.community_can_use('reply_to_topic'),
    public.community_can_use('edit_own_post'),
    public.community_is_moderator(),
    coalesce((
      select rules.minimum_level
      from public.community_progression_rules as rules
      where rules.ability_id = 'create_topic' and rules.is_live
    ), 1),
    coalesce((
      select rules.minimum_level
      from public.community_progression_rules as rules
      where rules.ability_id = 'reply_to_topic' and rules.is_live
    ), 1),
    coalesce((
      select rules.minimum_level
      from public.community_progression_rules as rules
      where rules.ability_id = 'edit_own_post' and rules.is_live
    ), 2)
  from public.member_profiles as profile
  left join public.player_summaries as summary
    on summary.player_key = profile.player_key
  where profile.user_id = (select auth.uid())
    and profile.player_key is not null;
$$;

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
  order by topic.is_sticky desc, topic.updated_at desc, topic.topic_id;
end;
$$;

drop function if exists public.community_get_topic(uuid);
create function public.community_get_topic(target_topic_id uuid)
returns table (
  topic_title text,
  post_id uuid,
  author_name text,
  profile_title text,
  level integer,
  post_count bigint,
  created_at timestamptz,
  edited_at timestamptz,
  body text,
  is_removed boolean,
  is_own_post boolean,
  is_moderator boolean,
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

  if not exists (
    select 1
    from public.community_topics as topic
    where topic.topic_id = target_topic_id
  ) then
    raise exception 'Forum topic not found';
  end if;

  return query
  select
    topic.title,
    posts.post_id,
    public.community_member_name(posts.author_user_id),
    case
      when profile.role = 'admin' then 'Administrator'
      when profile.is_moderator then 'Moderator'
      else 'Community member'
    end,
    coalesce(summary.level, 1),
    (
      select count(*)
      from public.community_posts as author_posts
      where author_posts.author_user_id = posts.author_user_id
        and not author_posts.is_removed
    ),
    posts.created_at,
    posts.edited_at,
    case when posts.is_removed then '' else posts.body end,
    posts.is_removed,
    posts.author_user_id = (select auth.uid()),
    profile.role = 'admin' or profile.is_moderator,
    topic.is_locked,
    topic.is_sticky
  from public.community_topics as topic
  join public.community_posts as posts
    on posts.topic_id = topic.topic_id
  join public.member_profiles as profile
    on profile.user_id = posts.author_user_id
  left join public.player_summaries as summary
    on summary.player_key = profile.player_key
  where topic.topic_id = target_topic_id
  order by posts.created_at, posts.post_id;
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

create or replace function public.community_create_topic(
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
  if not public.community_can_use('create_topic') then
    raise exception 'A linked player account and the required level are needed to create topics';
  end if;
  if char_length(trim(topic_title)) not between 3 and 120 then
    raise exception 'Topic titles must be between 3 and 120 characters';
  end if;
  if char_length(trim(first_post)) not between 1 and 10000 then
    raise exception 'Posts must be between 1 and 10000 characters';
  end if;

  insert into public.community_topics (title, created_by)
  values (trim(topic_title), (select auth.uid()))
  returning topic_id into new_topic_id;

  insert into public.community_posts (topic_id, author_user_id, body)
  values (new_topic_id, (select auth.uid()), trim(first_post));

  return new_topic_id;
end;
$$;

create or replace function public.community_edit_post(
  target_post_id uuid,
  post_body text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.community_can_use('edit_own_post') then
    raise exception 'A linked player account and the required level are needed to edit posts';
  end if;
  if char_length(trim(post_body)) not between 1 and 10000 then
    raise exception 'Posts must be between 1 and 10000 characters';
  end if;

  update public.community_posts as posts
  set body = trim(post_body),
      edited_at = now()
  where posts.post_id = target_post_id
    and posts.author_user_id = (select auth.uid())
    and not posts.is_removed;

  if not found then
    raise exception 'You can only edit your own active posts';
  end if;
end;
$$;

create or replace function public.community_set_topic_locked(
  target_topic_id uuid,
  lock_topic boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.community_is_moderator() then
    raise exception 'Moderator access is required to lock topics';
  end if;

  update public.community_topics
  set is_locked = lock_topic,
      updated_at = now()
  where topic_id = target_topic_id;

  if not found then
    raise exception 'Forum topic not found';
  end if;
end;
$$;

create or replace function public.community_set_topic_sticky(
  target_topic_id uuid,
  make_sticky boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.community_is_moderator() then
    raise exception 'Moderator access is required to sticky topics';
  end if;

  update public.community_topics
  set is_sticky = make_sticky,
      updated_at = now()
  where topic_id = target_topic_id;

  if not found then
    raise exception 'Forum topic not found';
  end if;
end;
$$;

create or replace function public.community_remove_post(target_post_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.community_is_moderator() then
    raise exception 'Moderator access is required to remove forum posts';
  end if;

  update public.community_posts as posts
  set is_removed = true,
      removed_at = now(),
      removed_by = (select auth.uid())
  where posts.post_id = target_post_id
    and not posts.is_removed;

  if not found then
    raise exception 'Active forum post not found';
  end if;
end;
$$;

create or replace function public.admin_list_community_members()
returns table (
  user_id uuid,
  player_name text,
  member_level integer,
  is_moderator boolean,
  is_admin boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;

  return query
  select
    profile.user_id,
    public.community_member_name(profile.user_id),
    coalesce(summary.level, 1),
    profile.is_moderator,
    profile.role = 'admin'
  from public.member_profiles as profile
  left join public.player_summaries as summary
    on summary.player_key = profile.player_key
  where profile.player_key is not null
  order by profile.role = 'admin' desc, profile.is_moderator desc,
    public.community_member_name(profile.user_id);
end;
$$;

create or replace function public.admin_set_community_moderator(
  target_user_id uuid,
  make_moderator boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;
  if exists (
    select 1
    from public.member_profiles as profile
    where profile.user_id = target_user_id
      and profile.role = 'admin'
  ) then
    raise exception 'Administrator accounts cannot be changed through moderator management';
  end if;

  update public.member_profiles as profile
  set is_moderator = make_moderator
  where profile.user_id = target_user_id
    and profile.player_key is not null;

  if not found then
    raise exception 'Linked member account not found';
  end if;
end;
$$;

revoke all on function public.community_is_moderator() from public, anon, authenticated;
revoke all on function public.community_forum_access() from public, anon, authenticated;
revoke all on function public.community_list_topics() from public, anon, authenticated;
revoke all on function public.community_get_topic(uuid) from public, anon, authenticated;
revoke all on function public.community_create_topic(text, text) from public, anon, authenticated;
revoke all on function public.community_add_post(uuid, text) from public, anon, authenticated;
revoke all on function public.community_edit_post(uuid, text) from public, anon, authenticated;
revoke all on function public.community_remove_post(uuid) from public, anon, authenticated;
revoke all on function public.community_set_topic_locked(uuid, boolean) from public, anon, authenticated;
revoke all on function public.community_set_topic_sticky(uuid, boolean) from public, anon, authenticated;
revoke all on function public.admin_list_community_members() from public, anon, authenticated;
revoke all on function public.admin_set_community_moderator(uuid, boolean) from public, anon, authenticated;

grant execute on function public.community_forum_access() to authenticated;
grant execute on function public.community_list_topics() to authenticated;
grant execute on function public.community_get_topic(uuid) to authenticated;
grant execute on function public.community_create_topic(text, text) to authenticated;
grant execute on function public.community_add_post(uuid, text) to authenticated;
grant execute on function public.community_edit_post(uuid, text) to authenticated;
grant execute on function public.community_remove_post(uuid) to authenticated;
grant execute on function public.community_set_topic_locked(uuid, boolean) to authenticated;
grant execute on function public.community_set_topic_sticky(uuid, boolean) to authenticated;
grant execute on function public.admin_list_community_members() to authenticated;
grant execute on function public.admin_set_community_moderator(uuid, boolean) to authenticated;
