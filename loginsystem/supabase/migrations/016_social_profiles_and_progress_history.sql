-- Let members friend any public player and expose import-to-import progress.

alter table public.community_friends
  drop constraint if exists community_friends_pkey;

alter table public.community_friends
  alter column friend_user_id drop not null,
  add column if not exists friend_player_key text;

update public.community_friends as friendship
set friend_player_key = profile.player_key
from public.member_profiles as profile
where profile.user_id = friendship.friend_user_id
  and friendship.friend_player_key is null;

-- Preserve older friendships with member accounts that are not linked to a player profile.

with duplicate_friendships as (
  select
    ctid,
    row_number() over (
      partition by user_id, friend_player_key
      order by created_at, ctid
    ) as duplicate_number
  from public.community_friends
  where friend_player_key is not null
)
delete from public.community_friends as friendship
using duplicate_friendships as duplicate
where friendship.ctid = duplicate.ctid
  and duplicate.duplicate_number > 1;

create unique index if not exists community_friends_owner_player_unique
  on public.community_friends (user_id, friend_player_key);
create unique index if not exists community_friends_owner_unlinked_user_unique
  on public.community_friends (user_id, friend_user_id)
  where friend_player_key is null and friend_user_id is not null;
create index if not exists community_friends_player_idx
  on public.community_friends (friend_player_key);

alter table public.stats_activity
  add column if not exists previous_points numeric,
  add column if not exists new_points numeric,
  add column if not exists points_gained numeric,
  add column if not exists previous_rank integer,
  add column if not exists new_rank integer,
  add column if not exists previous_level integer,
  add column if not exists new_level integer;

update public.stats_activity
set previous_level = previous_value,
    new_level = new_value
where activity_type = 'level_up'
  and previous_level is null;

update public.stats_activity
set previous_rank = previous_value,
    new_rank = new_value
where activity_type = 'rank_change'
  and previous_rank is null;

alter table public.stats_activity
  drop constraint if exists stats_activity_activity_type_check;
alter table public.stats_activity
  add constraint stats_activity_activity_type_check
  check (activity_type in ('level_up', 'rank_change', 'stats_update'));

create or replace function public.community_add_friend(target_player_key text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_user_id uuid;
  viewer_player_key text;
  viewer_level integer := 1;
  current_friend_count bigint;
  friend_cap integer;
begin
  if not public.community_can_use('add_friend') then
    raise exception 'A linked player profile and level 1 are required to add friends';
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
  where profile.player_key = $1
    and profile.share_competition_stats;

  select profile.player_key, coalesce(summary.level, 1)
  into viewer_player_key, viewer_level
  from public.member_profiles as profile
  left join public.player_summaries as summary
    on summary.player_key = profile.player_key
  where profile.user_id = (select auth.uid())
  for update of profile;

  if $1 = viewer_player_key then
    raise exception 'You cannot add yourself as a friend';
  end if;

  update public.community_friends as friendship
  set friend_player_key = $1
  where friendship.user_id = (select auth.uid())
    and friendship.friend_user_id = target_user_id
    and friendship.friend_player_key is null;
  if found then
    return;
  end if;

  if exists (
    select 1
    from public.community_friends as friendship
    where friendship.user_id = (select auth.uid())
      and friendship.friend_player_key = $1
  ) then
    return;
  end if;

  friend_cap := coalesce(viewer_level, 1) * 2 + 5;
  select count(*)
  into current_friend_count
  from public.community_friends as friendship
  where friendship.user_id = (select auth.uid());
  if current_friend_count >= friend_cap then
    raise exception 'Your friends list is full for your current level';
  end if;

  insert into public.community_friends (
    user_id, friend_user_id, friend_player_key
  )
  values ((select auth.uid()), target_user_id, $1)
  on conflict (user_id, friend_player_key) do nothing;
end;
$$;

create or replace function public.community_remove_friend_by_player_key(
  target_player_key text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.community_friends as friendship
  where friendship.user_id = (select auth.uid())
    and (
      friendship.friend_player_key = target_player_key
      or (
        friendship.friend_player_key is null
        and exists (
          select 1
          from public.member_profiles as profile
          where profile.user_id = friendship.friend_user_id
            and profile.player_key = target_player_key
        )
      )
    );
  if not found then
    raise exception 'Friend was not found in your list';
  end if;
end;
$$;

drop function public.community_list_friends();
create function public.community_list_friends()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with viewer as (
    select
      coalesce(summary.level, 1)::integer as member_level,
      (
        select count(*)
        from public.community_friends as friendship
        where friendship.user_id = profile.user_id
      )::integer as friends_used
    from public.member_profiles as profile
    left join public.player_summaries as summary
      on summary.player_key = profile.player_key
    where profile.user_id = (select auth.uid())
  ),
  friend_rows as (
    select
      friendship.friend_user_id,
      coalesce(friendship.friend_player_key, profile.player_key) as friend_player_key,
      profile.user_id is null as is_unregistered,
      coalesce(profile.share_competition_stats, true) as share_competition_stats,
      coalesce(summary.level, 1)::integer as member_level,
      coalesce(summary.total_points, 0)::numeric as total_points,
      summary.rank as member_rank,
      case
        when profile.user_id is null or profile.share_competition_stats then
          coalesce(
            (
              select min(stats.player_name)
              from public.competition_stats as stats
              where stats.player_key = coalesce(
                friendship.friend_player_key,
                profile.player_key
              )
            ),
            profile.display_name,
            'Community player'
          )
        else coalesce(profile.display_name, 'Community member')
      end as friend_name,
      avatar.object_path as approved_avatar_path,
      friendship.created_at as friendship_created_at
    from public.community_friends as friendship
    left join public.member_profiles as profile
      on profile.user_id = friendship.friend_user_id
    left join public.player_summaries as summary
      on summary.player_key = coalesce(friendship.friend_player_key, profile.player_key)
    left join lateral (
      select community_avatar.object_path
      from public.community_avatars as community_avatar
      where community_avatar.user_id = friendship.friend_user_id
        and community_avatar.status = 'approved'
      order by community_avatar.reviewed_at desc nulls last
      limit 1
    ) as avatar on true
    where friendship.user_id = (select auth.uid())
      and (
        exists (
          select 1
          from public.competition_stats as stats
          where stats.player_key = friendship.friend_player_key
        )
        or (
        friendship.user_id = (select auth.uid())
        and friendship.friend_player_key is null
        and friendship.friend_user_id is not null
        )
      )
  )
  select jsonb_build_object(
    'member_level', coalesce((select viewer.member_level from viewer), 1),
    'friends_used', coalesce((select viewer.friends_used from viewer), 0),
    'friend_limit', coalesce((select viewer.member_level from viewer), 1) * 2 + 5,
    'friends', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'friend_user_id', friend.friend_user_id,
            'friend_key', friend.friend_player_key,
            'player_key', case
              when friend.friend_player_key is not null
                and (friend.is_unregistered or friend.share_competition_stats)
                then friend.friend_player_key
              else null
            end,
            'profile_available',
              friend.friend_player_key is not null
                and (friend.is_unregistered or friend.share_competition_stats),
            'friend_name', friend.friend_name,
            'member_level', friend.member_level,
            'total_points', friend.total_points,
            'member_rank', friend.member_rank,
            'approved_avatar_path', friend.approved_avatar_path,
            'friendship_created_at', friend.friendship_created_at
          )
          order by lower(friend.friend_name), friend.friend_player_key
        )
        from friend_rows as friend
      ),
      '[]'::jsonb
    )
  )
  where (select auth.uid()) is not null;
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
  member_role text,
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
  target_role text := 'Competition player';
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

  select
    profile.user_id,
    coalesce(summary.level, 1),
    coalesce(summary.total_points, 0),
    summary.rank,
    case
      when profile.role = 'admin' then 'Administrator'
      when profile.is_moderator then 'Moderator'
      when profile.user_id is not null then 'Community member'
      else 'Competition player'
    end
  into target_user_id, target_level, target_points, target_rank, target_role
  from public.competition_stats as stats
  left join public.member_profiles as profile
    on profile.player_key = stats.player_key
  left join public.player_summaries as summary
    on summary.player_key = stats.player_key
  where stats.player_key = $1
  limit 1;

  select min(stats.player_name)
  into target_name
  from public.competition_stats as stats
  where stats.player_key = $1;

  if target_user_id is not null then
    select avatar.object_path
    into target_avatar
    from public.community_avatars as avatar
    where avatar.user_id = target_user_id
      and avatar.status = 'approved'
    order by avatar.reviewed_at desc nulls last
    limit 1;

    select count(*)
    into target_friend_count
    from public.community_friends as friendship
    where friendship.user_id = target_user_id;
  end if;

  select count(*)
  into target_shout_count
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

  select count(*)
  into viewer_friend_count
  from public.community_friends as friendship
  where friendship.user_id = v_viewer_user_id;

  friend_cap := target_level * 2 + 5;
  select exists (
    select 1
    from public.community_friends as friendship
    where friendship.user_id = v_viewer_user_id
      and (
        friendship.friend_player_key = $1
        or (
          friendship.friend_player_key is null
          and friendship.friend_user_id = target_user_id
        )
      )
  )
  into friend_exists;

  return query select
    target_user_id,
    $1,
    target_name,
    target_level,
    target_points,
    target_rank,
    target_avatar,
    target_user_id is not null,
    target_role,
    target_shout_count,
    target_shouts,
    target_friend_count,
    friend_cap,
    $1 is distinct from v_viewer_player_key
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

create or replace function public.community_player_activity(
  target_player_key text,
  limit_count integer default 10
)
returns table (
  activity_id bigint,
  activity_type text,
  points_gained numeric,
  previous_points numeric,
  new_points numeric,
  previous_rank integer,
  new_rank integer,
  previous_level integer,
  new_level integer,
  created_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required to view player activity';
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

  return query
  select
    activity.activity_id,
    activity.activity_type,
    activity.points_gained,
    activity.previous_points,
    activity.new_points,
    coalesce(activity.previous_rank,
      case when activity.activity_type = 'rank_change' then activity.previous_value end),
    coalesce(activity.new_rank,
      case when activity.activity_type = 'rank_change' then activity.new_value end),
    coalesce(activity.previous_level,
      case when activity.activity_type = 'level_up' then activity.previous_value end),
    coalesce(activity.new_level,
      case when activity.activity_type = 'level_up' then activity.new_value end),
    activity.created_at
  from public.stats_activity as activity
  where activity.player_key = $1
  order by activity.created_at desc, activity.activity_id desc
  limit greatest(1, least(coalesce(limit_count, 10), 50));
end;
$$;

create or replace function public.community_my_points_activity(
  limit_count integer default 10
)
returns table (
  activity_id bigint,
  points_gained numeric,
  created_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    activity.activity_id,
    activity.points_gained,
    activity.created_at
  from public.stats_activity as activity
  join public.member_profiles as profile
    on profile.player_key = activity.player_key
  where profile.user_id = (select auth.uid())
    and activity.points_gained is not null
    and activity.points_gained <> 0
  order by activity.created_at desc, activity.activity_id desc
  limit greatest(1, least(coalesce(limit_count, 10), 50));
$$;

drop function public.community_recent_stats_activity(integer);
create function public.community_recent_stats_activity(
  limit_count integer default 12
)
returns table (
  activity_id bigint,
  activity_type text,
  player_name text,
  player_key text,
  points_gained numeric,
  previous_rank integer,
  new_rank integer,
  previous_level integer,
  new_level integer,
  created_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    activity.activity_id,
    activity.activity_type,
    case
      when coalesce(member.share_competition_stats, true) then coalesce(
        (
          select min(stats.player_name)
          from public.competition_stats as stats
          where stats.player_key = activity.player_key
        ),
        member.display_name,
        'Community player'
      )
      else 'Anonymous player'
    end,
    case
      when coalesce(member.share_competition_stats, true)
        then activity.player_key
      else null
    end,
    activity.points_gained,
    coalesce(activity.previous_rank,
      case when activity.activity_type = 'rank_change' then activity.previous_value end),
    coalesce(activity.new_rank,
      case when activity.activity_type = 'rank_change' then activity.new_value end),
    coalesce(activity.previous_level,
      case when activity.activity_type = 'level_up' then activity.previous_value end),
    coalesce(activity.new_level,
      case when activity.activity_type = 'level_up' then activity.new_value end),
    activity.created_at
  from public.stats_activity as activity
  left join public.member_profiles as member
    on member.player_key = activity.player_key
  where (select auth.uid()) is not null
  order by activity.created_at desc, activity.activity_id desc
  limit greatest(1, least(coalesce(limit_count, 12), 50));
$$;

create or replace function public.admin_replace_competition_data(
  stat_rows jsonb,
  summary_rows jsonb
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
  if jsonb_typeof(stat_rows) is distinct from 'array'
    or jsonb_typeof(summary_rows) is distinct from 'array' then
    raise exception 'Competition data must be supplied as arrays';
  end if;
  if jsonb_array_length(stat_rows) > 50000
    or jsonb_array_length(summary_rows) > 20000 then
    raise exception 'Competition import is larger than the allowed limit';
  end if;

  create temporary table previous_player_summaries
  on commit drop
  as
  select player_key, level, total_points, rank
  from public.player_summaries;

  delete from public.competition_stats where id is not null;
  delete from public.player_summaries where player_key is not null;

  insert into public.competition_stats (
    player_key, player_name, competition, season, points, details
  )
  select
    imported.player_key, imported.player_name, imported.competition,
    imported.season, imported.points, coalesce(imported.details, '{}'::jsonb)
  from jsonb_to_recordset(stat_rows) as imported(
    player_key text,
    player_name text,
    competition text,
    season text,
    points numeric,
    details jsonb
  );

  insert into public.player_summaries (
    player_key, level, total_points, rank
  )
  select imported.player_key, imported.level, imported.total_points, imported.rank
  from jsonb_to_recordset(summary_rows) as imported(
    player_key text,
    level integer,
    total_points numeric,
    rank integer
  );

  insert into public.stats_activity (
    player_key,
    activity_type,
    previous_value,
    new_value,
    previous_points,
    new_points,
    points_gained,
    previous_rank,
    new_rank,
    previous_level,
    new_level
  )
  select
    previous.player_key,
    'stats_update',
    coalesce(previous.rank, 0),
    coalesce(current.rank, 0),
    previous.total_points,
    current.total_points,
    current.total_points - previous.total_points,
    previous.rank,
    current.rank,
    previous.level,
    current.level
  from pg_temp.previous_player_summaries as previous
  join public.player_summaries as current
    on current.player_key = previous.player_key
  where current.total_points is distinct from previous.total_points
     or current.rank is distinct from previous.rank
     or current.level is distinct from previous.level;
end;
$$;

create or replace function public.community_player_profile_role(
  target_player_key text
)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when profile.role = 'admin' then 'Administrator'
    when profile.is_moderator then 'Moderator'
    when profile.user_id is not null then 'Community member'
    else 'Competition player'
  end
  from public.member_profiles as profile
  where profile.player_key = target_player_key
    and profile.share_competition_stats
  union all
  select 'Competition player'
  where not exists (
    select 1
    from public.member_profiles as profile
    where profile.player_key = target_player_key
      and profile.share_competition_stats
  )
    and exists (
      select 1
      from public.competition_stats as stats
      where stats.player_key = target_player_key
    )
  limit 1;
$$;

revoke all on function public.community_add_friend(text)
  from public, anon, authenticated;
revoke all on function public.community_remove_friend_by_player_key(text)
  from public, anon, authenticated;
revoke all on function public.community_list_friends()
  from public, anon, authenticated;
revoke all on function public.community_player_profile(text, boolean)
  from public, anon, authenticated;
revoke all on function public.community_player_activity(text, integer)
  from public, anon, authenticated;
revoke all on function public.community_my_points_activity(integer)
  from public, anon, authenticated;
revoke all on function public.community_recent_stats_activity(integer)
  from public, anon, authenticated;
revoke all on function public.admin_replace_competition_data(jsonb, jsonb)
  from public, anon;
revoke all on function public.community_player_profile_role(text)
  from public, anon, authenticated;
grant execute on function public.community_add_friend(text)
  to authenticated;
grant execute on function public.community_remove_friend_by_player_key(text)
  to authenticated;
grant execute on function public.community_list_friends()
  to authenticated;
grant execute on function public.community_player_profile(text, boolean)
  to authenticated;
grant execute on function public.community_player_activity(text, integer)
  to authenticated;
grant execute on function public.community_my_points_activity(integer)
  to authenticated;
grant execute on function public.community_recent_stats_activity(integer)
  to authenticated;
grant execute on function public.admin_replace_competition_data(jsonb, jsonb)
  to authenticated;
grant execute on function public.community_player_profile_role(text)
  to authenticated;
