-- Account settings, administrator-approved parent/junior links, and moderated avatars.

alter table public.member_profiles
  add column if not exists forum_enabled boolean not null default true;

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
      and (
        profile.role = 'admin'
        or (
          profile.is_moderator
          and profile.player_key is not null
          and profile.forum_enabled
        )
      )
  );
$$;

create table if not exists public.community_guardian_requests (
  request_id uuid primary key default gen_random_uuid(),
  guardian_user_id uuid not null references auth.users(id) on delete cascade,
  requested_junior_email text not null,
  status text not null default 'pending'
    check (status in ('pending', 'linked', 'declined')),
  junior_user_id uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  resolved_at timestamptz,
  resolved_by uuid references auth.users(id) on delete set null
);

create unique index if not exists community_guardian_requests_pending_idx
  on public.community_guardian_requests (guardian_user_id, requested_junior_email)
  where status = 'pending';

create table if not exists public.community_guardian_links (
  guardian_user_id uuid not null references auth.users(id) on delete cascade,
  junior_user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (guardian_user_id, junior_user_id),
  check (guardian_user_id <> junior_user_id)
);

create table if not exists public.community_avatars (
  avatar_id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  object_path text not null unique,
  status text not null default 'pending'
    check (status in ('pending', 'approved', 'rejected', 'replaced')),
  submitted_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reviewed_by uuid references auth.users(id) on delete set null
);

create index if not exists community_avatars_user_status_idx
  on public.community_avatars (user_id, status, submitted_at desc);

create unique index if not exists community_avatars_one_pending_idx
  on public.community_avatars (user_id)
  where status = 'pending';

alter table public.community_guardian_requests enable row level security;
alter table public.community_guardian_links enable row level security;
alter table public.community_avatars enable row level security;

revoke all on public.community_guardian_requests from public, anon, authenticated;
revoke all on public.community_guardian_links from public, anon, authenticated;
revoke all on public.community_avatars from public, anon, authenticated;

create or replace function public.community_avatar_upload_allowed()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.member_profiles as profile
    left join public.player_summaries as summary
      on summary.player_key = profile.player_key
    join public.community_progression_rules as rule
      on rule.ability_id = 'upload_avatar'
      and rule.is_live
    where profile.user_id = (select auth.uid())
      and profile.player_key is not null
      and coalesce(summary.level, 1) >= rule.minimum_level
  );
$$;

create or replace function public.community_avatar_is_unsubmitted(target_object_path text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select not exists (
    select 1
    from public.community_avatars as avatar
    where avatar.object_path = target_object_path
  );
$$;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'community-avatars',
  'community-avatars',
  false,
  5242880,
  array['image/jpeg', 'image/png', 'image/webp', 'image/gif']
)
on conflict (id) do update
set public = false,
    file_size_limit = 5242880,
    allowed_mime_types = excluded.allowed_mime_types;

create or replace function public.community_can_manage_avatar_path(target_user_id text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.community_guardian_links as links
    where links.guardian_user_id = (select auth.uid())
      and links.junior_user_id::text = target_user_id
  )
  or (
    target_user_id = (select auth.uid())::text
    and public.community_avatar_upload_allowed()
  );
$$;

create or replace function public.community_can_read_avatar_path(target_object_path text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.community_avatars as avatar
    where avatar.object_path = target_object_path
      and (
        (avatar.status = 'approved' and public.community_has_linked_player())
        or avatar.user_id = (select auth.uid())
        or exists (
          select 1
          from public.community_guardian_links as links
          where links.guardian_user_id = (select auth.uid())
            and links.junior_user_id = avatar.user_id
        )
        or public.community_is_moderator()
      )
  );
$$;

revoke all on function public.community_can_manage_avatar_path(text) from public, anon, authenticated;
revoke all on function public.community_can_read_avatar_path(text) from public, anon, authenticated;
revoke all on function public.community_avatar_upload_allowed() from public, anon, authenticated;
revoke all on function public.community_avatar_is_unsubmitted(text) from public, anon, authenticated;
grant execute on function public.community_can_manage_avatar_path(text) to authenticated;
grant execute on function public.community_can_read_avatar_path(text) to authenticated;
grant execute on function public.community_avatar_is_unsubmitted(text) to authenticated;

drop policy if exists community_avatar_upload on storage.objects;
create policy community_avatar_upload
on storage.objects for insert to authenticated
with check (
  bucket_id = 'community-avatars'
  and public.community_can_manage_avatar_path((storage.foldername(name))[1])
);

drop policy if exists community_avatar_read on storage.objects;
create policy community_avatar_read
on storage.objects for select to authenticated
using (
  bucket_id = 'community-avatars'
  and public.community_can_read_avatar_path(name)
);

drop policy if exists community_avatar_cleanup_unsubmitted on storage.objects;
create policy community_avatar_cleanup_unsubmitted
on storage.objects for delete to authenticated
using (
  bucket_id = 'community-avatars'
  and public.community_can_manage_avatar_path((storage.foldername(name))[1])
  and public.community_avatar_is_unsubmitted(name)
);

create or replace function public.community_request_guardian_link(junior_email text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  normalized_email text := lower(trim(junior_email));
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required to request an account link';
  end if;
  if normalized_email is null
     or normalized_email = ''
     or normalized_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    raise exception 'Enter a valid junior account email address';
  end if;
  if exists (
    select 1 from auth.users as account
    where account.id = (select auth.uid())
      and lower(account.email) = normalized_email
  ) then
    raise exception 'You cannot link your account to itself';
  end if;

  insert into public.community_guardian_requests (
    guardian_user_id, requested_junior_email
  )
  values ((select auth.uid()), normalized_email)
  on conflict (guardian_user_id, requested_junior_email)
    where status = 'pending'
  do nothing;
end;
$$;

create or replace function public.community_list_guardian_requests()
returns table (
  request_id uuid,
  requested_junior_email text,
  status text,
  created_at timestamptz,
  junior_name text
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    request.request_id,
    request.requested_junior_email,
    request.status,
    request.created_at,
    public.community_member_name(request.junior_user_id)
  from public.community_guardian_requests as request
  where request.guardian_user_id = (select auth.uid())
  order by request.created_at desc;
$$;

create or replace function public.admin_list_guardian_link_requests()
returns table (
  request_id uuid,
  guardian_user_id uuid,
  guardian_name text,
  guardian_email text,
  requested_junior_email text,
  status text,
  created_at timestamptz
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
    request.request_id,
    request.guardian_user_id,
    coalesce(profile.display_name, account.email::text)::text,
    account.email::text,
    request.requested_junior_email,
    request.status,
    request.created_at
  from public.community_guardian_requests as request
  join auth.users as account on account.id = request.guardian_user_id
  left join public.member_profiles as profile on profile.user_id = request.guardian_user_id
  where request.status = 'pending'
  order by request.created_at;
end;
$$;

create or replace function public.admin_resolve_guardian_link_request(
  target_request_id uuid,
  target_junior_user_id uuid,
  approve_request boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  guardian_id uuid;
  requested_email text;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;

  select request.guardian_user_id, request.requested_junior_email
  into guardian_id, requested_email
  from public.community_guardian_requests as request
  where request.request_id = target_request_id
    and request.status = 'pending'
  for update;
  if not found then
    raise exception 'Pending guardian link request not found';
  end if;

  if approve_request then
    if target_junior_user_id is null or target_junior_user_id = guardian_id then
      raise exception 'Choose a different junior member account';
    end if;
    if not exists (
      select 1
      from public.member_profiles as profile
      join auth.users as account on account.id = profile.user_id
      where profile.user_id = target_junior_user_id
        and lower(account.email) = requested_email
    ) then
      raise exception 'Select the junior member account matching the requested email';
    end if;
    insert into public.community_guardian_links (guardian_user_id, junior_user_id)
    values (guardian_id, target_junior_user_id)
    on conflict do nothing;
  end if;

  update public.community_guardian_requests
  set status = case when approve_request then 'linked' else 'declined' end,
      junior_user_id = case when approve_request then target_junior_user_id else null end,
      resolved_at = now(),
      resolved_by = (select auth.uid())
  where request_id = target_request_id;
end;
$$;

create or replace function public.community_list_guardian_children()
returns table (
  junior_user_id uuid,
  junior_name text,
  player_linked boolean,
  member_level integer,
  forum_enabled boolean,
  avatar_status text,
  approved_avatar_path text
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    profile.user_id,
    coalesce(profile.display_name, account.email),
    profile.player_key is not null,
    coalesce(summary.level, 1),
    profile.forum_enabled,
    latest.status,
    approved.object_path
  from public.community_guardian_links as links
  join public.member_profiles as profile on profile.user_id = links.junior_user_id
  join auth.users as account on account.id = profile.user_id
  left join public.player_summaries as summary on summary.player_key = profile.player_key
  left join lateral (
    select avatar.status
    from public.community_avatars as avatar
    where avatar.user_id = profile.user_id
    order by avatar.submitted_at desc
    limit 1
  ) as latest on true
  left join lateral (
    select avatar.object_path
    from public.community_avatars as avatar
    where avatar.user_id = profile.user_id
      and avatar.status = 'approved'
    order by avatar.reviewed_at desc nulls last
    limit 1
  ) as approved on true
  where links.guardian_user_id = (select auth.uid())
  order by profile.display_name, account.email;
$$;

create or replace function public.community_set_junior_forum_enabled(
  target_junior_user_id uuid,
  enable_forum boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (
    select 1 from public.community_guardian_links as links
    where links.guardian_user_id = (select auth.uid())
      and links.junior_user_id = target_junior_user_id
  ) then
    raise exception 'You do not manage this junior account';
  end if;

  update public.member_profiles
  set forum_enabled = enable_forum
  where user_id = target_junior_user_id;
end;
$$;

drop function if exists public.community_account_settings();
create function public.community_account_settings()
returns table (
  member_level integer,
  can_upload_avatar boolean,
  avatar_status text,
  approved_avatar_path text,
  forum_enabled boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    coalesce(summary.level, 1),
    public.community_avatar_upload_allowed(),
    latest.status,
    approved.object_path,
    profile.forum_enabled
  from public.member_profiles as profile
  left join public.player_summaries as summary on summary.player_key = profile.player_key
  left join lateral (
    select avatar.status
    from public.community_avatars as avatar
    where avatar.user_id = profile.user_id
    order by avatar.submitted_at desc
    limit 1
  ) as latest on true
  left join lateral (
    select avatar.object_path
    from public.community_avatars as avatar
    where avatar.user_id = profile.user_id
      and avatar.status = 'approved'
    order by avatar.reviewed_at desc nulls last
    limit 1
  ) as approved on true
  where profile.user_id = (select auth.uid());
$$;

create or replace function public.community_submit_avatar(
  target_user_id uuid,
  target_object_path text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if target_object_path not like target_user_id::text || '/%' then
    raise exception 'Avatar file path does not match the account';
  end if;
  if target_user_id <> (select auth.uid())
     and not exists (
       select 1 from public.community_guardian_links as links
       where links.guardian_user_id = (select auth.uid())
         and links.junior_user_id = target_user_id
     ) then
    raise exception 'You do not manage this account';
  end if;
  if target_user_id = (select auth.uid())
     and not public.community_avatar_upload_allowed() then
    raise exception 'Avatar uploads unlock at level 5 for linked player accounts';
  end if;
  if not exists (
    select 1 from storage.objects as object
    where object.bucket_id = 'community-avatars'
      and object.name = target_object_path
  ) then
    raise exception 'Avatar image upload was not found';
  end if;
  if exists (
    select 1 from public.community_avatars as avatar
    where avatar.user_id = target_user_id and avatar.status = 'pending'
  ) then
    raise exception 'An avatar is already waiting for review';
  end if;

  insert into public.community_avatars (user_id, object_path)
  values (target_user_id, target_object_path);
end;
$$;

create or replace function public.community_list_pending_avatars()
returns table (
  avatar_id uuid,
  user_id uuid,
  member_name text,
  object_path text,
  submitted_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.community_is_moderator() then
    raise exception 'Moderator access required';
  end if;
  return query
  select
    avatar.avatar_id,
    avatar.user_id,
    public.community_member_name(avatar.user_id),
    avatar.object_path,
    avatar.submitted_at
  from public.community_avatars as avatar
  where avatar.status = 'pending'
  order by avatar.submitted_at;
end;
$$;

create or replace function public.community_review_avatar(
  target_avatar_id uuid,
  approve_avatar boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_user_id uuid;
begin
  if not public.community_is_moderator() then
    raise exception 'Moderator access required';
  end if;
  select avatar.user_id into target_user_id
  from public.community_avatars as avatar
  where avatar.avatar_id = target_avatar_id
    and avatar.status = 'pending'
  for update;
  if not found then
    raise exception 'Pending avatar not found';
  end if;

  if approve_avatar then
    update public.community_avatars
    set status = 'replaced'
    where user_id = target_user_id and status = 'approved';
  end if;
  update public.community_avatars
  set status = case when approve_avatar then 'approved' else 'rejected' end,
      reviewed_at = now(),
      reviewed_by = (select auth.uid())
  where avatar_id = target_avatar_id;
end;
$$;

drop function if exists public.community_get_topic(uuid);
create function public.community_get_topic(target_topic_id uuid)
returns table (
  topic_title text,
  post_id uuid,
  author_user_id uuid,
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
  is_sticky boolean,
  approved_avatar_path text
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
    select 1 from public.community_topics as topic
    where topic.topic_id = target_topic_id
  ) then
    raise exception 'Forum topic not found';
  end if;

  return query
  select
    topic.title,
    posts.post_id,
    posts.author_user_id,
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
    topic.is_sticky,
    avatar.object_path
  from public.community_topics as topic
  join public.community_posts as posts on posts.topic_id = topic.topic_id
  join public.member_profiles as profile on profile.user_id = posts.author_user_id
  left join public.player_summaries as summary on summary.player_key = profile.player_key
  left join lateral (
    select approved.object_path
    from public.community_avatars as approved
    where approved.user_id = posts.author_user_id and approved.status = 'approved'
    order by approved.reviewed_at desc nulls last
    limit 1
  ) as avatar on true
  where topic.topic_id = target_topic_id
  order by posts.created_at, posts.post_id;
end;
$$;

create or replace function public.community_has_linked_player()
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
      and profile.player_key is not null
      and profile.forum_enabled
  );
$$;

revoke all on function public.community_request_guardian_link(text) from public, anon, authenticated;
revoke all on function public.community_list_guardian_requests() from public, anon, authenticated;
revoke all on function public.admin_list_guardian_link_requests() from public, anon, authenticated;
revoke all on function public.admin_resolve_guardian_link_request(uuid, uuid, boolean) from public, anon, authenticated;
revoke all on function public.community_list_guardian_children() from public, anon, authenticated;
revoke all on function public.community_set_junior_forum_enabled(uuid, boolean) from public, anon, authenticated;
revoke all on function public.community_account_settings() from public, anon, authenticated;
revoke all on function public.community_submit_avatar(uuid, text) from public, anon, authenticated;
revoke all on function public.community_list_pending_avatars() from public, anon, authenticated;
revoke all on function public.community_review_avatar(uuid, boolean) from public, anon, authenticated;
revoke all on function public.community_get_topic(uuid) from public, anon, authenticated;
grant execute on function public.community_request_guardian_link(text) to authenticated;
grant execute on function public.community_list_guardian_requests() to authenticated;
grant execute on function public.admin_list_guardian_link_requests() to authenticated;
grant execute on function public.admin_resolve_guardian_link_request(uuid, uuid, boolean) to authenticated;
grant execute on function public.community_list_guardian_children() to authenticated;
grant execute on function public.community_set_junior_forum_enabled(uuid, boolean) to authenticated;
grant execute on function public.community_account_settings() to authenticated;
grant execute on function public.community_submit_avatar(uuid, text) to authenticated;
grant execute on function public.community_list_pending_avatars() to authenticated;
grant execute on function public.community_review_avatar(uuid, boolean) to authenticated;
grant execute on function public.community_get_topic(uuid) to authenticated;

insert into public.community_progression_rules (
  ability_id, minimum_level, description, is_live
)
values (
  'upload_avatar', 5, 'Upload a profile avatar for moderator approval', true
)
on conflict (ability_id) do update
set minimum_level = excluded.minimum_level,
    description = excluded.description,
    is_live = excluded.is_live;
