-- Enable shout boxes for all player profiles and add opt-in email notifications.

alter table public.community_profile_shouts
  alter column profile_user_id drop not null,
  add column if not exists target_player_key text;

update public.community_profile_shouts as shout
set target_player_key = profile.player_key
from public.member_profiles as profile
where shout.profile_user_id = profile.user_id
  and shout.target_player_key is null;

alter table public.community_profile_shouts
  alter column target_player_key set not null;

create index if not exists community_profile_shouts_player_recent_idx
  on public.community_profile_shouts (target_player_key, created_at desc, shout_id desc);

alter table public.member_profiles
  add column if not exists shout_email_notifications boolean not null default false;

create table if not exists public.community_shout_email_queue (
  notification_id uuid primary key default gen_random_uuid(),
  shout_id uuid not null unique references public.community_profile_shouts(shout_id) on delete cascade,
  recipient_user_id uuid not null references auth.users(id) on delete cascade,
  status text not null default 'pending'
    check (status in ('pending', 'processing', 'sent', 'failed')),
  created_at timestamptz not null default now(),
  sent_at timestamptz,
  last_error text
);

create index if not exists community_shout_email_queue_pending_idx
  on public.community_shout_email_queue (created_at)
  where status = 'pending';

alter table public.community_shout_email_queue enable row level security;
revoke all on public.community_shout_email_queue from public, anon, authenticated;

create or replace function public.community_queue_shout_email_notification()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_user_id uuid;
begin
  select profile.user_id
  into target_user_id
  from public.member_profiles as profile
  where profile.player_key = new.target_player_key
    and profile.shout_email_notifications;

  if target_user_id is not null then
    insert into public.community_shout_email_queue (
      shout_id, recipient_user_id
    )
    values (new.shout_id, target_user_id)
    on conflict (shout_id) do nothing;
  end if;
  return new;
end;
$$;

revoke all on function public.community_queue_shout_email_notification()
  from public, anon, authenticated;

drop trigger if exists community_profile_shout_email_notification
  on public.community_profile_shouts;
create trigger community_profile_shout_email_notification
after insert on public.community_profile_shouts
for each row execute function public.community_queue_shout_email_notification();

drop function if exists public.community_account_settings();
create function public.community_account_settings()
returns table (
  member_level integer,
  can_upload_avatar boolean,
  avatar_status text,
  approved_avatar_path text,
  forum_enabled boolean,
  shout_email_notifications boolean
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
    profile.forum_enabled,
    profile.shout_email_notifications
  from public.member_profiles as profile
  left join public.player_summaries as summary
    on summary.player_key = profile.player_key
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

create or replace function public.community_set_shout_email_notifications(
  enable_notifications boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.member_profiles
  set shout_email_notifications = enable_notifications
  where user_id = (select auth.uid());

  if not found then
    raise exception 'Member account not found';
  end if;
end;
$$;

drop function public.community_player_profile(text, boolean);
create function public.community_player_profile(
  target_player_key text,
  include_all_shouts boolean default false
)
returns table (
  profile_user_id uuid,
  player_key text,
  player_name text,
  member_level integer,
  total_points numeric,
  player_rank integer,
  approved_avatar_path text,
  is_member boolean,
  shout_count bigint,
  shouts jsonb,
  friend_count bigint,
  friend_limit integer,
  can_add_friend boolean,
  is_friend boolean,
  can_shout boolean,
  viewer_user_id uuid,
  viewer_level integer,
  viewer_friends_used bigint,
  viewer_friend_limit integer,
  viewer_linked boolean,
  viewer_can_add_friend boolean,
  viewer_player_key text,
  viewer_is_admin boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_viewer_user_id uuid := (select auth.uid());
  v_viewer_player_key text;
  v_viewer_level integer := 1;
  viewer_friend_count bigint := 0;
  target_user_id uuid;
  target_name text;
  target_level integer := 1;
  target_points numeric := 0;
  target_rank integer;
  target_avatar text;
  target_shout_count bigint := 0;
  target_shouts jsonb := '[]'::jsonb;
  target_friend_count bigint := 0;
  friend_cap integer;
  friend_exists boolean := false;
begin
  if v_viewer_user_id is null then
    raise exception 'Sign in is required to view player profiles';
  end if;

  select profile.player_key, coalesce(summary.level, 1)
  into v_viewer_player_key, v_viewer_level
  from public.member_profiles as profile
  left join public.player_summaries as summary
    on summary.player_key = profile.player_key
  where profile.user_id = v_viewer_user_id;

  select profile.user_id, coalesce(summary.level, 1),
    coalesce(summary.total_points, 0), summary.rank
  into target_user_id, target_level, target_points, target_rank
  from public.member_profiles as profile
  left join public.player_summaries as summary
    on summary.player_key = profile.player_key
  where profile.player_key = $1
    and profile.share_competition_stats;

  if not found then
    if exists (
      select 1
      from public.member_profiles as profile
      where profile.player_key = $1
        and not profile.share_competition_stats
    ) then
      raise exception 'This player profile is not available';
    end if;

    select min(stats.player_name)
    into target_name
    from public.competition_stats as stats
    where stats.player_key = $1;
    if target_name is null then
      raise exception 'Player profile not found';
    end if;
    select coalesce(summary.level, 1), coalesce(summary.total_points, 0), summary.rank
    into target_level, target_points, target_rank
    from public.player_summaries as summary
    where summary.player_key = $1;
    target_level := coalesce(target_level, 1);
    target_points := coalesce(target_points, 0);
  else
    select coalesce(
      (
        select min(stats.player_name)
        from public.competition_stats as stats
        where stats.player_key = $1
      ),
      profile.display_name
    )
    into target_name
    from public.member_profiles as profile
    where profile.user_id = target_user_id;

    select avatar.object_path
    into target_avatar
    from public.community_avatars as avatar
    where avatar.user_id = target_user_id
      and avatar.status = 'approved'
    order by avatar.reviewed_at desc nulls last
    limit 1;

    select count(*) into target_friend_count
    from public.community_friends as friend
    where friend.user_id = target_user_id;
  end if;

  select count(*) into target_shout_count
  from public.community_profile_shouts as shout
  where shout.target_player_key = $1;

  select coalesce(
    jsonb_agg(to_jsonb(recent) order by recent.created_at, recent.shout_id),
    '[]'::jsonb
  )
  into target_shouts
  from (
    select
      shout.shout_id,
      shout.body,
      shout.created_at,
      shout.author_user_id,
      public.community_member_name(shout.author_user_id) as author_name,
      author_avatar.object_path as author_avatar_path
    from public.community_profile_shouts as shout
    left join lateral (
      select avatar.object_path
      from public.community_avatars as avatar
      where avatar.user_id = shout.author_user_id
        and avatar.status = 'approved'
      order by avatar.reviewed_at desc nulls last
      limit 1
    ) as author_avatar on true
    where shout.target_player_key = $1
    order by shout.created_at desc, shout.shout_id desc
    limit case when include_all_shouts then null else 5 end
  ) as recent;

  if v_viewer_player_key is not null then
    select count(*) into viewer_friend_count
    from public.community_friends as friend
    where friend.user_id = v_viewer_user_id;
  end if;

  friend_cap := target_level * 2 + 5;
  if target_user_id is not null and target_user_id <> v_viewer_user_id then
    select exists (
      select 1
      from public.community_friends as friend
      where friend.user_id = v_viewer_user_id
        and friend.friend_user_id = target_user_id
    ) into friend_exists;
  end if;

  return query select
    target_user_id,
    target_player_key,
    target_name,
    target_level,
    target_points,
    target_rank,
    target_avatar,
    target_user_id is not null,
    target_shout_count,
    target_shouts,
    target_friend_count,
    friend_cap,
    target_user_id is not null
      and target_user_id <> v_viewer_user_id
      and public.community_can_use('add_friend')
      and not friend_exists
      and viewer_friend_count < v_viewer_level * 2 + 5,
    friend_exists,
    $1 is distinct from v_viewer_player_key
      and public.community_can_use('leave_profile_shout'),
    v_viewer_user_id,
    v_viewer_level,
    viewer_friend_count,
    v_viewer_level * 2 + 5,
    v_viewer_player_key is not null,
    public.community_can_use('add_friend'),
    v_viewer_player_key,
    public.is_member_admin();
end;
$$;

create or replace function public.community_add_profile_shout(
  target_player_key text,
  shout_body text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_user_id uuid;
  new_shout_id uuid;
begin
  if not public.community_can_use('leave_profile_shout') then
    raise exception 'A linked player profile and level 3 are required to leave profile messages';
  end if;
  if char_length(trim(shout_body)) not between 1 and 500 then
    raise exception 'Profile messages must be between 1 and 500 characters';
  end if;

  if not exists (
    select 1
    from public.competition_stats as stats
    where stats.player_key = $1
  ) then
    raise exception 'Player profile not found';
  end if;
  if exists (
    select 1
    from public.member_profiles as profile
    where profile.player_key = $1
      and not profile.share_competition_stats
  ) then
    raise exception 'This player profile is not available';
  end if;

  select profile.user_id
  into target_user_id
  from public.member_profiles as profile
  where profile.player_key = $1;
  if target_user_id = (select auth.uid()) then
    raise exception 'You cannot leave a message on your own profile';
  end if;

  insert into public.community_profile_shouts (
    profile_user_id, target_player_key, author_user_id, body
  )
  values (
    target_user_id, $1, (select auth.uid()), trim($2)
  )
  returning shout_id into new_shout_id;
  return new_shout_id;
end;
$$;

create or replace function public.admin_delete_profile_shout(target_shout_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;

  delete from public.community_profile_shouts
  where shout_id = target_shout_id;
  if not found then
    raise exception 'Profile message not found';
  end if;
end;
$$;

revoke all on function public.community_account_settings()
  from public, anon, authenticated;
revoke all on function public.community_set_shout_email_notifications(boolean)
  from public, anon, authenticated;
revoke all on function public.community_player_profile(text, boolean)
  from public, anon, authenticated;
revoke all on function public.community_add_profile_shout(text, text)
  from public, anon, authenticated;
revoke all on function public.admin_delete_profile_shout(uuid)
  from public, anon, authenticated;
grant execute on function public.community_account_settings()
  to authenticated;
grant execute on function public.community_set_shout_email_notifications(boolean)
  to authenticated;
grant execute on function public.community_player_profile(text, boolean)
  to authenticated;
grant execute on function public.community_add_profile_shout(text, text)
  to authenticated;
grant execute on function public.admin_delete_profile_shout(uuid)
  to authenticated;
