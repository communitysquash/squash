-- Link public scoreboard names to player profiles and add profile shouts/friends.

create or replace view public.member_competition_stats
with (security_invoker = false)
as
select
  case
    when coalesce(member.share_competition_stats, true) then stats.player_name
    else 'Anonymous player'
  end as player_name,
  case stats.competition
    when 'peteroberts' then 'Wednesday Handicap'
    when 'sltc' then 'Squash Levels Team Challenge'
    when 'generationcup' then 'Generation Cup'
    when 'juniorclubnight' then 'Junior Handicap'
    when 'racketballclubnight' then 'Racketball Handicap'
    when 'boxleagues' then 'Box Leagues'
    else stats.competition
  end as competition,
  stats.season,
  stats.points,
  stats.competition as competition_id,
  stats.details,
  case
    when coalesce(member.share_competition_stats, true) then stats.player_key
    else null
  end as player_key
from public.competition_stats as stats
left join public.member_profiles as member
  on member.player_key = stats.player_key;

revoke all on public.member_competition_stats from public, anon;
grant select on public.member_competition_stats to authenticated;

create or replace view public.member_leaderboard
with (security_invoker = false)
as
select
  summary.rank,
  case
    when coalesce(member.share_competition_stats, true) then coalesce(
      (
        select min(stats.player_name)
        from public.competition_stats as stats
        where stats.player_key = summary.player_key
      ),
      member.display_name
    )
    else 'Anonymous player'
  end as player_name,
  summary.level,
  summary.total_points,
  case
    when coalesce(member.share_competition_stats, true) then summary.player_key
    else null
  end as player_key
from public.player_summaries as summary
left join public.member_profiles as member
  on member.player_key = summary.player_key;

revoke all on public.member_leaderboard from public, anon;
grant select on public.member_leaderboard to authenticated;

insert into public.community_progression_rules (
  ability_id, minimum_level, description, is_live
)
values
  ('add_friend', 1, 'Add a player to your friends list', true),
  ('leave_profile_shout', 3, 'Leave a message on a player profile', true)
on conflict (ability_id) do update
set minimum_level = excluded.minimum_level,
    description = excluded.description,
    is_live = excluded.is_live;

create table if not exists public.community_profile_shouts (
  shout_id uuid primary key default gen_random_uuid(),
  profile_user_id uuid not null references auth.users(id) on delete cascade,
  author_user_id uuid not null references auth.users(id) on delete cascade,
  body text not null check (char_length(body) between 1 and 500),
  created_at timestamptz not null default now()
);

create index if not exists community_profile_shouts_recent_idx
  on public.community_profile_shouts (profile_user_id, created_at desc, shout_id desc);

create table if not exists public.community_friends (
  user_id uuid not null references auth.users(id) on delete cascade,
  friend_user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, friend_user_id),
  check (user_id <> friend_user_id)
);

create index if not exists community_friends_friend_idx
  on public.community_friends (friend_user_id);

alter table public.community_profile_shouts enable row level security;
alter table public.community_friends enable row level security;
revoke all on public.community_profile_shouts from public, anon, authenticated;
revoke all on public.community_friends from public, anon, authenticated;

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
        (avatar.status = 'approved' and (select auth.uid()) is not null)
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

revoke all on function public.community_can_read_avatar_path(text)
  from public, anon, authenticated;
grant execute on function public.community_can_read_avatar_path(text)
  to authenticated;

create or replace function public.community_player_profile(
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
  viewer_can_add_friend boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_viewer_user_id uuid := (select auth.uid());
  viewer_player_key text;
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
  into viewer_player_key, v_viewer_level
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
  where profile.player_key = target_player_key
    and profile.share_competition_stats;

  if not found then
    if exists (
      select 1
      from public.member_profiles as profile
      where profile.player_key = target_player_key
        and not profile.share_competition_stats
    ) then
      raise exception 'This player profile is not available';
    end if;
    select min(stats.player_name)
    into target_name
    from public.competition_stats as stats
    where stats.player_key = target_player_key;
    if target_name is null then
      raise exception 'Player profile not found';
    end if;
    select coalesce(summary.level, 1), coalesce(summary.total_points, 0), summary.rank
    into target_level, target_points, target_rank
    from public.player_summaries as summary
    where summary.player_key = target_player_key;
    target_level := coalesce(target_level, 1);
    target_points := coalesce(target_points, 0);
  else
    select coalesce(
      (
        select min(stats.player_name)
        from public.competition_stats as stats
        where stats.player_key = target_player_key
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

    select count(*) into target_shout_count
    from public.community_profile_shouts as shout
    where shout.profile_user_id = target_user_id;

    select coalesce(jsonb_agg(to_jsonb(recent) order by recent.created_at, recent.shout_id), '[]'::jsonb)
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
      where shout.profile_user_id = target_user_id
      order by shout.created_at desc, shout.shout_id desc
      limit case when include_all_shouts then null else 5 end
    ) as recent;

    select count(*) into target_friend_count
    from public.community_friends as friend
    where friend.user_id = target_user_id;
  end if;

  if viewer_player_key is not null then
    select count(*) into viewer_friend_count
    from public.community_friends as friend
    where friend.user_id = viewer_user_id;
  end if;

  friend_cap := target_level * 2 + 5;
  if target_user_id is not null and target_user_id <> v_viewer_user_id then
    select exists (
      select 1 from public.community_friends as friend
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
    target_user_id is not null
      and target_user_id <> v_viewer_user_id
      and public.community_can_use('leave_profile_shout'),
    v_viewer_user_id,
    v_viewer_level,
    viewer_friend_count,
    v_viewer_level * 2 + 5,
    viewer_player_key is not null,
    public.community_can_use('add_friend');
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

  select profile.user_id into target_user_id
  from public.member_profiles as profile
  where profile.player_key = target_player_key
    and profile.share_competition_stats;
  if not found then
    raise exception 'This player does not have an available member profile';
  end if;
  if target_user_id = (select auth.uid()) then
    raise exception 'You cannot leave a message on your own profile';
  end if;

  insert into public.community_profile_shouts (
    profile_user_id, author_user_id, body
  )
  values (target_user_id, (select auth.uid()), trim(shout_body))
  returning shout_id into new_shout_id;
  return new_shout_id;
end;
$$;

create or replace function public.community_add_friend(target_player_key text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_user_id uuid;
  viewer_level integer;
  current_friend_count bigint;
  friend_cap integer;
begin
  if not public.community_can_use('add_friend') then
    raise exception 'A linked player profile and level 1 are required to add friends';
  end if;

  select profile.user_id into target_user_id
  from public.member_profiles as profile
  where profile.player_key = target_player_key
    and profile.share_competition_stats;
  if not found then
    raise exception 'This player does not have an available member profile';
  end if;
  if target_user_id = (select auth.uid()) then
    raise exception 'You cannot add yourself as a friend';
  end if;

  select coalesce(summary.level, 1)
  into viewer_level
  from public.member_profiles as profile
  left join public.player_summaries as summary on summary.player_key = profile.player_key
  where profile.user_id = (select auth.uid())
  for update of profile;
  friend_cap := coalesce(viewer_level, 1) * 2 + 5;

  if exists (
    select 1 from public.community_friends as friend
    where friend.user_id = (select auth.uid())
      and friend.friend_user_id = target_user_id
  ) then
    return;
  end if;

  select count(*) into current_friend_count
  from public.community_friends as friend
  where friend.user_id = (select auth.uid());
  if current_friend_count >= friend_cap then
    raise exception 'Your friends list is full for your current level';
  end if;

  insert into public.community_friends (user_id, friend_user_id)
  values ((select auth.uid()), target_user_id)
  on conflict do nothing;
end;
$$;

create or replace function public.community_remove_friend(target_user_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.community_friends as friend
  where friend.user_id = (select auth.uid())
    and friend.friend_user_id = target_user_id;
  if not found then
    raise exception 'Friend was not found in your list';
  end if;
end;
$$;

revoke all on function public.community_player_profile(text, boolean)
  from public, anon, authenticated;
revoke all on function public.community_add_profile_shout(text, text)
  from public, anon, authenticated;
revoke all on function public.community_add_friend(text)
  from public, anon, authenticated;
revoke all on function public.community_remove_friend(uuid)
  from public, anon, authenticated;
grant execute on function public.community_player_profile(text, boolean)
  to authenticated;
grant execute on function public.community_add_profile_shout(text, text)
  to authenticated;
grant execute on function public.community_add_friend(text)
  to authenticated;
grant execute on function public.community_remove_friend(uuid)
  to authenticated;
