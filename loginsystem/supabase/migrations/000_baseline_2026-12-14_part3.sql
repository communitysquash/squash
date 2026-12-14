-- Baseline part 3 of 4 (2026-12-14).
-- FRESH DATABASES ONLY: run parts 1-4 in order, then numbered migrations
-- from 065 onwards. Do NOT run on the existing production database,
-- which already has these applied. Original files are archived in
-- migrations/archive-001-064/.
-- ===== 033_team_results_activity_feed.sql =====
-- Record new or changed LeagueMaster matches in the overview and player feeds.

create or replace function public.admin_replace_team_stats(
  target_season text,
  team_rows jsonb,
  match_rows jsonb
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  saved_count integer;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;
  if target_season is null or target_season !~ '^[0-9]{4}/[0-9]{2,4}$' then
    raise exception 'Team stats season is invalid';
  end if;
  if jsonb_typeof(team_rows) is distinct from 'array' then
    raise exception 'Team stats must be supplied as an array';
  end if;
  if jsonb_array_length(team_rows) < 1 or jsonb_array_length(team_rows) > 5000 then
    raise exception 'Team stats must contain between 1 and 5000 players';
  end if;
  if jsonb_typeof(match_rows) is distinct from 'array' then
    raise exception 'Team match details must be supplied as an array';
  end if;
  if jsonb_array_length(match_rows) > 50000 then
    raise exception 'Team match details exceed the allowed limit';
  end if;
  if exists (
    select 1
    from jsonb_to_recordset(team_rows) as imported(
      source_player_id text,
      player_key text,
      player_name text,
      matches_played integer,
      matches_won integer,
      games_won integer,
      highest_team integer
    )
    where imported.source_player_id is null
      or imported.source_player_id !~ '^[0-9]+$'
      or imported.player_key is null
      or imported.player_name is null
      or btrim(imported.player_name) = ''
      or imported.matches_played is null
      or imported.matches_played < 0
      or imported.matches_won is null
      or imported.matches_won < 0
      or imported.matches_won > imported.matches_played
      or imported.games_won is null
      or imported.games_won < 0
      or (imported.highest_team is not null and imported.highest_team < 1)
  ) then
    raise exception 'Team stats contain invalid player results';
  end if;
  if (
    select count(*) <> count(distinct imported.source_player_id)
    from jsonb_to_recordset(team_rows) as imported(source_player_id text)
  ) then
    raise exception 'Team stats contain duplicate player records';
  end if;
  if exists (
    select 1
    from jsonb_to_recordset(match_rows) as imported(
      source_player_id text,
      fixture_id text,
      played_on text,
      opponent_name text,
      team_number integer,
      team_name text,
      opponent_team_number integer,
      opponent_team_name text,
      division_name text,
      division_number integer,
      string_position integer,
      result text,
      games_won integer,
      games_lost integer
    )
    where imported.source_player_id is null
      or imported.source_player_id !~ '^[0-9]+$'
      or imported.fixture_id is null
      or imported.fixture_id !~ '^[0-9]+$'
      or imported.played_on is null
      or imported.played_on !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
      or imported.opponent_name is null
      or btrim(imported.opponent_name) = ''
      or imported.team_number is null
      or imported.team_number < 1
      or imported.team_name is null
      or btrim(imported.team_name) = ''
      or (imported.opponent_team_number is not null and imported.opponent_team_number < 1)
      or imported.opponent_team_name is null
      or btrim(imported.opponent_team_name) = ''
      or imported.division_name is null
      or btrim(imported.division_name) = ''
      or (imported.division_number is not null and imported.division_number < 1)
      or imported.string_position is null
      or imported.string_position < 1
      or (imported.result is not null and imported.result not in ('Won', 'Lost', 'Draw'))
      or (imported.games_won is not null and imported.games_won < 0)
      or (imported.games_lost is not null and imported.games_lost < 0)
      or not exists (
        select 1
        from jsonb_to_recordset(team_rows) as team(source_player_id text)
        where team.source_player_id = imported.source_player_id
      )
  ) then
    raise exception 'Team match details contain invalid or unmatched player results';
  end if;
  if (
    select count(*) <> count(distinct (imported.source_player_id, imported.fixture_id))
    from jsonb_to_recordset(match_rows) as imported(
      source_player_id text,
      fixture_id text
    )
  ) then
    raise exception 'Team match details contain duplicate fixtures';
  end if;

  -- This per-session snapshot is dropped at transaction end and is not exposed
  -- through the public schema or client roles.
  create temporary table previous_team_match_details
  on commit drop
  as
  select *
  from public.team_player_match_stats
  where season = target_season;

  -- Replace only this fully scraped season; any failure rolls back the function call.
  delete from public.team_match_stats
  where season = target_season;

  insert into public.team_match_stats (
    season,
    source_player_id,
    player_key,
    player_name,
    matches_played,
    matches_won,
    games_won,
    highest_team
  )
  select
    target_season,
    imported.source_player_id,
    imported.player_key,
    imported.player_name,
    imported.matches_played,
    imported.matches_won,
    imported.games_won,
    imported.highest_team
  from jsonb_to_recordset(team_rows) as imported(
    source_player_id text,
    player_key text,
    player_name text,
    matches_played integer,
    matches_won integer,
    games_won integer,
    highest_team integer
  );
  get diagnostics saved_count = row_count;

  insert into public.team_player_match_stats (
    season,
    source_player_id,
    fixture_id,
    played_on,
    opponent_name,
    team_number,
    team_name,
    opponent_team_number,
    opponent_team_name,
    division_name,
    division_number,
    string_position,
    result,
    games_won,
    games_lost
  )
  select
    target_season,
    imported.source_player_id,
    imported.fixture_id,
    imported.played_on::date,
    imported.opponent_name,
    imported.team_number,
    imported.team_name,
    imported.opponent_team_number,
    imported.opponent_team_name,
    imported.division_name,
    imported.division_number,
    imported.string_position,
    imported.result,
    imported.games_won,
    imported.games_lost
  from jsonb_to_recordset(match_rows) as imported(
    source_player_id text,
    fixture_id text,
    played_on text,
    opponent_name text,
    team_number integer,
    team_name text,
    opponent_team_number integer,
    opponent_team_name text,
    division_name text,
    division_number integer,
    string_position integer,
    result text,
    games_won integer,
    games_lost integer
  );

  with changed_matches as (
    select current_match.*
    from public.team_player_match_stats as current_match
    left join pg_temp.previous_team_match_details as previous_match
      on previous_match.season = current_match.season
      and previous_match.source_player_id = current_match.source_player_id
      and previous_match.fixture_id = current_match.fixture_id
    where current_match.season = target_season
      and (
        previous_match.fixture_id is null
        or row(
          previous_match.played_on,
          previous_match.opponent_name,
          previous_match.team_number,
          previous_match.team_name,
          previous_match.opponent_team_number,
          previous_match.opponent_team_name,
          previous_match.division_name,
          previous_match.division_number,
          previous_match.string_position,
          previous_match.result,
          previous_match.games_won,
          previous_match.games_lost
        ) is distinct from row(
          current_match.played_on,
          current_match.opponent_name,
          current_match.team_number,
          current_match.team_name,
          current_match.opponent_team_number,
          current_match.opponent_team_name,
          current_match.division_name,
          current_match.division_number,
          current_match.string_position,
          current_match.result,
          current_match.games_won,
          current_match.games_lost
        )
      )
  ),
  player_updates as (
    select
      team.player_key,
      jsonb_agg(
        jsonb_build_object(
          'played_on', changed.played_on,
          'opponent_name', changed.opponent_name,
          'team_name', changed.team_name,
          'team_number', changed.team_number,
          'opponent_team_name', changed.opponent_team_name,
          'opponent_team_number', changed.opponent_team_number,
          'division_name', changed.division_name,
          'division_number', changed.division_number,
          'string_position', changed.string_position,
          'result', changed.result,
          'games_won', changed.games_won,
          'games_lost', changed.games_lost
        )
        order by changed.played_on, changed.fixture_id
      ) as match_updates
    from changed_matches as changed
    join public.team_match_stats as team
      on team.season = changed.season
      and team.source_player_id = changed.source_player_id
    group by team.player_key
  )
  insert into public.stats_activity (
    player_key,
    activity_type,
    previous_value,
    new_value,
    changed_competitions
  )
  select
    updates.player_key,
    'stats_update',
    0,
    0,
    jsonb_build_array(
      jsonb_build_object(
        'competition', 'teams',
        'season', target_season,
        'team_matches', updates.match_updates
      )
    )
  from player_updates as updates
  where jsonb_array_length(updates.match_updates) > 0;

  return saved_count;
end;
$$;

-- Make existing match rows visible in activity feeds once, after this migration.
with player_matches as (
  select
    team.player_key,
    match_stats.season,
    jsonb_agg(
      jsonb_build_object(
        'played_on', match_stats.played_on,
        'opponent_name', match_stats.opponent_name,
        'team_name', match_stats.team_name,
        'team_number', match_stats.team_number,
        'opponent_team_name', match_stats.opponent_team_name,
        'opponent_team_number', match_stats.opponent_team_number,
        'division_name', match_stats.division_name,
        'division_number', match_stats.division_number,
        'string_position', match_stats.string_position,
        'result', match_stats.result,
        'games_won', match_stats.games_won,
        'games_lost', match_stats.games_lost
      )
      order by match_stats.played_on, match_stats.fixture_id
    ) as match_updates
  from public.team_player_match_stats as match_stats
  join public.team_match_stats as team
    on team.season = match_stats.season
    and team.source_player_id = match_stats.source_player_id
  group by team.player_key, match_stats.season
)
insert into public.stats_activity (
  player_key,
  activity_type,
  previous_value,
  new_value,
  changed_competitions
)
select
  player_matches.player_key,
  'stats_update',
  0,
  0,
  jsonb_build_array(
    jsonb_build_object(
      'competition', 'teams',
      'season', player_matches.season,
      'team_matches', player_matches.match_updates
    )
  )
from player_matches;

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
  ) and not exists (
    select 1
    from public.team_match_stats as team
    where team.player_key = $1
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
  from (select $1::text as player_key) as target
  left join public.member_profiles as profile
    on profile.player_key = target.player_key
  left join public.player_summaries as summary
    on summary.player_key = target.player_key;

  select coalesce(
    (
      select min(stats.player_name)
      from public.competition_stats as stats
      where stats.player_key = $1
    ),
    (
      select min(team.player_name)
      from public.team_match_stats as team
      where team.player_key = $1
    ),
    (
      select profile.display_name
      from public.member_profiles as profile
      where profile.player_key = $1
    )
  )
  into target_name;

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
  include_all_history boolean default false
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
  changed_competitions jsonb,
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
  ) and not exists (
    select 1
    from public.team_match_stats as team
    where team.player_key = $1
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
  with activity_progress as (
    select
      activity.*,
      coalesce(activity.previous_rank,
        case when activity.activity_type = 'rank_change' then activity.previous_value end) as progress_previous_rank,
      coalesce(activity.new_rank,
        case when activity.activity_type = 'rank_change' then activity.new_value end) as progress_new_rank,
      coalesce(activity.previous_level,
        case when activity.activity_type = 'level_up' then activity.previous_value end) as progress_previous_level,
      coalesce(activity.new_level,
        case when activity.activity_type = 'level_up' then activity.new_value end) as progress_new_level
    from public.stats_activity as activity
    where activity.player_key = $1
  )
  select
    activity.activity_id,
    activity.activity_type,
    case when activity.points_gained > 0 then activity.points_gained end,
    activity.previous_points,
    activity.new_points,
    activity.progress_previous_rank,
    activity.progress_new_rank,
    activity.progress_previous_level,
    activity.progress_new_level,
    coalesce(
      (
        select jsonb_agg(event.value order by event.ordinality)
        from jsonb_array_elements(activity.changed_competitions)
          with ordinality as event(value, ordinality)
        where coalesce((event.value ->> 'points_gained')::numeric, 0) > 0
          or (
            (event.value ->> 'previous_rank') ~ '^[0-9]+$'
            and (event.value ->> 'new_rank') ~ '^[0-9]+$'
            and (event.value ->> 'new_rank')::integer < (event.value ->> 'previous_rank')::integer
          )
          or (
            jsonb_typeof(event.value -> 'team_matches') = 'array'
            and jsonb_array_length(event.value -> 'team_matches') > 0
          )
      ),
      '[]'::jsonb
    ),
    activity.created_at
  from activity_progress as activity
  where coalesce(activity.points_gained, 0) > 0
     or (
       activity.progress_previous_rank is not null
       and activity.progress_new_rank is not null
       and activity.progress_new_rank < activity.progress_previous_rank
     )
     or (
       activity.progress_previous_level is not null
       and activity.progress_new_level > activity.progress_previous_level
     )
     or exists (
       select 1
       from jsonb_array_elements(activity.changed_competitions) as event(value)
       where coalesce((event.value ->> 'points_gained')::numeric, 0) > 0
          or (
            jsonb_typeof(event.value -> 'team_matches') = 'array'
            and jsonb_array_length(event.value -> 'team_matches') > 0
          )
     )
  order by activity.created_at desc, activity.activity_id desc
  limit case when include_all_history then null else 5 end;
end;
$$;

create or replace function public.community_recent_stats_activity(
  limit_count integer default 101,
  offset_count integer default 0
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
  changed_competitions jsonb,
  created_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  with activity_progress as (
    select
      activity.*,
      coalesce(activity.previous_rank,
        case when activity.activity_type = 'rank_change' then activity.previous_value end) as progress_previous_rank,
      coalesce(activity.new_rank,
        case when activity.activity_type = 'rank_change' then activity.new_value end) as progress_new_rank,
      coalesce(activity.previous_level,
        case when activity.activity_type = 'level_up' then activity.previous_value end) as progress_previous_level,
      coalesce(activity.new_level,
        case when activity.activity_type = 'level_up' then activity.new_value end) as progress_new_level
    from public.stats_activity as activity
  )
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
        (
          select min(team.player_name)
          from public.team_match_stats as team
          where team.player_key = activity.player_key
        ),
        'Community player'
      )
      else 'Anonymous player'
    end,
    case
      when coalesce(member.share_competition_stats, true) then activity.player_key
      else null
    end,
    case when activity.points_gained > 0 then activity.points_gained end,
    activity.progress_previous_rank,
    activity.progress_new_rank,
    activity.progress_previous_level,
    activity.progress_new_level,
    coalesce(
      (
        select jsonb_agg(event.value order by event.ordinality)
        from jsonb_array_elements(activity.changed_competitions)
          with ordinality as event(value, ordinality)
        where coalesce((event.value ->> 'points_gained')::numeric, 0) > 0
          or (
            jsonb_typeof(event.value -> 'team_matches') = 'array'
            and jsonb_array_length(event.value -> 'team_matches') > 0
          )
      ),
      '[]'::jsonb
    ),
    activity.created_at
  from activity_progress as activity
  left join public.member_profiles as member
    on member.player_key = activity.player_key
  where (select auth.uid()) is not null
    and (
      coalesce(activity.points_gained, 0) > 0
      or (
        activity.progress_previous_rank is not null
        and activity.progress_new_rank is not null
        and activity.progress_new_rank < activity.progress_previous_rank
      )
      or (
        activity.progress_previous_level is not null
        and activity.progress_new_level > activity.progress_previous_level
      )
      or exists (
        select 1
        from jsonb_array_elements(activity.changed_competitions) as event(value)
        where coalesce((event.value ->> 'points_gained')::numeric, 0) > 0
          or (
            jsonb_typeof(event.value -> 'team_matches') = 'array'
            and jsonb_array_length(event.value -> 'team_matches') > 0
          )
      )
    )
  order by activity.created_at desc, activity.activity_id desc
  limit greatest(1, least(coalesce(limit_count, 101), 101))
  offset greatest(0, coalesce(offset_count, 0));
$$;

revoke all on function public.community_player_activity(text, boolean)
  from public, anon, authenticated;
grant execute on function public.community_player_activity(text, boolean)
  to authenticated;
revoke all on function public.community_recent_stats_activity(integer, integer)
  from public, anon, authenticated;
grant execute on function public.community_recent_stats_activity(integer, integer)
  to authenticated;
revoke all on function public.admin_replace_team_stats(text, jsonb, jsonb)
  from public, anon, authenticated;
grant execute on function public.admin_replace_team_stats(text, jsonb, jsonb)
  to authenticated;

-- ===== 034_team_competitions.sql =====
-- Separate team-result snapshots by competition while keeping old rows as Main.

alter table public.team_match_stats
  add column competition_id text not null default 'main'
  check (competition_id in ('main', 'ladies', 'racketball'));

alter table public.team_player_match_stats
  add column competition_id text not null default 'main'
  check (competition_id in ('main', 'ladies', 'racketball'));

alter table public.team_player_match_stats
  drop constraint team_player_match_stats_season_source_player_id_fkey;
alter table public.team_player_match_stats
  drop constraint team_player_match_stats_pkey;
alter table public.team_match_stats
  drop constraint team_match_stats_pkey;

alter table public.team_match_stats
  add primary key (competition_id, season, source_player_id);
alter table public.team_player_match_stats
  add primary key (competition_id, season, source_player_id, fixture_id);
alter table public.team_player_match_stats
  add constraint team_player_match_stats_competition_season_player_fkey
  foreign key (competition_id, season, source_player_id)
  references public.team_match_stats (competition_id, season, source_player_id)
  on delete cascade;

create or replace view public.member_team_stats
with (security_invoker = false)
as
select
  stats.season,
  case
    when coalesce(member.share_competition_stats, true) then stats.player_name
    else 'Anonymous player'
  end as player_name,
  case
    when coalesce(member.share_competition_stats, true) then stats.player_key
    else null
  end as player_key,
  stats.matches_played,
  stats.matches_won,
  stats.games_won,
  stats.highest_team,
  stats.refreshed_at,
  stats.competition_id
from public.team_match_stats as stats
left join public.member_profiles as member
  on member.player_key = stats.player_key;

create or replace view public.member_team_player_match_stats
with (security_invoker = false)
as
select
  match_stats.season,
  case
    when coalesce(member.share_competition_stats, true) then team_stats.player_name
    else 'Anonymous player'
  end as player_name,
  case
    when coalesce(member.share_competition_stats, true) then team_stats.player_key
    else null
  end as player_key,
  match_stats.fixture_id,
  match_stats.played_on,
  match_stats.opponent_name,
  match_stats.team_number,
  match_stats.team_name,
  match_stats.opponent_team_number,
  match_stats.opponent_team_name,
  match_stats.division_name,
  match_stats.division_number,
  match_stats.string_position,
  match_stats.result,
  match_stats.games_won,
  match_stats.games_lost,
  match_stats.refreshed_at,
  match_stats.competition_id
from public.team_player_match_stats as match_stats
join public.team_match_stats as team_stats
  on team_stats.competition_id = match_stats.competition_id
  and team_stats.season = match_stats.season
  and team_stats.source_player_id = match_stats.source_player_id
left join public.member_profiles as member
  on member.player_key = team_stats.player_key;

create or replace function public.admin_replace_team_stats_for_competition(
  target_competition text,
  target_season text,
  team_rows jsonb,
  match_rows jsonb
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  saved_count integer;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;
  if target_competition is null
    or target_competition not in ('main', 'ladies', 'racketball') then
    raise exception 'Team stats competition is invalid';
  end if;
  if target_season is null or target_season !~ '^[0-9]{4}/[0-9]{2,4}$' then
    raise exception 'Team stats season is invalid';
  end if;
  if jsonb_typeof(team_rows) is distinct from 'array' then
    raise exception 'Team stats must be supplied as an array';
  end if;
  if jsonb_array_length(team_rows) > 5000 then
    raise exception 'Team stats must contain no more than 5000 players';
  end if;
  if jsonb_typeof(match_rows) is distinct from 'array' then
    raise exception 'Team match details must be supplied as an array';
  end if;
  if jsonb_array_length(match_rows) > 50000 then
    raise exception 'Team match details must contain no more than 50000 records';
  end if;
  if exists (
    select 1
    from jsonb_to_recordset(team_rows) as imported(
      source_player_id text,
      player_key text,
      player_name text,
      matches_played integer,
      matches_won integer,
      games_won integer,
      highest_team integer
    )
    where imported.source_player_id is null
      or imported.source_player_id !~ '^[0-9]+$'
      or imported.player_key is null
      or imported.player_name is null
      or btrim(imported.player_name) = ''
      or imported.matches_played is null
      or imported.matches_played < 0
      or imported.matches_won is null
      or imported.matches_won < 0
      or imported.matches_won > imported.matches_played
      or imported.games_won is null
      or imported.games_won < 0
      or (imported.highest_team is not null and imported.highest_team < 1)
  ) then
    raise exception 'Team stats contain invalid player results';
  end if;
  if (
    select count(*) <> count(distinct imported.source_player_id)
    from jsonb_to_recordset(team_rows) as imported(source_player_id text)
  ) then
    raise exception 'Team stats contain duplicate player records';
  end if;
  if exists (
    select 1
    from jsonb_to_recordset(match_rows) as imported(
      source_player_id text,
      fixture_id text,
      played_on text,
      opponent_name text,
      team_number integer,
      team_name text,
      opponent_team_number integer,
      opponent_team_name text,
      division_name text,
      division_number integer,
      string_position integer,
      result text,
      games_won integer,
      games_lost integer
    )
    where imported.source_player_id is null
      or imported.source_player_id !~ '^[0-9]+$'
      or imported.fixture_id is null
      or imported.fixture_id !~ '^[0-9]+$'
      or imported.played_on is null
      or imported.played_on !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
      or imported.opponent_name is null
      or btrim(imported.opponent_name) = ''
      or imported.team_number is null
      or imported.team_number < 1
      or imported.team_name is null
      or btrim(imported.team_name) = ''
      or (imported.opponent_team_number is not null and imported.opponent_team_number < 1)
      or imported.opponent_team_name is null
      or btrim(imported.opponent_team_name) = ''
      or imported.division_name is null
      or btrim(imported.division_name) = ''
      or (imported.division_number is not null and imported.division_number < 1)
      or imported.string_position is null
      or imported.string_position < 1
      or (imported.result is not null and imported.result not in ('Won', 'Lost', 'Draw'))
      or (imported.games_won is not null and imported.games_won < 0)
      or (imported.games_lost is not null and imported.games_lost < 0)
      or not exists (
        select 1
        from jsonb_to_recordset(team_rows) as team(source_player_id text)
        where team.source_player_id = imported.source_player_id
      )
  ) then
    raise exception 'Team match details contain invalid or unmatched player results';
  end if;
  if (
    select count(*) <> count(distinct (imported.source_player_id, imported.fixture_id))
    from jsonb_to_recordset(match_rows) as imported(
      source_player_id text,
      fixture_id text
    )
  ) then
    raise exception 'Team match details contain duplicate fixtures';
  end if;

  create temporary table previous_team_match_details
  on commit drop
  as
  select *
  from public.team_player_match_stats
  where competition_id = target_competition
    and season = target_season;

  delete from public.team_match_stats
  where competition_id = target_competition
    and season = target_season;

  insert into public.team_match_stats (
    competition_id,
    season,
    source_player_id,
    player_key,
    player_name,
    matches_played,
    matches_won,
    games_won,
    highest_team
  )
  select
    target_competition,
    target_season,
    imported.source_player_id,
    imported.player_key,
    imported.player_name,
    imported.matches_played,
    imported.matches_won,
    imported.games_won,
    imported.highest_team
  from jsonb_to_recordset(team_rows) as imported(
    source_player_id text,
    player_key text,
    player_name text,
    matches_played integer,
    matches_won integer,
    games_won integer,
    highest_team integer
  );
  get diagnostics saved_count = row_count;

  insert into public.team_player_match_stats (
    competition_id,
    season,
    source_player_id,
    fixture_id,
    played_on,
    opponent_name,
    team_number,
    team_name,
    opponent_team_number,
    opponent_team_name,
    division_name,
    division_number,
    string_position,
    result,
    games_won,
    games_lost
  )
  select
    target_competition,
    target_season,
    imported.source_player_id,
    imported.fixture_id,
    imported.played_on::date,
    imported.opponent_name,
    imported.team_number,
    imported.team_name,
    imported.opponent_team_number,
    imported.opponent_team_name,
    imported.division_name,
    imported.division_number,
    imported.string_position,
    imported.result,
    imported.games_won,
    imported.games_lost
  from jsonb_to_recordset(match_rows) as imported(
    source_player_id text,
    fixture_id text,
    played_on text,
    opponent_name text,
    team_number integer,
    team_name text,
    opponent_team_number integer,
    opponent_team_name text,
    division_name text,
    division_number integer,
    string_position integer,
    result text,
    games_won integer,
    games_lost integer
  );

  with changed_matches as (
    select current_match.*
    from public.team_player_match_stats as current_match
    left join pg_temp.previous_team_match_details as previous_match
      on previous_match.competition_id = current_match.competition_id
      and previous_match.season = current_match.season
      and previous_match.source_player_id = current_match.source_player_id
      and previous_match.fixture_id = current_match.fixture_id
    where current_match.competition_id = target_competition
      and current_match.season = target_season
      and (
        previous_match.fixture_id is null
        or row(
          previous_match.played_on,
          previous_match.opponent_name,
          previous_match.team_number,
          previous_match.team_name,
          previous_match.opponent_team_number,
          previous_match.opponent_team_name,
          previous_match.division_name,
          previous_match.division_number,
          previous_match.string_position,
          previous_match.result,
          previous_match.games_won,
          previous_match.games_lost
        ) is distinct from row(
          current_match.played_on,
          current_match.opponent_name,
          current_match.team_number,
          current_match.team_name,
          current_match.opponent_team_number,
          current_match.opponent_team_name,
          current_match.division_name,
          current_match.division_number,
          current_match.string_position,
          current_match.result,
          current_match.games_won,
          current_match.games_lost
        )
      )
  ),
  player_updates as (
    select
      team.player_key,
      jsonb_agg(
        jsonb_build_object(
          'played_on', changed.played_on,
          'opponent_name', changed.opponent_name,
          'team_name', changed.team_name,
          'team_number', changed.team_number,
          'opponent_team_name', changed.opponent_team_name,
          'opponent_team_number', changed.opponent_team_number,
          'division_name', changed.division_name,
          'division_number', changed.division_number,
          'string_position', changed.string_position,
          'result', changed.result,
          'games_won', changed.games_won,
          'games_lost', changed.games_lost
        )
        order by changed.played_on, changed.fixture_id
      ) as match_updates
    from changed_matches as changed
    join public.team_match_stats as team
      on team.competition_id = changed.competition_id
      and team.season = changed.season
      and team.source_player_id = changed.source_player_id
    group by team.player_key
  )
  insert into public.stats_activity (
    player_key,
    activity_type,
    previous_value,
    new_value,
    changed_competitions
  )
  select
    updates.player_key,
    'stats_update',
    0,
    0,
    jsonb_build_array(
      jsonb_build_object(
        'competition',
          case target_competition
            when 'main' then 'teams'
            when 'ladies' then 'ladies_teams'
            else 'racketball_teams'
          end,
        'season', target_season,
        'team_matches', updates.match_updates
      )
    )
  from player_updates as updates
  where jsonb_array_length(updates.match_updates) > 0;

  return saved_count;
end;
$$;

create or replace function public.admin_replace_team_stats(
  target_season text,
  team_rows jsonb,
  match_rows jsonb
)
returns integer
language sql
security definer
set search_path = ''
as $$
  select public.admin_replace_team_stats_for_competition(
    'main',
    target_season,
    team_rows,
    match_rows
  );
$$;

revoke all on function public.admin_replace_team_stats_for_competition(text, text, jsonb, jsonb)
  from public, anon, authenticated;
grant execute on function public.admin_replace_team_stats_for_competition(text, text, jsonb, jsonb)
  to authenticated;
revoke all on function public.admin_replace_team_stats(text, jsonb, jsonb)
  from public, anon, authenticated;
grant execute on function public.admin_replace_team_stats(text, jsonb, jsonb)
  to authenticated;

-- ===== 035_community_points_rules.sql =====
-- Keep Community Points rules editable in Google Sheets and calculate awards in SQL.

create table public.community_points_rules (
  singleton boolean primary key default true check (singleton),
  rules jsonb not null,
  updated_at timestamptz not null default now()
);

alter table public.community_points_rules enable row level security;
revoke all on public.community_points_rules from public, anon, authenticated;

insert into public.community_points_rules (singleton, rules)
values (
  true,
  '{
    "rounding": "floor",
    "competitions": {
      "peteroberts": {
        "win_match": 5,
        "weekly_wins": 20,
        "weekly_runner_up": 10,
        "weeks_played": 2,
        "season_placements": {"1": 250, "2": 100, "3": 75, "4": 60, "5": 50},
        "season_ranges": [
          {"minimum": 6, "maximum": 10, "points": 25},
          {"minimum": 11, "maximum": 25, "points": 10},
          {"minimum": 26, "maximum": 50, "points": 5}
        ]
      },
      "juniorclubnight": {
        "each_week_played": 1,
        "each_point": 1.5,
        "season_placements": {"1": 100, "2": 80, "3": 60, "4": 40, "5": 20}
      },
      "sltc": {
        "each_point": 3,
        "season_placements": {"1": 100, "2": 80, "3": 60, "4": 50}
      },
      "teams": {
        "matches_played": 1,
        "games_won": 1,
        "matches_won": 2,
        "team_multipliers": {"1": 10, "2": 7, "3": 5, "4": 3, "5": 2, "6": 1}
      },
      "racketballclubnight": {
        "each_point": 3,
        "season_placements": {"1": 100, "2": 80, "3": 60, "4": 50}
      },
      "boxleagues": {
        "seasons_played": 3,
        "matches_played": 1,
        "matches_won": 3,
        "league_points": 5,
        "league_championships": 100,
        "highest_league_bonus": {"1": 50, "2": 45, "3": 40, "4": 35, "5": 30, "6": 25, "7": 20, "8": 15, "9": 10}
      },
      "generationcup": {
        "each_point": 3,
        "season_placements": {"1": 100, "2": 80, "3": 60, "4": 50}
      }
    }
  }'::jsonb
)
on conflict (singleton) do nothing;

create or replace function public.community_points_get_rules()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select rules
  from public.community_points_rules
  where singleton = true
    and (select auth.uid()) is not null;
$$;

create or replace function public.community_points_json_number(
  source jsonb,
  key_name text
)
returns numeric
language sql
immutable
set search_path = ''
as $$
  select case
    when source ->> key_name ~ '^-?[0-9]+(\.[0-9]+)?$'
      then (source ->> key_name)::numeric
    else 0
  end;
$$;

create or replace function public.community_points_place_bonus(
  rules jsonb,
  competition_key text,
  place integer
)
returns numeric
language plpgsql
immutable
set search_path = ''
as $$
declare
  exact_bonus numeric;
  range_bonus numeric;
  placement_range jsonb;
begin
  if place < 1 then
    return 0;
  end if;

  if rules #>> array['competitions', competition_key, 'season_placements', place::text]
    ~ '^[0-9]+(\.[0-9]+)?$' then
    return (rules #>> array['competitions', competition_key, 'season_placements', place::text])::numeric;
  end if;

  for placement_range in
    select value
    from jsonb_array_elements(
      coalesce(rules #> array['competitions', competition_key, 'season_ranges'], '[]'::jsonb)
    )
  loop
    if place between (placement_range ->> 'minimum')::integer
      and (placement_range ->> 'maximum')::integer then
      range_bonus := public.community_points_json_number(placement_range, 'points');
      return coalesce(range_bonus, 0);
    end if;
  end loop;

  return 0;
end;
$$;

create or replace function public.community_points_for_result(
  competition_key text,
  details jsonb,
  rules jsonb
)
returns numeric
language plpgsql
immutable
set search_path = ''
as $$
declare
  rule_set jsonb := rules #> array['competitions', competition_key];
  place integer := public.community_points_json_number(details, 'place')::integer;
  result_points numeric := 0;
  high_box integer;
begin
  if competition_key = 'peteroberts' then
    result_points :=
      public.community_points_json_number(details, 'wins') * public.community_points_json_number(rule_set, 'win_match')
      + public.community_points_json_number(details, 'weeklyWins') * public.community_points_json_number(rule_set, 'weekly_wins')
      + public.community_points_json_number(details, 'runnersUp') * public.community_points_json_number(rule_set, 'weekly_runner_up')
      + public.community_points_json_number(details, 'weeks') * public.community_points_json_number(rule_set, 'weeks_played')
      + public.community_points_place_bonus(rules, competition_key, place);
  elsif competition_key = 'juniorclubnight' then
    result_points :=
      public.community_points_json_number(details, 'weeks') * public.community_points_json_number(rule_set, 'each_week_played')
      + public.community_points_json_number(details, 'score') * public.community_points_json_number(rule_set, 'each_point')
      + public.community_points_place_bonus(rules, competition_key, place);
  elsif competition_key = 'sltc' then
    result_points :=
      public.community_points_json_number(details, 'points') * public.community_points_json_number(rule_set, 'each_point')
      + public.community_points_place_bonus(rules, competition_key, place);
  elsif competition_key = 'racketballclubnight' then
    result_points :=
      public.community_points_json_number(details, 'score') * public.community_points_json_number(rule_set, 'each_point')
      + public.community_points_place_bonus(rules, competition_key, place);
  elsif competition_key = 'generationcup' then
    result_points :=
      public.community_points_json_number(details, 'score') * public.community_points_json_number(rule_set, 'each_point')
      + public.community_points_place_bonus(rules, competition_key, place);
  elsif competition_key = 'boxleagues' then
    high_box := public.community_points_json_number(details, 'highBox')::integer;
    result_points :=
      public.community_points_json_number(details, 'seasons') * public.community_points_json_number(rule_set, 'seasons_played')
      + public.community_points_json_number(details, 'played') * public.community_points_json_number(rule_set, 'matches_played')
      + public.community_points_json_number(details, 'won') * public.community_points_json_number(rule_set, 'matches_won')
      + public.community_points_json_number(details, 'points') * public.community_points_json_number(rule_set, 'league_points')
      + public.community_points_json_number(details, 'leagueChampions') * public.community_points_json_number(rule_set, 'league_championships')
      + public.community_points_json_number(
          rule_set -> 'highest_league_bonus',
          high_box::text
        );
  else
    raise exception 'Unsupported Community Points competition: %', competition_key;
  end if;

  return floor(result_points);
end;
$$;

create or replace function public.community_points_rebuild(
  rules jsonb,
  previous_summaries jsonb,
  previous_competition_totals jsonb
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  updated_players integer;
begin
  delete from public.competition_stats
  where competition in ('teams', 'ladies_teams', 'racketball_teams');

  insert into public.competition_stats (
    player_key,
    player_name,
    competition,
    season,
    points,
    details
  )
  select
    player.player_key,
    player.player_name,
    case player.competition_id
      when 'main' then 'teams'
      when 'ladies' then 'ladies_teams'
      else 'racketball_teams'
    end,
    player.season,
    floor(sum(
      (
        public.community_points_json_number(configured.team_rules, 'matches_played')
        + coalesce(match_stats.games_won, 0) * public.community_points_json_number(configured.team_rules, 'games_won')
        + case when match_stats.result = 'Won'
          then public.community_points_json_number(configured.team_rules, 'matches_won')
          else 0
        end
      ) * coalesce(
        case
          when rules #>> array['competitions', 'teams', 'team_multipliers', match_stats.team_number::text]
            ~ '^[0-9]+(\.[0-9]+)?$'
            then (rules #>> array['competitions', 'teams', 'team_multipliers', match_stats.team_number::text])::numeric
          else 0
        end,
        0
      )
    )) as points,
    jsonb_build_object(
      'points',
      floor(sum(
        (
          public.community_points_json_number(configured.team_rules, 'matches_played')
          + coalesce(match_stats.games_won, 0) * public.community_points_json_number(configured.team_rules, 'games_won')
          + case when match_stats.result = 'Won'
            then public.community_points_json_number(configured.team_rules, 'matches_won')
            else 0
          end
        ) * coalesce(
          case
            when rules #>> array['competitions', 'teams', 'team_multipliers', match_stats.team_number::text]
              ~ '^[0-9]+(\.[0-9]+)?$'
              then (rules #>> array['competitions', 'teams', 'team_multipliers', match_stats.team_number::text])::numeric
            else 0
          end,
          0
        )
      ))
    )
  from public.team_player_match_stats as match_stats
  join public.team_match_stats as player
    on player.competition_id = match_stats.competition_id
    and player.season = match_stats.season
    and player.source_player_id = match_stats.source_player_id
  cross join lateral (
    select rules #> array['competitions', 'teams'] as team_rules
  ) as configured
  group by
    player.competition_id,
    player.season,
    player.player_key,
    player.player_name;

  create temporary table rebuilt_player_summaries
  on commit drop
  as
  with totals as (
    select player_key, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key
  ),
  levels as (
    select
      totals.player_key,
      totals.total_points,
      (
        select 1 + count(*)
          from generate_series(1, 1000) as level_number(level)
          where level_number.level * 100
            + 5 * level_number.level * (level_number.level - 1)
            <= floor(totals.total_points)
      )::integer as level
    from totals
  )
  select
    player_key,
    greatest(level, 1) as level,
    total_points,
    rank() over (order by total_points desc)::integer as rank
  from levels;

  delete from public.player_summaries
  where player_key is not null;
  insert into public.player_summaries (player_key, level, total_points, rank)
  select player_key, level, total_points, rank
  from pg_temp.rebuilt_player_summaries;
  get diagnostics updated_players = row_count;

  with old_summaries as (
    select *
    from jsonb_to_recordset(previous_summaries) as old(
      player_key text,
      level integer,
      total_points numeric,
      rank integer
    )
  ),
  current_summaries as (
    select player_key, level, total_points, rank
    from public.player_summaries
  ),
  old_competitions as (
    select *
    from jsonb_to_recordset(previous_competition_totals) as old(
      player_key text,
      competition text,
      total_points numeric
    )
  ),
  current_competitions as (
    select player_key, competition, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key, competition
  ),
  changes as (
    select
      coalesce(old.player_key, current.player_key) as player_key,
      coalesce(old.competition, current.competition) as competition,
      coalesce(old.total_points, 0) as previous_points,
      coalesce(current.total_points, 0) as new_points
    from old_competitions as old
    full join current_competitions as current
      on current.player_key = old.player_key
      and current.competition = old.competition
    where old.total_points is distinct from current.total_points
  ),
  events as (
    select
      player_key,
      jsonb_agg(
        jsonb_build_object(
          'competition', competition,
          'previous_points', previous_points,
          'new_points', new_points,
          'points_gained', new_points - previous_points
        )
        order by competition
      ) as changed_competitions
    from changes
    group by player_key
  )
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
    new_level,
    changed_competitions
  )
  select
    coalesce(old.player_key, current.player_key),
    'stats_update',
    coalesce(old.rank, 0),
    coalesce(current.rank, 0),
    coalesce(old.total_points, 0),
    coalesce(current.total_points, 0),
    coalesce(current.total_points, 0) - coalesce(old.total_points, 0),
    old.rank,
    current.rank,
    old.level,
    current.level,
    coalesce(events.changed_competitions, '[]'::jsonb)
  from old_summaries as old
  full join current_summaries as current
    on current.player_key = old.player_key
  left join events
    on events.player_key = coalesce(old.player_key, current.player_key)
  where coalesce(current.total_points, 0) is distinct from coalesce(old.total_points, 0)
    or current.rank is distinct from old.rank
    or current.level is distinct from old.level
    or events.player_key is not null;

  return updated_players;
end;
$$;

create or replace function public.admin_recalculate_community_points()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  configured_rules jsonb;
  old_summaries jsonb;
  old_competition_totals jsonb;
  updated_players integer;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;
  select rules into configured_rules
  from public.community_points_rules
  where singleton = true;
  if configured_rules is null then
    raise exception 'Community Points rules have not been loaded';
  end if;

  select coalesce(jsonb_agg(to_jsonb(summary)), '[]'::jsonb)
  into old_summaries
  from public.player_summaries as summary;
  select coalesce(jsonb_agg(to_jsonb(totals)), '[]'::jsonb)
  into old_competition_totals
  from (
    select player_key, competition, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key, competition
  ) as totals;
  updated_players := public.community_points_rebuild(
    configured_rules,
    old_summaries,
    old_competition_totals
  );
  return updated_players;
end;
$$;

create or replace function public.admin_import_community_points(
  stat_rows jsonb,
  rules_payload jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  old_summaries jsonb;
  old_competition_totals jsonb;
  result_count integer;
  player_count integer;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;
  if jsonb_typeof(stat_rows) is distinct from 'array'
    or jsonb_array_length(stat_rows) < 1
    or jsonb_array_length(stat_rows) > 50000 then
    raise exception 'Competition data must contain between 1 and 50000 results';
  end if;
  if jsonb_typeof(rules_payload) is distinct from 'object'
    or rules_payload ->> 'rounding' is distinct from 'floor'
    or jsonb_typeof(rules_payload -> 'competitions') is distinct from 'object' then
    raise exception 'Community Points rules are invalid';
  end if;
  if exists (
    select 1
    from unnest(array[
      'peteroberts',
      'juniorclubnight',
      'sltc',
      'teams',
      'racketballclubnight',
      'boxleagues',
      'generationcup'
    ]) as required(competition)
    where jsonb_typeof(rules_payload #> array['competitions', required.competition]) is distinct from 'object'
  ) then
    raise exception 'Community Points rules are incomplete';
  end if;

  select coalesce(jsonb_agg(to_jsonb(summary)), '[]'::jsonb)
  into old_summaries
  from public.player_summaries as summary;
  select coalesce(jsonb_agg(to_jsonb(totals)), '[]'::jsonb)
  into old_competition_totals
  from (
    select player_key, competition, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key, competition
  ) as totals;

  insert into public.community_points_rules (singleton, rules, updated_at)
  values (true, rules_payload, now())
  on conflict (singleton) do update
    set rules = excluded.rules,
        updated_at = excluded.updated_at;

  delete from public.competition_stats
  where competition not in ('teams', 'ladies_teams', 'racketball_teams');

  insert into public.competition_stats (
    player_key,
    player_name,
    competition,
    season,
    points,
    details
  )
  select
    imported.player_key,
    imported.player_name,
    imported.competition,
    imported.season,
    public.community_points_for_result(
      imported.competition,
      coalesce(imported.details, '{}'::jsonb),
      rules_payload
    ),
    coalesce(imported.details, '{}'::jsonb)
  from jsonb_to_recordset(stat_rows) as imported(
    player_key text,
    player_name text,
    competition text,
    season text,
    details jsonb
  );
  get diagnostics result_count = row_count;

  perform public.community_points_rebuild(
    rules_payload,
    old_summaries,
    old_competition_totals
  );
  select count(*) into player_count from public.player_summaries;
  return jsonb_build_object(
    'result_count', result_count,
    'player_count', player_count
  );
end;
$$;

revoke all on function public.community_points_get_rules()
  from public, anon;
grant execute on function public.community_points_get_rules()
  to authenticated;
revoke all on function public.community_points_json_number(jsonb, text)
  from public, anon, authenticated;
revoke all on function public.community_points_place_bonus(jsonb, text, integer)
  from public, anon, authenticated;
revoke all on function public.community_points_for_result(text, jsonb, jsonb)
  from public, anon, authenticated;
revoke all on function public.community_points_rebuild(jsonb, jsonb, jsonb)
  from public, anon, authenticated;
revoke all on function public.admin_recalculate_community_points()
  from public, anon, authenticated;
grant execute on function public.admin_recalculate_community_points()
  to authenticated;
revoke all on function public.admin_import_community_points(jsonb, jsonb)
  from public, anon, authenticated;
grant execute on function public.admin_import_community_points(jsonb, jsonb)
  to authenticated;

-- ===== 036_fix_community_points_summary_refresh.sql =====
-- Keep summary replacement compatible with databases that reject unqualified DELETEs.

create or replace function public.community_points_rebuild(
  rules jsonb,
  previous_summaries jsonb,
  previous_competition_totals jsonb
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  updated_players integer;
begin
  delete from public.competition_stats
  where competition in ('teams', 'ladies_teams', 'racketball_teams');

  insert into public.competition_stats (
    player_key,
    player_name,
    competition,
    season,
    points,
    details
  )
  select
    player.player_key,
    player.player_name,
    case player.competition_id
      when 'main' then 'teams'
      when 'ladies' then 'ladies_teams'
      else 'racketball_teams'
    end,
    player.season,
    floor(sum(
      (
        public.community_points_json_number(configured.team_rules, 'matches_played')
        + coalesce(match_stats.games_won, 0) * public.community_points_json_number(configured.team_rules, 'games_won')
        + case when match_stats.result = 'Won'
          then public.community_points_json_number(configured.team_rules, 'matches_won')
          else 0
        end
      ) * coalesce(
        case
          when rules #>> array['competitions', 'teams', 'team_multipliers', match_stats.team_number::text]
            ~ '^[0-9]+(\.[0-9]+)?$'
            then (rules #>> array['competitions', 'teams', 'team_multipliers', match_stats.team_number::text])::numeric
          else 0
        end,
        0
      )
    )) as points,
    jsonb_build_object(
      'points',
      floor(sum(
        (
          public.community_points_json_number(configured.team_rules, 'matches_played')
          + coalesce(match_stats.games_won, 0) * public.community_points_json_number(configured.team_rules, 'games_won')
          + case when match_stats.result = 'Won'
            then public.community_points_json_number(configured.team_rules, 'matches_won')
            else 0
          end
        ) * coalesce(
          case
            when rules #>> array['competitions', 'teams', 'team_multipliers', match_stats.team_number::text]
              ~ '^[0-9]+(\.[0-9]+)?$'
              then (rules #>> array['competitions', 'teams', 'team_multipliers', match_stats.team_number::text])::numeric
            else 0
          end,
          0
        )
      ))
    )
  from public.team_player_match_stats as match_stats
  join public.team_match_stats as player
    on player.competition_id = match_stats.competition_id
    and player.season = match_stats.season
    and player.source_player_id = match_stats.source_player_id
  cross join lateral (
    select rules #> array['competitions', 'teams'] as team_rules
  ) as configured
  group by
    player.competition_id,
    player.season,
    player.player_key,
    player.player_name;

  create temporary table rebuilt_player_summaries
  on commit drop
  as
  with totals as (
    select player_key, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key
  ),
  levels as (
    select
      totals.player_key,
      totals.total_points,
      (
        select 1 + count(*)
          from generate_series(1, 1000) as level_number(level)
          where level_number.level * 100
            + 5 * level_number.level * (level_number.level - 1)
            <= floor(totals.total_points)
      )::integer as level
    from totals
  )
  select
    player_key,
    greatest(level, 1) as level,
    total_points,
    rank() over (order by total_points desc)::integer as rank
  from levels;

  delete from public.player_summaries
  where player_key is not null;
  insert into public.player_summaries (player_key, level, total_points, rank)
  select player_key, level, total_points, rank
  from pg_temp.rebuilt_player_summaries;
  get diagnostics updated_players = row_count;

  with old_summaries as (
    select *
    from jsonb_to_recordset(previous_summaries) as old(
      player_key text,
      level integer,
      total_points numeric,
      rank integer
    )
  ),
  current_summaries as (
    select player_key, level, total_points, rank
    from public.player_summaries
  ),
  old_competitions as (
    select *
    from jsonb_to_recordset(previous_competition_totals) as old(
      player_key text,
      competition text,
      total_points numeric
    )
  ),
  current_competitions as (
    select player_key, competition, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key, competition
  ),
  changes as (
    select
      coalesce(old.player_key, current.player_key) as player_key,
      coalesce(old.competition, current.competition) as competition,
      coalesce(old.total_points, 0) as previous_points,
      coalesce(current.total_points, 0) as new_points
    from old_competitions as old
    full join current_competitions as current
      on current.player_key = old.player_key
      and current.competition = old.competition
    where old.total_points is distinct from current.total_points
  ),
  events as (
    select
      player_key,
      jsonb_agg(
        jsonb_build_object(
          'competition', competition,
          'previous_points', previous_points,
          'new_points', new_points,
          'points_gained', new_points - previous_points
        )
        order by competition
      ) as changed_competitions
    from changes
    group by player_key
  )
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
    new_level,
    changed_competitions
  )
  select
    coalesce(old.player_key, current.player_key),
    'stats_update',
    coalesce(old.rank, 0),
    coalesce(current.rank, 0),
    coalesce(old.total_points, 0),
    coalesce(current.total_points, 0),
    coalesce(current.total_points, 0) - coalesce(old.total_points, 0),
    old.rank,
    current.rank,
    old.level,
    current.level,
    coalesce(events.changed_competitions, '[]'::jsonb)
  from old_summaries as old
  full join current_summaries as current
    on current.player_key = old.player_key
  left join events
    on events.player_key = coalesce(old.player_key, current.player_key)
  where coalesce(current.total_points, 0) is distinct from coalesce(old.total_points, 0)
    or current.rank is distinct from old.rank
    or current.level is distinct from old.level
    or events.player_key is not null;

  return updated_players;
end;
$$;

-- ===== 037_admin_player_profile_merges.sql =====
-- Preserve alternate competition names while routing their results to one player.

create table public.community_player_aliases (
  alias_player_key text primary key check (alias_player_key <> ''),
  canonical_player_key text not null check (canonical_player_key <> ''),
  canonical_player_name text not null check (btrim(canonical_player_name) <> ''),
  merged_by uuid not null references auth.users (id),
  merged_at timestamptz not null default now(),
  check (alias_player_key <> canonical_player_key)
);

alter table public.community_player_aliases enable row level security;
revoke all on public.community_player_aliases from public, anon, authenticated;

create or replace function public.community_canonicalize_player_result()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  alias_record record;
begin
  select alias.canonical_player_key, alias.canonical_player_name
  into alias_record
  from public.community_player_aliases as alias
  where alias.alias_player_key = new.player_key;

  if found then
    new.player_key := alias_record.canonical_player_key;
    new.player_name := alias_record.canonical_player_name;
  end if;
  return new;
end;
$$;

create trigger community_player_alias_competition_stats
before insert or update
on public.competition_stats
for each row execute function public.community_canonicalize_player_result();

create trigger community_player_alias_team_match_stats
before insert or update
on public.team_match_stats
for each row execute function public.community_canonicalize_player_result();

create or replace function public.admin_list_player_merge_candidates()
returns table (player_key text, player_name text)
language sql
stable
security definer
set search_path = ''
as $$
  select candidates.player_key, min(candidates.player_name) as player_name
  from (
    select stats.player_key, stats.player_name
    from public.competition_stats as stats
    union all
    select stats.player_key, stats.player_name
    from public.team_match_stats as stats
  ) as candidates
  where public.is_member_admin()
  group by candidates.player_key
  order by min(candidates.player_name), candidates.player_key;
$$;

create or replace function public.admin_merge_player_profiles(
  source_player_key text,
  keep_player_key text
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  source_canonical text;
  keep_canonical text;
  keep_name text;
  configured_rules jsonb;
  old_summaries jsonb;
  old_competition_totals jsonb;
  linked_account_count integer;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;
  if nullif(btrim(source_player_key), '') is null
    or nullif(btrim(keep_player_key), '') is null then
    raise exception 'Choose both player profiles before merging';
  end if;

  select alias.canonical_player_key
  into source_canonical
  from public.community_player_aliases as alias
  where alias.alias_player_key = source_player_key;
  source_canonical := coalesce(source_canonical, source_player_key);

  select alias.canonical_player_key
  into keep_canonical
  from public.community_player_aliases as alias
  where alias.alias_player_key = keep_player_key;
  keep_canonical := coalesce(keep_canonical, keep_player_key);

  if source_canonical = keep_canonical then
    raise exception 'These names already belong to the same player profile';
  end if;

  if not exists (
    select 1
    from public.competition_stats as stats
    where stats.player_key = keep_canonical
  ) and not exists (
    select 1
    from public.team_match_stats as stats
    where stats.player_key = keep_canonical
  ) then
    raise exception 'The profile to keep has no competition results';
  end if;
  if not exists (
    select 1
    from public.competition_stats as stats
    where stats.player_key = source_canonical
  ) and not exists (
    select 1
    from public.team_match_stats as stats
    where stats.player_key = source_canonical
  ) then
    raise exception 'The profile to merge has no competition results';
  end if;

  select min(names.player_name)
  into keep_name
  from (
    select stats.player_name
    from public.competition_stats as stats
    where stats.player_key = keep_canonical
    union all
    select stats.player_name
    from public.team_match_stats as stats
    where stats.player_key = keep_canonical
  ) as names;

  select count(*)
  into linked_account_count
  from public.member_profiles as profile
  where profile.player_key = keep_canonical
    or profile.player_key in (
      select alias.alias_player_key
      from public.community_player_aliases as alias
      where alias.canonical_player_key = keep_canonical
    )
    or profile.player_key = source_canonical
    or profile.player_key in (
      select alias.alias_player_key
      from public.community_player_aliases as alias
      where alias.canonical_player_key = source_canonical
    );
  if linked_account_count > 1 then
    raise exception 'Both profiles are linked to member accounts. Unlink one account from its player profile before merging.';
  end if;

  select rules
  into configured_rules
  from public.community_points_rules
  where singleton = true;
  if configured_rules is null then
    raise exception 'Community Points rules have not been loaded';
  end if;

  select coalesce(jsonb_agg(to_jsonb(summary)), '[]'::jsonb)
  into old_summaries
  from public.player_summaries as summary;
  select coalesce(jsonb_agg(to_jsonb(totals)), '[]'::jsonb)
  into old_competition_totals
  from (
    select player_key, competition, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key, competition
  ) as totals;

  update public.competition_stats as stats
  set player_key = keep_canonical,
      player_name = keep_name
  where stats.player_key = source_canonical
    or stats.player_key in (
      select alias.alias_player_key
      from public.community_player_aliases as alias
      where alias.canonical_player_key = source_canonical
    );
  update public.team_match_stats as stats
  set player_key = keep_canonical,
      player_name = keep_name
  where stats.player_key = source_canonical
    or stats.player_key in (
      select alias.alias_player_key
      from public.community_player_aliases as alias
      where alias.canonical_player_key = source_canonical
    );
  update public.stats_activity as activity
  set player_key = keep_canonical
  where activity.player_key = source_canonical
    or activity.player_key in (
      select alias.alias_player_key
      from public.community_player_aliases as alias
      where alias.canonical_player_key = source_canonical
    );
  update public.member_profiles as profile
  set player_key = keep_canonical
  where profile.player_key = source_canonical
    or profile.player_key in (
      select alias.alias_player_key
      from public.community_player_aliases as alias
      where alias.canonical_player_key = source_canonical
    );

  update public.community_player_aliases as alias
  set canonical_player_key = keep_canonical,
      canonical_player_name = keep_name
  where alias.canonical_player_key = source_canonical;
  insert into public.community_player_aliases (
    alias_player_key,
    canonical_player_key,
    canonical_player_name,
    merged_by
  )
  values (
    source_canonical,
    keep_canonical,
    keep_name,
    (select auth.uid())
  )
  on conflict (alias_player_key) do update
    set canonical_player_key = excluded.canonical_player_key,
        canonical_player_name = excluded.canonical_player_name,
        merged_by = excluded.merged_by,
        merged_at = now();

  perform public.community_points_rebuild(
    configured_rules,
    old_summaries,
    old_competition_totals
  );
  return keep_canonical;
end;
$$;

create or replace view public.member_team_stats
with (security_invoker = false)
as
select
  stats.season,
  case
    when bool_and(coalesce(member.share_competition_stats, true))
      then min(stats.player_name)
    else 'Anonymous player'
  end as player_name,
  case
    when bool_and(coalesce(member.share_competition_stats, true))
      then stats.player_key
    else null
  end as player_key,
  sum(stats.matches_played)::integer as matches_played,
  sum(stats.matches_won)::integer as matches_won,
  sum(stats.games_won)::integer as games_won,
  min(stats.highest_team)::integer as highest_team,
  max(stats.refreshed_at) as refreshed_at,
  stats.competition_id
from public.team_match_stats as stats
left join public.member_profiles as member
  on member.player_key = stats.player_key
group by stats.season, stats.player_key, stats.competition_id;

revoke all on function public.community_canonicalize_player_result()
  from public, anon, authenticated;
revoke all on function public.admin_list_player_merge_candidates()
  from public, anon;
grant execute on function public.admin_list_player_merge_candidates()
  to authenticated;
revoke all on function public.admin_merge_player_profiles(text, text)
  from public, anon, authenticated;
grant execute on function public.admin_merge_player_profiles(text, text)
  to authenticated;

-- ===== 038_player_merge_management.sql =====
-- Add profile resolution, exclusions, merge history, undo, and member name choice.

alter table public.community_player_aliases
  add column alias_player_name text;

update public.community_player_aliases
set alias_player_name = initcap(
  replace(replace(alias_player_key, '-', ' '), '_', ' ')
)
where alias_player_name is null;

alter table public.community_player_aliases
  alter column alias_player_name set not null;

alter table public.competition_stats
  add column source_player_key text,
  add column source_player_name text;
alter table public.team_match_stats
  add column source_player_key text,
  add column source_player_name text;
alter table public.stats_activity
  add column source_player_key text;

update public.stats_activity
set source_player_key = player_key
where source_player_key is null;

create or replace function public.community_preserve_activity_player_key()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    new.source_player_key := coalesce(new.source_player_key, new.player_key);
  elsif new.source_player_key is null
    and new.player_key is distinct from old.player_key then
    new.source_player_key := old.player_key;
  end if;
  return new;
end;
$$;

create trigger community_preserve_activity_player_key
before insert or update on public.stats_activity
for each row execute function public.community_preserve_activity_player_key();

create or replace function public.community_fill_alias_player_name()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.alias_player_name := coalesce(
    nullif(btrim(new.alias_player_name), ''),
    new.alias_player_key
  );
  return new;
end;
$$;

create trigger community_fill_alias_player_name
before insert on public.community_player_aliases
for each row execute function public.community_fill_alias_player_name();
create table public.community_player_merge_exclusions (
  first_player_key text not null,
  second_player_key text not null,
  excluded_by uuid not null references auth.users (id),
  excluded_at timestamptz not null default now(),
  primary key (first_player_key, second_player_key),
  check (first_player_key < second_player_key)
);

create table public.community_player_merge_history (
  merge_id uuid primary key default gen_random_uuid(),
  source_player_key text not null,
  keep_player_key text not null,
  source_player_keys text[] not null,
  merged_player_name text not null,
  source_competition_rows jsonb not null,
  source_team_rows jsonb not null,
  source_activity_rows jsonb not null,
  source_member_rows jsonb not null,
  source_shout_rows jsonb not null,
  source_friend_rows jsonb not null,
  source_alias_rows jsonb not null,
  merged_by uuid not null references auth.users (id),
  merged_at timestamptz not null default now(),
  undone_at timestamptz,
  undone_by uuid references auth.users (id)
);

alter table public.community_player_merge_exclusions enable row level security;
alter table public.community_player_merge_history enable row level security;
revoke all on public.community_player_merge_exclusions from public, anon, authenticated;
revoke all on public.community_player_merge_history from public, anon, authenticated;

create or replace function public.community_canonicalize_player_result()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  alias_record record;
begin
  if tg_op = 'UPDATE' then
    if new.source_player_key is null and new.player_key is distinct from old.player_key then
      new.source_player_key := old.player_key;
      new.source_player_name := old.player_name;
    end if;
  elsif new.source_player_key is null then
    new.source_player_key := new.player_key;
    new.source_player_name := new.player_name;
  end if;

  select alias.canonical_player_key, alias.canonical_player_name
  into alias_record
  from public.community_player_aliases as alias
  where alias.alias_player_key = new.player_key;

  if found then
    new.player_key := alias_record.canonical_player_key;
    new.player_name := alias_record.canonical_player_name;
  end if;
  return new;
end;
$$;

alter function public.community_player_profile(text, boolean)
  rename to community_player_profile_before_alias_resolution;
alter function public.community_player_activity(text, boolean)
  rename to community_player_activity_before_alias_resolution;

create or replace function public.community_resolve_player_key(target_key text)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (
      select alias.canonical_player_key
      from public.community_player_aliases as alias
      where alias.alias_player_key = target_key
    ),
    target_key
  );
$$;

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
language sql
security definer
set search_path = ''
as $$
  select profile.*
  from public.community_player_profile_before_alias_resolution(
    public.community_resolve_player_key(target_player_key),
    include_all_shouts
  ) as profile;
$$;

create function public.community_player_activity(
  target_player_key text,
  include_all_history boolean default false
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
  changed_competitions jsonb,
  created_at timestamptz
)
language sql
security definer
set search_path = ''
as $$
  select activity.*
  from public.community_player_activity_before_alias_resolution(
    public.community_resolve_player_key(target_player_key),
    include_all_history
  ) as activity;
$$;

create or replace function public.admin_list_player_merge_candidates()
returns table (player_key text, player_name text)
language sql
stable
security definer
set search_path = ''
as $$
  select candidates.player_key, min(candidates.player_name) as player_name
  from (
    select stats.player_key, stats.player_name
    from public.competition_stats as stats
    union all
    select stats.player_key, stats.player_name
    from public.team_match_stats as stats
  ) as candidates
  where public.is_member_admin()
  group by candidates.player_key
  order by min(candidates.player_name), candidates.player_key;
$$;

create function public.admin_list_player_merge_exclusions()
returns table (first_player_key text, second_player_key text)
language sql
stable
security definer
set search_path = ''
as $$
  select distinct
    least(
      public.community_resolve_player_key(exclusion.first_player_key),
      public.community_resolve_player_key(exclusion.second_player_key)
    ),
    greatest(
      public.community_resolve_player_key(exclusion.first_player_key),
      public.community_resolve_player_key(exclusion.second_player_key)
    )
  from public.community_player_merge_exclusions as exclusion
  where public.is_member_admin()
    and public.community_resolve_player_key(exclusion.first_player_key)
      <> public.community_resolve_player_key(exclusion.second_player_key)
  order by 1, 2;
$$;

alter function public.admin_merge_player_profiles(text, text)
  rename to admin_merge_player_profiles_without_history;
revoke all on function public.admin_merge_player_profiles_without_history(text, text)
  from public, anon, authenticated;

create function public.admin_merge_player_profiles(
  source_player_key text,
  keep_player_key text
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  source_canonical text;
  keep_canonical text;
  source_keys text[];
  source_competition_rows jsonb;
  source_team_rows jsonb;
  source_activity_rows jsonb;
  source_member_rows jsonb;
  source_shout_rows jsonb;
  source_friend_rows jsonb;
  source_alias_rows jsonb;
  merged_name text;
  merge_result text;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;

  source_canonical := public.community_resolve_player_key(source_player_key);
  keep_canonical := public.community_resolve_player_key(keep_player_key);
  if source_canonical = keep_canonical then
    raise exception 'These names already belong to the same player profile';
  end if;

  select array_agg(keys.player_key order by keys.player_key)
  into source_keys
  from (
    select source_canonical as player_key
    union
    select alias.alias_player_key
    from public.community_player_aliases as alias
    where alias.canonical_player_key = source_canonical
  ) as keys;

  select min(names.player_name)
  into merged_name
  from (
    select stats.player_name
    from public.competition_stats as stats
    where stats.player_key = keep_canonical
    union all
    select stats.player_name
    from public.team_match_stats as stats
    where stats.player_key = keep_canonical
  ) as names;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', stats.id,
    'player_key', stats.player_key,
    'player_name', stats.player_name,
    'source_player_key', stats.source_player_key,
    'source_player_name', stats.source_player_name
  )), '[]'::jsonb)
  into source_competition_rows
  from public.competition_stats as stats
  where stats.player_key = any(source_keys);

  select coalesce(jsonb_agg(jsonb_build_object(
    'season', stats.season,
    'competition_id', stats.competition_id,
    'source_player_id', stats.source_player_id,
    'player_key', stats.player_key,
    'player_name', stats.player_name,
    'source_player_key', stats.source_player_key,
    'source_player_name', stats.source_player_name
  )), '[]'::jsonb)
  into source_team_rows
  from public.team_match_stats as stats
  where stats.player_key = any(source_keys);

  select coalesce(jsonb_agg(jsonb_build_object(
    'activity_id', activity.activity_id,
    'player_key', activity.player_key,
    'source_player_key', activity.source_player_key
  )), '[]'::jsonb)
  into source_activity_rows
  from public.stats_activity as activity
  where activity.player_key = any(source_keys);

  select coalesce(jsonb_agg(jsonb_build_object(
    'user_id', profile.user_id,
    'player_key', profile.player_key
  )), '[]'::jsonb)
  into source_member_rows
  from public.member_profiles as profile
  where profile.player_key = any(source_keys);

  select coalesce(jsonb_agg(jsonb_build_object(
    'shout_id', shout.shout_id,
    'target_player_key', shout.target_player_key
  )), '[]'::jsonb)
  into source_shout_rows
  from public.community_profile_shouts as shout
  where shout.target_player_key = any(source_keys);

  select coalesce(jsonb_agg(jsonb_build_object(
    'user_id', friendship.user_id,
    'friend_user_id', friendship.friend_user_id,
    'friend_player_key', friendship.friend_player_key,
    'created_at', friendship.created_at
  )), '[]'::jsonb)
  into source_friend_rows
  from public.community_friends as friendship
  where friendship.friend_player_key = any(source_keys)
    or friendship.friend_player_key = keep_canonical;

  select coalesce(jsonb_agg(to_jsonb(alias)), '[]'::jsonb)
  into source_alias_rows
  from public.community_player_aliases as alias
  where alias.canonical_player_key in (source_canonical, keep_canonical);

  merge_result := public.admin_merge_player_profiles_without_history(
    source_canonical,
    keep_canonical
  );

  update public.community_player_aliases as alias
  set alias_player_name = coalesce(
    (
      select source.player_name
      from jsonb_to_recordset(source_competition_rows) as source(
        id bigint,
        player_key text,
        player_name text,
        source_player_key text,
        source_player_name text
      )
      where source.player_key = alias.alias_player_key
      limit 1
    ),
    (
      select source.player_name
      from jsonb_to_recordset(source_team_rows) as source(
        season text,
        competition_id text,
        source_player_id text,
        player_key text,
        player_name text,
        source_player_key text,
        source_player_name text
      )
      where source.player_key = alias.alias_player_key
      limit 1
    ),
    alias.alias_player_key
  )
  where alias.alias_player_key = any(source_keys);

  update public.community_profile_shouts
  set target_player_key = keep_canonical
  where target_player_key = any(source_keys);
  with duplicate_friends as (
    select
      friendship.ctid,
      row_number() over (
        partition by friendship.user_id
        order by
          (friendship.friend_player_key = keep_canonical) desc,
          friendship.created_at,
          friendship.friend_player_key
      ) as duplicate_number
    from public.community_friends as friendship
    where friendship.friend_player_key = any(source_keys)
      or friendship.friend_player_key = keep_canonical
  )
  delete from public.community_friends as friendship
  using duplicate_friends as duplicate
  where friendship.ctid = duplicate.ctid
    and duplicate.duplicate_number > 1;
  update public.community_friends
  set friend_player_key = keep_canonical
  where friend_player_key = any(source_keys);

  insert into public.community_player_merge_history (
    source_player_key,
    keep_player_key,
    source_player_keys,
    merged_player_name,
    source_competition_rows,
    source_team_rows,
    source_activity_rows,
    source_member_rows,
    source_shout_rows,
    source_friend_rows,
    source_alias_rows,
    merged_by
  )
  values (
    source_canonical,
    keep_canonical,
    source_keys,
    merged_name,
    source_competition_rows,
    source_team_rows,
    source_activity_rows,
    source_member_rows,
    source_shout_rows,
    source_friend_rows,
    source_alias_rows,
    (select auth.uid())
  );
  return merge_result;
end;
$$;

create or replace function public.admin_mark_player_names_not_same(
  first_player_key text,
  second_player_key text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  first_key text := public.community_resolve_player_key(first_player_key);
  second_key text := public.community_resolve_player_key(second_player_key);
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;
  if first_key = second_key then
    raise exception 'These names already belong to the same profile';
  end if;
  insert into public.community_player_merge_exclusions (
    first_player_key,
    second_player_key,
    excluded_by
  )
  values (
    least(first_key, second_key),
    greatest(first_key, second_key),
    (select auth.uid())
  )
  on conflict on constraint community_player_merge_exclusions_pkey do nothing;
end;
$$;

create or replace function public.admin_unmark_player_names_not_same(
  first_player_key text,
  second_player_key text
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
  delete from public.community_player_merge_exclusions as exclusion
  where least(
      public.community_resolve_player_key(
        exclusion.first_player_key
      ),
      public.community_resolve_player_key(
        exclusion.second_player_key
      )
    ) = least(
      public.community_resolve_player_key(first_player_key),
      public.community_resolve_player_key(second_player_key)
    )
    and greatest(
      public.community_resolve_player_key(
        exclusion.first_player_key
      ),
      public.community_resolve_player_key(
        exclusion.second_player_key
      )
    ) = greatest(
      public.community_resolve_player_key(first_player_key),
      public.community_resolve_player_key(second_player_key)
    );
end;
$$;

create or replace function public.admin_list_player_merge_candidates()
returns table (player_key text, player_name text)
language sql
stable
security definer
set search_path = ''
as $$
  select candidates.player_key, min(candidates.player_name) as player_name
  from (
    select stats.player_key, stats.player_name
    from public.competition_stats as stats
    union all
    select stats.player_key, stats.player_name
    from public.team_match_stats as stats
  ) as candidates
  where public.is_member_admin()
  group by candidates.player_key
  order by min(candidates.player_name), candidates.player_key;
$$;

create function public.admin_list_player_merge_history()
returns table (
  merge_id uuid,
  source_player_key text,
  keep_player_key text,
  merged_player_name text,
  merged_at timestamptz,
  undone_at timestamptz,
  can_unmerge boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    history.merge_id,
    history.source_player_key,
    history.keep_player_key,
    history.merged_player_name,
    history.merged_at,
    history.undone_at,
    not exists (
      select 1
      from public.community_player_merge_history as later
      where later.undone_at is null
        and later.merged_at > history.merged_at
        and (
          later.keep_player_key = history.keep_player_key
          or later.source_player_key = history.keep_player_key
          or later.source_player_keys && array[history.keep_player_key]
          or public.community_resolve_player_key(later.keep_player_key)
            = public.community_resolve_player_key(history.keep_player_key)
          or later.source_player_keys
            && array[public.community_resolve_player_key(history.keep_player_key)]
        )
    )
  from public.community_player_merge_history as history
  where public.is_member_admin()
  order by history.merged_at desc;
$$;

create function public.admin_unmerge_player_profiles(target_merge_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  history public.community_player_merge_history%rowtype;
  current_keep_key text;
  current_summaries jsonb;
  current_totals jsonb;
  configured_rules jsonb;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;
  select *
  into history
  from public.community_player_merge_history
  where merge_id = target_merge_id
    and undone_at is null
  for update;
  if not found then
    raise exception 'Active merge record not found';
  end if;
  current_keep_key := public.community_resolve_player_key(history.keep_player_key);
  if exists (
    select 1
    from public.community_player_merge_history as later
    where later.undone_at is null
      and later.merged_at > history.merged_at
      and (
        later.keep_player_key = history.keep_player_key
        or later.source_player_key = history.keep_player_key
        or later.source_player_keys && array[history.keep_player_key]
        or public.community_resolve_player_key(later.keep_player_key) = current_keep_key
        or later.source_player_keys && array[current_keep_key]
      )
  ) then
    raise exception 'Undo later merges involving this profile first';
  end if;
  if exists (
    select 1
    from public.member_profiles as profile
    where public.community_resolve_player_key(profile.player_key) = current_keep_key
      and profile.user_id not in (
        select source.user_id
        from jsonb_to_recordset(history.source_member_rows) as source(
          user_id uuid,
          player_key text
        )
      )
  ) then
    raise exception 'Another member account is now linked to the kept profile; unlink it before undoing this merge';
  end if;
  select rules into configured_rules
  from public.community_points_rules
  where singleton = true;
  if configured_rules is null then
    raise exception 'Community Points rules have not been loaded';
  end if;

  select coalesce(jsonb_agg(to_jsonb(summary)), '[]'::jsonb)
  into current_summaries
  from public.player_summaries as summary;
  select coalesce(jsonb_agg(to_jsonb(totals)), '[]'::jsonb)
  into current_totals
  from (
    select player_key, competition, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key, competition
  ) as totals;

  delete from public.community_player_aliases
  where alias_player_key = any(history.source_player_keys)
    or canonical_player_key = current_keep_key;

  update public.competition_stats as stats
  set player_key = stats.source_player_key,
      player_name = stats.source_player_name
  where stats.player_key = current_keep_key
    and stats.source_player_key = any(history.source_player_keys);
  update public.team_match_stats as stats
  set player_key = stats.source_player_key,
      player_name = stats.source_player_name
  where stats.player_key = current_keep_key
    and stats.source_player_key = any(history.source_player_keys);
  update public.stats_activity as activity
  set player_key = activity.source_player_key
  where activity.player_key = current_keep_key
    and activity.source_player_key = any(history.source_player_keys);

  update public.competition_stats as stats
  set player_key = source.player_key,
      player_name = source.player_name,
      source_player_key = source.source_player_key,
      source_player_name = source.source_player_name
  from jsonb_to_recordset(history.source_competition_rows) as source(
    id bigint,
    player_key text,
    player_name text,
    source_player_key text,
    source_player_name text
  )
  where stats.id = source.id;
  update public.team_match_stats as stats
  set player_key = source.player_key,
      player_name = source.player_name,
      source_player_key = source.source_player_key,
      source_player_name = source.source_player_name
  from jsonb_to_recordset(history.source_team_rows) as source(
    season text,
    competition_id text,
    source_player_id text,
    player_key text,
    player_name text,
    source_player_key text,
    source_player_name text
  )
  where stats.season = source.season
    and stats.competition_id = source.competition_id
    and stats.source_player_id = source.source_player_id;
  update public.stats_activity as activity
  set player_key = source.player_key,
      source_player_key = source.source_player_key
  from jsonb_to_recordset(history.source_activity_rows) as source(
    activity_id bigint,
    player_key text,
    source_player_key text
  )
  where activity.activity_id = source.activity_id;
  update public.member_profiles as profile
  set player_key = source.player_key
  from jsonb_to_recordset(history.source_member_rows) as source(
    user_id uuid,
    player_key text
  )
  where profile.user_id = source.user_id;
  update public.community_profile_shouts as shout
  set target_player_key = source.target_player_key
  from jsonb_to_recordset(history.source_shout_rows) as source(
    shout_id uuid,
    target_player_key text
  )
  where shout.shout_id = source.shout_id;
  delete from public.community_friends as friendship
  where friendship.friend_player_key = current_keep_key
    and friendship.created_at <= history.merged_at
    and friendship.user_id in (
      select source.user_id
      from jsonb_to_recordset(history.source_friend_rows) as source(
        user_id uuid,
        friend_user_id uuid,
        friend_player_key text,
        created_at timestamptz
      )
      where source.friend_player_key = any(history.source_player_keys)
    );
  insert into public.community_friends (
    user_id,
    friend_user_id,
    friend_player_key,
    created_at
  )
  select
    source.user_id,
    source.friend_user_id,
    source.friend_player_key,
    source.created_at
  from jsonb_to_recordset(history.source_friend_rows) as source(
    user_id uuid,
    friend_user_id uuid,
    friend_player_key text,
    created_at timestamptz
  )
  on conflict (user_id, friend_player_key) do nothing;

  insert into public.community_player_aliases (
    alias_player_key,
    canonical_player_key,
    canonical_player_name,
    alias_player_name,
    merged_by,
    merged_at
  )
  select
    source.alias_player_key,
    source.canonical_player_key,
    source.canonical_player_name,
    source.alias_player_name,
    source.merged_by,
    source.merged_at
  from jsonb_to_recordset(history.source_alias_rows) as source(
    alias_player_key text,
    canonical_player_key text,
    canonical_player_name text,
    alias_player_name text,
    merged_by uuid,
    merged_at timestamptz
  );

  update public.community_player_merge_history
  set undone_at = now(),
      undone_by = (select auth.uid())
  where merge_id = target_merge_id;
  perform public.community_points_rebuild(
    configured_rules,
    current_summaries,
    current_totals
  );
end;
$$;

create function public.community_list_player_profile_names()
returns table (
  player_key text,
  player_name text,
  is_preferred boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  linked_key text;
begin
  select profile.player_key
  into linked_key
  from public.member_profiles as profile
  where profile.user_id = (select auth.uid());
  if linked_key is null then
    return;
  end if;

  return query
  select linked_key, min(names.player_name), true
  from (
    select min(stats.player_name) as player_name
    from public.competition_stats as stats
    where stats.player_key = linked_key
    union
    select min(stats.player_name)
    from public.team_match_stats as stats
    where stats.player_key = linked_key
  ) as names
  group by linked_key
  having min(names.player_name) is not null
  union all
  select alias.alias_player_key, alias.alias_player_name, false
  from public.community_player_aliases as alias
  where alias.canonical_player_key = linked_key;
end;
$$;

create function public.community_set_preferred_player_name(target_key text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  user_key text;
  canonical_key text;
  new_name text;
  current_name text;
  rules jsonb;
  old_summaries jsonb;
  old_totals jsonb;
begin
  select profile.player_key
  into user_key
  from public.member_profiles as profile
  where profile.user_id = (select auth.uid());
  if user_key is null then
    raise exception 'A linked player profile is required';
  end if;
  canonical_key := public.community_resolve_player_key(user_key);
  if canonical_key <> user_key then
    update public.member_profiles
    set player_key = canonical_key
    where user_id = (select auth.uid());
  end if;
  if target_key <> canonical_key and not exists (
    select 1
    from public.community_player_aliases as alias
    where alias.alias_player_key = target_key
      and alias.canonical_player_key = canonical_key
  ) then
    raise exception 'That name is not part of your merged player profile';
  end if;
  if target_key = canonical_key then
    return canonical_key;
  end if;
  select alias.alias_player_name
  into new_name
  from public.community_player_aliases as alias
  where alias.alias_player_key = target_key;
  select min(names.player_name)
  into current_name
  from (
    select stats.player_name
    from public.competition_stats as stats
    where stats.player_key = canonical_key
    union all
    select stats.player_name
    from public.team_match_stats as stats
    where stats.player_key = canonical_key
  ) as names;

  select points.rules
  into rules
  from public.community_points_rules as points
  where points.singleton = true;
  if rules is null then
    raise exception 'Community Points rules have not been loaded';
  end if;
  select coalesce(jsonb_agg(to_jsonb(summary)), '[]'::jsonb)
  into old_summaries
  from public.player_summaries as summary;
  select coalesce(jsonb_agg(to_jsonb(totals)), '[]'::jsonb)
  into old_totals
  from (
    select player_key, competition, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key, competition
  ) as totals;

  delete from public.community_player_aliases
  where alias_player_key = target_key;
  update public.competition_stats
  set player_key = target_key, player_name = new_name
  where player_key = canonical_key;
  update public.team_match_stats
  set player_key = target_key, player_name = new_name
  where player_key = canonical_key;
  update public.stats_activity
  set player_key = target_key
  where player_key = canonical_key;
  update public.community_profile_shouts
  set target_player_key = target_key
  where target_player_key = canonical_key;
  update public.community_friends
  set friend_player_key = target_key
  where friend_player_key = canonical_key;
  update public.community_player_aliases
  set canonical_player_key = target_key,
      canonical_player_name = new_name
  where canonical_player_key = canonical_key;
  insert into public.community_player_aliases (
    alias_player_key,
    canonical_player_key,
    canonical_player_name,
    alias_player_name,
    merged_by
  )
  values (
    canonical_key,
    target_key,
    new_name,
    coalesce(current_name, canonical_key),
    (select auth.uid())
  );
  update public.member_profiles
  set player_key = target_key
  where user_id = (select auth.uid());
  perform public.community_points_rebuild(rules, old_summaries, old_totals);
  return target_key;
end;
$$;

revoke all on function public.community_resolve_player_key(text)
  from public, anon, authenticated;
revoke all on function public.community_preserve_activity_player_key()
  from public, anon, authenticated;
revoke all on function public.community_fill_alias_player_name()
  from public, anon, authenticated;
revoke all on function public.community_player_profile_before_alias_resolution(text, boolean)
  from public, anon, authenticated;
revoke all on function public.community_player_activity_before_alias_resolution(text, boolean)
  from public, anon, authenticated;
revoke all on function public.community_player_profile(text, boolean)
  from public, anon, authenticated;
revoke all on function public.community_player_activity(text, boolean)
  from public, anon, authenticated;
grant execute on function public.community_player_profile(text, boolean)
  to authenticated;
grant execute on function public.community_player_activity(text, boolean)
  to authenticated;
revoke all on function public.admin_list_player_merge_candidates()
  from public, anon;
grant execute on function public.admin_list_player_merge_candidates()
  to authenticated;
revoke all on function public.admin_list_player_merge_exclusions()
  from public, anon, authenticated;
grant execute on function public.admin_list_player_merge_exclusions()
  to authenticated;
revoke all on function public.admin_merge_player_profiles(text, text)
  from public, anon;
grant execute on function public.admin_merge_player_profiles(text, text)
  to authenticated;
revoke all on function public.admin_mark_player_names_not_same(text, text)
  from public, anon, authenticated;
grant execute on function public.admin_mark_player_names_not_same(text, text)
  to authenticated;
revoke all on function public.admin_unmark_player_names_not_same(text, text)
  from public, anon, authenticated;
grant execute on function public.admin_unmark_player_names_not_same(text, text)
  to authenticated;
revoke all on function public.admin_list_player_merge_history()
  from public, anon, authenticated;
grant execute on function public.admin_list_player_merge_history()
  to authenticated;
revoke all on function public.admin_unmerge_player_profiles(uuid)
  from public, anon, authenticated;
grant execute on function public.admin_unmerge_player_profiles(uuid)
  to authenticated;
revoke all on function public.community_list_player_profile_names()
  from public, anon, authenticated;
grant execute on function public.community_list_player_profile_names()
  to authenticated;
revoke all on function public.community_set_preferred_player_name(text)
  from public, anon, authenticated;
grant execute on function public.community_set_preferred_player_name(text)
  to authenticated;

-- ===== 039_fix_player_merge_exclusion.sql =====
-- Avoid ambiguity between exclusion columns and function parameters.

create or replace function public.admin_mark_player_names_not_same(
  first_player_key text,
  second_player_key text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  first_key text := public.community_resolve_player_key(first_player_key);
  second_key text := public.community_resolve_player_key(second_player_key);
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;
  if first_key = second_key then
    raise exception 'These names already belong to the same profile';
  end if;
  insert into public.community_player_merge_exclusions (
    first_player_key,
    second_player_key,
    excluded_by
  )
  values (
    least(first_key, second_key),
    greatest(first_key, second_key),
    (select auth.uid())
  )
  on conflict on constraint community_player_merge_exclusions_pkey do nothing;
end;
$$;

-- ===== 040_player_profile_friends_list.sql =====
-- Return any visible player's friends list for the interactive profile header panel.

create or replace function public.community_player_friends(
  target_player_key text
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_viewer_user_id uuid := (select auth.uid());
  v_resolved_key text;
  v_target_user_id uuid;
begin
  if v_viewer_user_id is null then
    raise exception 'Sign in is required to view player friends';
  end if;

  v_resolved_key := public.community_resolve_player_key(target_player_key);

  if not exists (
    select 1
    from public.competition_stats as stats
    where stats.player_key = v_resolved_key
  ) and not exists (
    select 1
    from public.team_match_stats as team
    where team.player_key = v_resolved_key
  ) then
    raise exception 'Player profile not found';
  end if;

  if exists (
    select 1
    from public.member_profiles as profile
    where profile.player_key = v_resolved_key
      and not profile.share_competition_stats
  ) then
    raise exception 'This player profile is not available';
  end if;

  select profile.user_id
  into v_target_user_id
  from public.member_profiles as profile
  where profile.player_key = v_resolved_key;

  if v_target_user_id is null then
    return '[]'::jsonb;
  end if;

  return coalesce(
    (
      with friend_rows as (
        select
          friendship.friend_user_id,
          public.community_resolve_player_key(
            coalesce(friendship.friend_player_key, profile.player_key)
          ) as resolved_friend_key,
          profile.user_id is null as is_unregistered,
          coalesce(profile.share_competition_stats, true) as share_competition_stats,
          profile.display_name
        from public.community_friends as friendship
        left join public.member_profiles as profile
          on profile.user_id = friendship.friend_user_id
        where friendship.user_id = v_target_user_id
      ),
      enriched as (
        select
          row_data.friend_user_id,
          row_data.resolved_friend_key,
          row_data.is_unregistered,
          row_data.share_competition_stats,
          coalesce(summary.level, 1)::integer as member_level,
          coalesce(summary.total_points, 0)::numeric as total_points,
          summary.rank as member_rank,
          case
            when row_data.is_unregistered or row_data.share_competition_stats then
              coalesce(
                (
                  select min(stats.player_name)
                  from public.competition_stats as stats
                  where stats.player_key = row_data.resolved_friend_key
                ),
                (
                  select min(team.player_name)
                  from public.team_match_stats as team
                  where team.player_key = row_data.resolved_friend_key
                ),
                row_data.display_name,
                'Community player'
              )
            else coalesce(row_data.display_name, 'Community member')
          end as friend_name,
          avatar.object_path as approved_avatar_path
        from friend_rows as row_data
        left join public.player_summaries as summary
          on summary.player_key = row_data.resolved_friend_key
        left join lateral (
          select community_avatar.object_path
          from public.community_avatars as community_avatar
          where community_avatar.user_id = row_data.friend_user_id
            and community_avatar.status = 'approved'
          order by community_avatar.reviewed_at desc nulls last
          limit 1
        ) as avatar on true
      )
      select jsonb_agg(
        jsonb_build_object(
          'player_key', case
            when friend.resolved_friend_key is not null
              and (friend.is_unregistered or friend.share_competition_stats)
              then friend.resolved_friend_key
            else null
          end,
          'profile_available',
            friend.resolved_friend_key is not null
              and (friend.is_unregistered or friend.share_competition_stats),
          'friend_name', friend.friend_name,
          'member_level', friend.member_level,
          'total_points', friend.total_points,
          'member_rank', friend.member_rank,
          'approved_avatar_path', friend.approved_avatar_path
        )
        order by lower(friend.friend_name), friend.resolved_friend_key
      )
      from enriched as friend
    ),
    '[]'::jsonb
  );
end;
$$;

revoke all on function public.community_player_friends(text)
  from public, anon, authenticated;
grant execute on function public.community_player_friends(text)
  to authenticated;

-- ===== 041_community_titles.sql =====
-- Titles are a separate award ledger. Their stored CP is projected into the
-- regular competition-points rebuild without mixing title awards into imports.

create table public.community_titles (
  title_id text primary key,
  rank integer not null check (rank >= 0),
  title text not null unique,
  community_points numeric not null check (community_points >= 0)
);

insert into public.community_titles (title_id, rank, title, community_points)
values
  ('admin', 1, 'Admin', 1000),
  ('moderator', 4, 'Moderator', 500),
  ('squash-chairman', 2, 'Squash Chairman', 750),
  ('committee-member', 3, 'Committee Member', 500),
  ('team-captain', 3, 'Team Captain', 500),
  ('first-team-player', 8, '1st Team Player', 250),
  ('second-team-player', 9, '2nd Team Player', 200),
  ('third-team-player', 10, '3rd Team Player', 150),
  ('fourth-team-player', 11, '4th Team Player', 100),
  ('fifth-team-player', 12, '5th Team Player', 75),
  ('sixth-team-player', 13, '6th Team Player', 50),
  ('ladies-team-player', 14, 'Ladies Team Player', 100),
  ('racketball-team-player', 15, 'Racketball Team Player', 100),
  ('beta-tester', 3, 'Beta Tester', 500),
  ('founder', 2, 'Founder', 750),
  ('box-league-1-winner', 4, 'Box League 1 Winner', 200),
  ('junior-handicap-winner', 3, 'Junior Handicap Winner', 300),
  ('wednesday-handicap-winner', 3, 'Wednesday Handicap Winner', 500),
  ('generation-cup-winner', 3, 'Generation Cup Winner', 250),
  ('club-champion-mens', 2, 'Club Champion - Mens', 1000),
  ('club-champion-ladies', 4, 'Club Champion - Ladies', 1000),
  ('club-champion-racketball', 4, 'Club Champion - Racketball', 1000),
  ('club-champion-juniors', 4, 'Club Champion - Juniors', 500),
  ('club-champion-doubles', 4, 'Club Champion - Doubles', 500),
  ('club-champion-vets', 4, 'Club Champion - Vets', 500),
  ('club-champion-racketball-doubles', 4, 'Club Champion - Racketball Doubles', 500),
  ('club-champion-racketball-vets', 4, 'Club Champion - Racketball Vets', 500),
  ('junior-handicap-runner-up', 6, 'Junior Handicap Runner Up', 150),
  ('generation-cup-runner-up', 6, 'Generation Cup Runner Up', 125),
  ('wednesday-handicap-runner-up', 6, 'Wednesday Handicap Runner Up', 250)
on conflict (title_id) do update
  set rank = excluded.rank,
      title = excluded.title,
      community_points = excluded.community_points;

create table public.community_title_awards (
  award_id bigint generated always as identity primary key,
  player_key text not null,
  title_id text not null references public.community_titles(title_id),
  awarded_points numeric not null check (awarded_points >= 0),
  awarded_by uuid references auth.users(id) on delete set null,
  award_reason text,
  created_at timestamptz not null default now(),
  unique (player_key, title_id)
);

create index community_title_awards_player_key_idx
  on public.community_title_awards (player_key);

alter table public.community_titles enable row level security;
alter table public.community_title_awards enable row level security;
revoke all on public.community_titles, public.community_title_awards
  from public, anon, authenticated;

alter table public.member_profiles
  add column selected_title_id text references public.community_titles(title_id);

create or replace function public.admin_import_community_points(
  stat_rows jsonb,
  rules_payload jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  old_summaries jsonb;
  old_competition_totals jsonb;
  result_count integer;
  player_count integer;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;
  if jsonb_typeof(stat_rows) is distinct from 'array'
    or jsonb_array_length(stat_rows) < 1
    or jsonb_array_length(stat_rows) > 50000 then
    raise exception 'Competition data must contain between 1 and 50000 results';
  end if;
  if jsonb_typeof(rules_payload) is distinct from 'object'
    or rules_payload ->> 'rounding' is distinct from 'floor'
    or jsonb_typeof(rules_payload -> 'competitions') is distinct from 'object' then
    raise exception 'Community Points rules are invalid';
  end if;
  if exists (
    select 1
    from unnest(array[
      'peteroberts',
      'juniorclubnight',
      'sltc',
      'teams',
      'racketballclubnight',
      'boxleagues',
      'generationcup'
    ]) as required(competition)
    where jsonb_typeof(rules_payload #> array['competitions', required.competition]) is distinct from 'object'
  ) then
    raise exception 'Community Points rules are incomplete';
  end if;

  select coalesce(jsonb_agg(to_jsonb(summary)), '[]'::jsonb)
  into old_summaries
  from public.player_summaries as summary;
  select coalesce(jsonb_agg(to_jsonb(totals)), '[]'::jsonb)
  into old_competition_totals
  from (
    select player_key, competition, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key, competition
  ) as totals;

  insert into public.community_points_rules (singleton, rules, updated_at)
  values (true, rules_payload, now())
  on conflict (singleton) do update
    set rules = excluded.rules,
        updated_at = excluded.updated_at;

  delete from public.competition_stats
  where competition not in ('teams', 'ladies_teams', 'racketball_teams')
    and not (
      competition = 'titles'
      and details ->> 'source' = 'community_title_award'
    );

  insert into public.competition_stats (
    player_key,
    player_name,
    competition,
    season,
    points,
    details
  )
  select
    imported.player_key,
    imported.player_name,
    imported.competition,
    imported.season,
    public.community_points_for_result(
      imported.competition,
      coalesce(imported.details, '{}'::jsonb),
      rules_payload
    ),
    coalesce(imported.details, '{}'::jsonb)
  from jsonb_to_recordset(stat_rows) as imported(
    player_key text,
    player_name text,
    competition text,
    season text,
    details jsonb
  );
  get diagnostics result_count = row_count;

  perform public.community_points_rebuild(
    rules_payload,
    old_summaries,
    old_competition_totals
  );
  select count(*) into player_count from public.player_summaries;
  return jsonb_build_object(
    'result_count', result_count,
    'player_count', player_count
  );
end;
$$;

create function public.admin_sync_community_rules(
  rules_payload jsonb,
  title_rows jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  old_summaries jsonb;
  old_competition_totals jsonb;
  player_count integer;
  title_count integer;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;
  if jsonb_typeof(rules_payload) is distinct from 'object'
    or rules_payload ->> 'rounding' is distinct from 'floor'
    or jsonb_typeof(rules_payload -> 'competitions') is distinct from 'object' then
    raise exception 'Community Points rules are invalid';
  end if;
  if exists (
    select 1
    from unnest(array[
      'peteroberts',
      'juniorclubnight',
      'sltc',
      'teams',
      'racketballclubnight',
      'boxleagues',
      'generationcup'
    ]) as required(competition)
    where jsonb_typeof(rules_payload #> array['competitions', required.competition]) is distinct from 'object'
  ) then
    raise exception 'Community Points rules are incomplete';
  end if;
  if jsonb_typeof(title_rows) is distinct from 'array' then
    raise exception 'The title catalogue must be supplied as an array';
  end if;
  if jsonb_array_length(title_rows) < 1
    or jsonb_array_length(title_rows) > 1000 then
    raise exception 'The title catalogue must contain between 1 and 1000 titles';
  end if;
  if exists (
    select 1
    from jsonb_to_recordset(title_rows) as title_row(
      title_id text,
      rank integer,
      title text,
      community_points numeric
    )
    where title_row.title_id is null
      or title_row.title is null
      or btrim(title_row.title) = ''
      or title_row.rank is null
      or title_row.rank < 0
      or title_row.community_points is null
      or title_row.community_points < 0
      or title_row.title_id <> btrim(
        regexp_replace(lower(btrim(title_row.title)), '[^a-z0-9]+', '-', 'g'),
        '-'
      )
  ) then
    raise exception 'The title catalogue contains an invalid title, ID, rank, or CP value';
  end if;
  if exists (
    select 1
    from jsonb_to_recordset(title_rows) as title_row(
      title_id text,
      rank integer,
      title text,
      community_points numeric
    )
    group by title_row.title_id
    having count(*) > 1
  ) or exists (
    select 1
    from jsonb_to_recordset(title_rows) as title_row(
      title_id text,
      rank integer,
      title text,
      community_points numeric
    )
    group by lower(btrim(title_row.title))
    having count(*) > 1
  ) then
    raise exception 'The title catalogue contains duplicate titles';
  end if;

  select coalesce(jsonb_agg(to_jsonb(summary)), '[]'::jsonb)
  into old_summaries
  from public.player_summaries as summary;
  select coalesce(jsonb_agg(to_jsonb(totals)), '[]'::jsonb)
  into old_competition_totals
  from (
    select player_key, competition, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key, competition
  ) as totals;

  insert into public.community_titles (title_id, rank, title, community_points)
  select
    title_row.title_id,
    title_row.rank,
    btrim(title_row.title),
    title_row.community_points
  from jsonb_to_recordset(title_rows) as title_row(
    title_id text,
    rank integer,
    title text,
    community_points numeric
  )
  on conflict (title_id) do update
    set rank = excluded.rank,
        title = excluded.title,
        community_points = excluded.community_points;

  insert into public.community_points_rules (singleton, rules, updated_at)
  values (true, rules_payload, now())
  on conflict (singleton) do update
    set rules = excluded.rules,
        updated_at = excluded.updated_at;

  update public.competition_stats as stats
  set points = public.community_points_for_result(
    stats.competition,
    coalesce(stats.details, '{}'::jsonb),
    rules_payload
  )
  where stats.competition in (
    'peteroberts',
    'juniorclubnight',
    'sltc',
    'racketballclubnight',
    'boxleagues',
    'generationcup'
  );

  perform public.community_points_rebuild(
    rules_payload,
    old_summaries,
    old_competition_totals
  );
  select count(*) into player_count from public.player_summaries;
  title_count := jsonb_array_length(title_rows);
  return jsonb_build_object(
    'player_count', player_count,
    'title_count', title_count
  );
end;
$$;

create or replace function public.community_my_titles()
returns table (
  title_id text,
  title text,
  rank integer,
  community_points numeric,
  awarded_at timestamptz,
  is_selected boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select distinct on (title.title_id)
    title.title_id,
    title.title,
    title.rank,
    award.awarded_points,
    award.created_at,
    profile.selected_title_id = title.title_id
  from public.member_profiles as profile
  join public.community_title_awards as award
    on public.community_resolve_player_key(award.player_key)
      = public.community_resolve_player_key(profile.player_key)
  join public.community_titles as title
    on title.title_id = award.title_id
  where profile.user_id = (select auth.uid())
    and profile.player_key is not null
  order by title.title_id, award.created_at, award.award_id;
$$;

create or replace function public.community_set_selected_title(
  target_title_id text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  linked_player_key text;
begin
  select profile.player_key
  into linked_player_key
  from public.member_profiles as profile
  where profile.user_id = (select auth.uid())
  for update;

  if linked_player_key is null then
    raise exception 'A linked player profile is required to select a title';
  end if;

  if target_title_id is not null and not exists (
    select 1
    from public.community_title_awards as award
    where award.title_id = target_title_id
      and public.community_resolve_player_key(award.player_key)
        = public.community_resolve_player_key(linked_player_key)
  ) then
    raise exception 'You have not unlocked that title';
  end if;

  update public.member_profiles
  set selected_title_id = target_title_id
  where user_id = (select auth.uid());
end;
$$;

create or replace function public.community_player_selected_title(
  target_player_key text
)
returns table (title text, rank integer)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  resolved_key text := public.community_resolve_player_key(target_player_key);
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required to view player titles';
  end if;

  if exists (
    select 1
    from public.member_profiles as profile
    where public.community_resolve_player_key(profile.player_key) = resolved_key
      and not profile.share_competition_stats
      and profile.user_id <> (select auth.uid())
  ) and not public.is_member_admin() then
    raise exception 'This player profile is not available';
  end if;

  return query
  select catalog.title, catalog.rank
  from public.member_profiles as profile
  join public.community_titles as catalog
    on catalog.title_id = profile.selected_title_id
  where public.community_resolve_player_key(profile.player_key) = resolved_key
    and exists (
      select 1
      from public.community_title_awards as award
      where award.title_id = catalog.title_id
        and public.community_resolve_player_key(award.player_key) = resolved_key
    )
  limit 1;
end;
$$;

create or replace function public.admin_list_community_titles()
returns table (
  title_id text,
  rank integer,
  title text,
  community_points numeric
)
language sql
stable
security definer
set search_path = ''
as $$
  select catalog.title_id, catalog.rank, catalog.title, catalog.community_points
  from public.community_titles as catalog
  where public.is_member_admin()
  order by catalog.rank, catalog.title;
$$;

create or replace function public.admin_list_player_keys()
returns table (player_key text, player_name text)
language sql
stable
security definer
set search_path = ''
as $$
  select candidates.player_key, min(candidates.player_name) as player_name
  from (
    select stats.player_key, stats.player_name
    from public.competition_stats as stats
    union all
    select stats.player_key, stats.player_name
    from public.team_match_stats as stats
  ) as candidates
  where public.is_member_admin()
  group by candidates.player_key
  order by min(candidates.player_name), candidates.player_key;
$$;

create or replace function public.admin_award_community_title(
  target_player_key text,
  target_title_id text,
  award_reason text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  canonical_player_key text;
  configured_rules jsonb;
  old_summaries jsonb;
  old_competition_totals jsonb;
  inserted_awards integer;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;

  canonical_player_key := public.community_resolve_player_key(target_player_key);
  if not exists (
    select 1
    from public.competition_stats as stats
    where stats.player_key = canonical_player_key
  ) and not exists (
    select 1
    from public.team_match_stats as stats
    where stats.player_key = canonical_player_key
  ) then
    raise exception 'Player profile not found';
  end if;

  if exists (
    select 1
    from public.community_title_awards as award
    where award.title_id = target_title_id
      and public.community_resolve_player_key(award.player_key) = canonical_player_key
  ) then
    raise exception 'This player has already unlocked that title';
  end if;

  select rules into configured_rules
  from public.community_points_rules
  where singleton = true;
  if configured_rules is null then
    raise exception 'Community Points rules have not been loaded';
  end if;

  select coalesce(jsonb_agg(to_jsonb(summary)), '[]'::jsonb)
  into old_summaries
  from public.player_summaries as summary;
  select coalesce(jsonb_agg(to_jsonb(totals)), '[]'::jsonb)
  into old_competition_totals
  from (
    select player_key, competition, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key, competition
  ) as totals;

  insert into public.community_title_awards (
    player_key,
    title_id,
    awarded_points,
    awarded_by,
    award_reason
  )
  select
    canonical_player_key,
    catalog.title_id,
    catalog.community_points,
    (select auth.uid()),
    nullif(trim(award_reason), '')
  from public.community_titles as catalog
  where catalog.title_id = target_title_id
  on conflict (player_key, title_id) do nothing;
  get diagnostics inserted_awards = row_count;

  if inserted_awards = 0 then
    if not exists (
      select 1
      from public.community_titles as catalog
      where catalog.title_id = target_title_id
    ) then
      raise exception 'Title not found';
    end if;
    raise exception 'This player has already unlocked that title';
  end if;

  insert into public.competition_stats (
    player_key,
    player_name,
    competition,
    season,
    points,
    details
  )
  select
    award.player_key,
    coalesce(
      (
        select min(stats.player_name)
        from public.competition_stats as stats
        where stats.player_key = award.player_key
          and stats.competition <> 'titles'
      ),
      (
        select min(stats.player_name)
        from public.team_match_stats as stats
        where stats.player_key = award.player_key
      ),
      award.player_key
    ),
    'titles',
    'Lifetime',
    award.awarded_points,
    jsonb_build_object(
      'source', 'community_title_award',
      'title_id', award.title_id,
      'award_id', award.award_id
    )
  from public.community_title_awards as award
  where award.player_key = canonical_player_key
    and award.title_id = target_title_id;

  perform public.community_points_rebuild(
    configured_rules,
    old_summaries,
    old_competition_totals
  );
end;
$$;

revoke all on function public.community_my_titles()
  from public, anon, authenticated;
revoke all on function public.community_set_selected_title(text)
  from public, anon, authenticated;
revoke all on function public.community_player_selected_title(text)
  from public, anon, authenticated;
revoke all on function public.admin_list_community_titles()
  from public, anon, authenticated;
revoke all on function public.admin_award_community_title(text, text, text)
  from public, anon, authenticated;
revoke all on function public.admin_sync_community_rules(jsonb, jsonb)
  from public, anon, authenticated;
grant execute on function public.community_my_titles()
  to authenticated;
grant execute on function public.community_set_selected_title(text)
  to authenticated;
grant execute on function public.community_player_selected_title(text)
  to authenticated;
grant execute on function public.admin_list_community_titles()
  to authenticated;
revoke all on function public.admin_list_player_keys()
  from public, anon;
grant execute on function public.admin_list_player_keys()
  to authenticated;
grant execute on function public.admin_award_community_title(text, text, text)
  to authenticated;
grant execute on function public.admin_sync_community_rules(jsonb, jsonb)
  to authenticated;

-- ===== 042_member_title_unlocks.sql =====
-- Tie title awards to member accounts and grant the default title on linking.

do $$
declare
  canonical_title_id text;
begin
  select title_id
  into canonical_title_id
  from public.community_titles
  where lower(btrim(title)) = lower('Community Member')
  order by (title = 'Community Member') desc, title_id
  limit 1;

  if canonical_title_id is null then
    insert into public.community_titles (title_id, rank, title, community_points)
    values ('community-member', 100, 'Community Member', 1)
    on conflict (title_id) do update
      set rank = excluded.rank,
          title = excluded.title,
          community_points = excluded.community_points;
  else
    update public.community_titles
    set rank = 100,
        title = 'Community Member',
        community_points = 1
    where title_id = canonical_title_id;
  end if;
end;
$$;

create or replace function public.admin_sync_community_rules(
  rules_payload jsonb,
  title_rows jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  old_summaries jsonb;
  old_competition_totals jsonb;
  mapped_title_rows jsonb;
  player_count integer;
  title_count integer;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;
  if jsonb_typeof(rules_payload) is distinct from 'object'
    or rules_payload ->> 'rounding' is distinct from 'floor'
    or jsonb_typeof(rules_payload -> 'competitions') is distinct from 'object' then
    raise exception 'Community Points rules are invalid';
  end if;
  if exists (
    select 1
    from unnest(array[
      'peteroberts',
      'juniorclubnight',
      'sltc',
      'teams',
      'racketballclubnight',
      'boxleagues',
      'generationcup'
    ]) as required(competition)
    where jsonb_typeof(rules_payload #> array['competitions', required.competition]) is distinct from 'object'
  ) then
    raise exception 'Community Points rules are incomplete';
  end if;
  if jsonb_typeof(title_rows) is distinct from 'array' then
    raise exception 'The title catalogue must be supplied as an array';
  end if;
  if jsonb_array_length(title_rows) < 1
    or jsonb_array_length(title_rows) > 1000 then
    raise exception 'The title catalogue must contain between 1 and 1000 titles';
  end if;
  if exists (
    select 1
    from jsonb_to_recordset(title_rows) as title_row(
      title_id text,
      rank integer,
      title text,
      community_points numeric
    )
    where title_row.title_id is null
      or title_row.title is null
      or btrim(title_row.title) = ''
      or title_row.rank is null
      or title_row.rank < 0
      or title_row.community_points is null
      or title_row.community_points < 0
      or title_row.title_id <> btrim(
        regexp_replace(lower(btrim(title_row.title)), '[^a-z0-9]+', '-', 'g'),
        '-'
      )
  ) then
    raise exception 'The title catalogue contains an invalid title, ID, rank, or CP value';
  end if;
  if exists (
    select 1
    from jsonb_to_recordset(title_rows) as title_row(
      title_id text,
      rank integer,
      title text,
      community_points numeric
    )
    group by title_row.title_id
    having count(*) > 1
  ) or exists (
    select 1
    from jsonb_to_recordset(title_rows) as title_row(
      title_id text,
      rank integer,
      title text,
      community_points numeric
    )
    group by lower(btrim(title_row.title))
    having count(*) > 1
  ) then
    raise exception 'The title catalogue contains duplicate titles';
  end if;

  select jsonb_agg(
    jsonb_build_object(
      'title_id', coalesce(existing.title_id, title_row.title_id),
      'rank', title_row.rank,
      'title', btrim(title_row.title),
      'community_points', title_row.community_points
    )
    order by title_row.title_id
  )
  into mapped_title_rows
  from jsonb_to_recordset(title_rows) as title_row(
    title_id text,
    rank integer,
    title text,
    community_points numeric
  )
  left join lateral (
    select catalog.title_id
    from public.community_titles as catalog
    where lower(btrim(catalog.title)) = lower(btrim(title_row.title))
    order by (catalog.title = btrim(title_row.title)) desc, catalog.title_id
    limit 1
  ) as existing on true;

  if exists (
    select 1
    from jsonb_to_recordset(mapped_title_rows) as title_row(
      title_id text,
      rank integer,
      title text,
      community_points numeric
    )
    group by title_row.title_id
    having count(*) > 1
  ) then
    raise exception 'Spreadsheet titles map to the same existing title ID; resolve the duplicate catalogue entry before syncing';
  end if;

  select coalesce(jsonb_agg(to_jsonb(summary)), '[]'::jsonb)
  into old_summaries
  from public.player_summaries as summary;
  select coalesce(jsonb_agg(to_jsonb(totals)), '[]'::jsonb)
  into old_competition_totals
  from (
    select player_key, competition, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key, competition
  ) as totals;

  insert into public.community_titles (title_id, rank, title, community_points)
  select
    title_row.title_id,
    title_row.rank,
    title_row.title,
    title_row.community_points
  from jsonb_to_recordset(mapped_title_rows) as title_row(
    title_id text,
    rank integer,
    title text,
    community_points numeric
  )
  on conflict (title_id) do update
    set rank = excluded.rank,
        title = excluded.title,
        community_points = excluded.community_points;

  insert into public.community_points_rules (singleton, rules, updated_at)
  values (true, rules_payload, now())
  on conflict (singleton) do update
    set rules = excluded.rules,
        updated_at = excluded.updated_at;

  update public.competition_stats as stats
  set points = public.community_points_for_result(
    stats.competition,
    coalesce(stats.details, '{}'::jsonb),
    rules_payload
  )
  where stats.competition in (
    'peteroberts',
    'juniorclubnight',
    'sltc',
    'racketballclubnight',
    'boxleagues',
    'generationcup'
  );

  perform public.community_points_rebuild(
    rules_payload,
    old_summaries,
    old_competition_totals
  );
  select count(*) into player_count from public.player_summaries;
  title_count := jsonb_array_length(mapped_title_rows);
  return jsonb_build_object(
    'player_count', player_count,
    'title_count', title_count
  );
end;
$$;

alter table public.community_title_awards
  add column if not exists user_id uuid
    references public.member_profiles(user_id) on delete set null;

with award_owners as (
  select
    award.award_id,
    profile.user_id,
    row_number() over (
      partition by profile.user_id, award.title_id
      order by award.created_at, award.award_id
    ) as ownership_order
  from public.community_title_awards as award
  join public.member_profiles as profile
    on public.community_resolve_player_key(profile.player_key)
      = public.community_resolve_player_key(award.player_key)
  where award.user_id is null
)
update public.community_title_awards as award
set user_id = owner.user_id
from award_owners as owner
where owner.award_id = award.award_id
  and owner.ownership_order = 1;

create unique index if not exists community_title_awards_user_title_unique
  on public.community_title_awards (user_id, title_id)
  where user_id is not null;

create or replace function public.community_title_award_set_member()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.user_id is null then
    select profile.user_id
    into new.user_id
    from public.member_profiles as profile
    where public.community_resolve_player_key(profile.player_key)
      = public.community_resolve_player_key(new.player_key)
    limit 1;
  end if;

  if new.user_id is not null and exists (
    select 1
    from public.community_title_awards as award
    where award.user_id = new.user_id
      and award.title_id = new.title_id
  ) then
    raise exception 'This member has already unlocked that title';
  end if;

  return new;
end;
$$;

revoke all on function public.community_title_award_set_member()
  from public, anon, authenticated;

drop trigger if exists community_title_award_set_member
  on public.community_title_awards;
create trigger community_title_award_set_member
before insert on public.community_title_awards
for each row execute function public.community_title_award_set_member();

create or replace function public.community_my_titles()
returns table (
  title_id text,
  title text,
  rank integer,
  community_points numeric,
  awarded_at timestamptz,
  is_selected boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    catalog.title_id,
    catalog.title,
    catalog.rank,
    coalesce(award.awarded_points, 0),
    award.created_at,
    profile.selected_title_id = catalog.title_id
  from public.member_profiles as profile
  join public.community_titles as catalog
    on profile.role = 'admin'
    or exists (
      select 1
      from public.community_title_awards as owned
      where owned.user_id = profile.user_id
        and owned.title_id = catalog.title_id
    )
  left join public.community_title_awards as award
    on award.user_id = profile.user_id
    and award.title_id = catalog.title_id
  where profile.user_id = (select auth.uid())
  order by catalog.rank, catalog.title;
$$;

create or replace function public.community_set_selected_title(
  target_title_id text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  linked_player_key text;
  account_role text;
begin
  select profile.player_key, profile.role
  into linked_player_key, account_role
  from public.member_profiles as profile
  where profile.user_id = (select auth.uid())
  for update;

  if not found then
    raise exception 'Member account not found';
  end if;
  if linked_player_key is null and account_role <> 'admin' then
    raise exception 'A linked player profile is required to select a title';
  end if;

  if target_title_id is not null and not exists (
    select 1
    from public.community_titles as catalog
    where catalog.title_id = target_title_id
  ) then
    raise exception 'Title not found';
  end if;

  if target_title_id is not null
    and account_role <> 'admin'
    and not exists (
      select 1
      from public.community_title_awards as award
      where award.user_id = (select auth.uid())
        and award.title_id = target_title_id
    ) then
    raise exception 'You have not unlocked that title';
  end if;

  update public.member_profiles
  set selected_title_id = target_title_id
  where user_id = (select auth.uid());
end;
$$;

create or replace function public.community_player_selected_title(
  target_player_key text
)
returns table (title text, rank integer)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  resolved_key text := public.community_resolve_player_key(target_player_key);
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required to view player titles';
  end if;

  if exists (
    select 1
    from public.member_profiles as profile
    where public.community_resolve_player_key(profile.player_key) = resolved_key
      and not profile.share_competition_stats
      and profile.user_id <> (select auth.uid())
  ) and not public.is_member_admin() then
    raise exception 'This player profile is not available';
  end if;

  return query
  select catalog.title, catalog.rank
  from public.member_profiles as profile
  join public.community_titles as catalog
    on catalog.title_id = profile.selected_title_id
  where public.community_resolve_player_key(profile.player_key) = resolved_key
    and (
      profile.role = 'admin'
      or exists (
        select 1
        from public.community_title_awards as award
        where award.user_id = profile.user_id
          and award.title_id = catalog.title_id
      )
    )
  limit 1;
end;
$$;

create or replace function public.admin_link_member(
  target_user_id uuid,
  target_player_key text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  canonical_player_key text;
  default_title_id text;
  default_title text;
  default_title_points numeric;
  linked_player_name text;
  configured_rules jsonb;
  old_summaries jsonb;
  old_competition_totals jsonb;
  inserted_award_id bigint;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;

  if target_player_key is not null and not exists (
    select 1
    from public.competition_stats
    where player_key = target_player_key
  ) and not exists (
    select 1
    from public.team_match_stats
    where player_key = target_player_key
  ) then
    raise exception 'Player record not found';
  end if;

  update public.member_profiles
  set player_key = target_player_key
  where user_id = target_user_id;

  if not found then
    raise exception 'Member account not found';
  end if;
  if target_player_key is null then
    return;
  end if;

  canonical_player_key := public.community_resolve_player_key(target_player_key);

  select catalog.title_id, catalog.title, catalog.community_points
  into default_title_id, default_title, default_title_points
  from public.community_titles as catalog
  where lower(catalog.title) = lower('Community Member')
  limit 1;
  if default_title_id is null then
    raise exception 'Community Member is not in the title catalogue. Sync the rules spreadsheet before linking accounts.';
  end if;

  with existing_awards as (
    select
      award.award_id,
      row_number() over (
        partition by award.title_id
        order by award.created_at, award.award_id
      ) as award_order
    from public.community_title_awards as award
    where award.user_id is null
      and public.community_resolve_player_key(award.player_key)
        = canonical_player_key
      and not exists (
        select 1
        from public.community_title_awards as owned
        where owned.user_id = target_user_id
          and owned.title_id = award.title_id
      )
  )
  update public.community_title_awards as award
  set user_id = target_user_id
  from existing_awards as existing
  where existing.award_id = award.award_id
    and existing.award_order = 1;

  select coalesce(jsonb_agg(to_jsonb(summary)), '[]'::jsonb)
  into old_summaries
  from public.player_summaries as summary;
  select coalesce(jsonb_agg(to_jsonb(totals)), '[]'::jsonb)
  into old_competition_totals
  from (
    select player_key, competition, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key, competition
  ) as totals;
  select rules
  into configured_rules
  from public.community_points_rules
  where singleton = true;
  if configured_rules is null then
    raise exception 'Community Points rules have not been loaded';
  end if;

  if not exists (
    select 1
    from public.community_title_awards as award
    where award.user_id = target_user_id
      and award.title_id = default_title_id
  ) then
    insert into public.community_title_awards (
      player_key,
      title_id,
      awarded_points,
      awarded_by,
      award_reason,
      user_id
    )
    values (
      canonical_player_key,
      default_title_id,
      default_title_points,
      (select auth.uid()),
      'Automatically awarded when the member account was linked',
      target_user_id
    )
    on conflict (player_key, title_id) do nothing
    returning award_id into inserted_award_id;
  end if;

  if inserted_award_id is null and not exists (
    select 1
    from public.community_title_awards as award
    where award.user_id = target_user_id
      and award.title_id = default_title_id
  ) then
    raise exception 'Community Member is already awarded to a different account for this player profile';
  end if;

  if inserted_award_id is not null then
    select coalesce(
      (
        select min(stats.player_name)
        from public.competition_stats as stats
        where public.community_resolve_player_key(stats.player_key)
          = canonical_player_key
          and stats.competition <> 'titles'
      ),
      (
        select min(stats.player_name)
        from public.team_match_stats as stats
        where public.community_resolve_player_key(stats.player_key)
          = canonical_player_key
      ),
      canonical_player_key
    )
    into linked_player_name;

    insert into public.competition_stats (
      player_key,
      player_name,
      competition,
      season,
      points,
      details
    )
    values (
      canonical_player_key,
      linked_player_name,
      'titles',
      'Lifetime',
      default_title_points,
      jsonb_build_object(
        'source', 'community_title_award',
        'title_id', default_title_id,
        'award_id', inserted_award_id
      )
    );

    insert into public.stats_activity (
      player_key,
      activity_type,
      previous_value,
      new_value,
      changed_competitions
    )
    values (
      canonical_player_key,
      'stats_update',
      0,
      1,
      jsonb_build_array(jsonb_build_object(
        'competition', 'titles',
        'title_id', default_title_id,
        'title', default_title,
        'points_gained', default_title_points
      ))
    );

    perform public.community_points_rebuild(
      configured_rules,
      old_summaries,
      old_competition_totals
    );
  end if;

  update public.member_profiles
  set selected_title_id = coalesce(selected_title_id, default_title_id)
  where user_id = target_user_id;
end;
$$;

revoke all on function public.community_my_titles()
  from public, anon, authenticated;
revoke all on function public.community_set_selected_title(text)
  from public, anon, authenticated;
revoke all on function public.community_player_selected_title(text)
  from public, anon, authenticated;
revoke all on function public.admin_link_member(uuid, text)
  from public, anon;
grant execute on function public.community_my_titles()
  to authenticated;
grant execute on function public.community_set_selected_title(text)
  to authenticated;
grant execute on function public.community_player_selected_title(text)
  to authenticated;
grant execute on function public.admin_link_member(uuid, text)
  to authenticated;

do $$
declare
  default_title_id text;
  default_title text;
  default_title_points numeric;
  configured_rules jsonb;
  old_summaries jsonb;
  old_competition_totals jsonb;
begin
  select title_id, title, community_points
  into default_title_id, default_title, default_title_points
  from public.community_titles
  where lower(title) = lower('Community Member')
  limit 1;
  select rules
  into configured_rules
  from public.community_points_rules
  where singleton = true;
  if configured_rules is null then
    raise exception 'Community Points rules must be synced before applying migration 042';
  end if;

  select coalesce(jsonb_agg(to_jsonb(summary)), '[]'::jsonb)
  into old_summaries
  from public.player_summaries as summary;
  select coalesce(jsonb_agg(to_jsonb(totals)), '[]'::jsonb)
  into old_competition_totals
  from (
    select player_key, competition, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key, competition
  ) as totals;

  create temporary table newly_granted_community_member_titles (
    award_id bigint,
    user_id uuid,
    player_key text,
    title_id text,
    awarded_points numeric
  ) on commit drop;

  with eligible_members as (
    select
      profile.user_id,
      public.community_resolve_player_key(profile.player_key) as player_key
    from public.member_profiles as profile
    where profile.player_key is not null
      and not exists (
        select 1
        from public.community_title_awards as award
        where award.user_id = profile.user_id
          and award.title_id = default_title_id
      )
  ),
  inserted_awards as (
    insert into public.community_title_awards (
      player_key,
      title_id,
      awarded_points,
      award_reason,
      user_id
    )
    select
      member.player_key,
      default_title_id,
      default_title_points,
      'Granted as the default title for an existing linked member account',
      member.user_id
    from eligible_members as member
    on conflict (player_key, title_id) do nothing
    returning award_id, user_id, player_key, title_id, awarded_points
  )
  insert into pg_temp.newly_granted_community_member_titles
  select award_id, user_id, player_key, title_id, awarded_points
  from inserted_awards;

  insert into public.competition_stats (
    player_key,
    player_name,
    competition,
    season,
    points,
    details
  )
  select
    award.player_key,
    coalesce(
      (
        select min(stats.player_name)
        from public.competition_stats as stats
        where public.community_resolve_player_key(stats.player_key)
          = award.player_key
          and stats.competition <> 'titles'
      ),
      (
        select min(stats.player_name)
        from public.team_match_stats as stats
        where public.community_resolve_player_key(stats.player_key)
          = award.player_key
      ),
      award.player_key
    ),
    'titles',
    'Lifetime',
    award.awarded_points,
    jsonb_build_object(
      'source', 'community_title_award',
      'title_id', award.title_id,
      'award_id', award.award_id
    )
  from pg_temp.newly_granted_community_member_titles as award;

  insert into public.stats_activity (
    player_key,
    activity_type,
    previous_value,
    new_value,
    changed_competitions
  )
  select
    award.player_key,
    'stats_update',
    0,
    1,
    jsonb_build_array(jsonb_build_object(
      'competition', 'titles',
      'title_id', award.title_id,
      'title', default_title,
      'points_gained', award.awarded_points
    ))
  from pg_temp.newly_granted_community_member_titles as award;

  update public.member_profiles as profile
  set selected_title_id = default_title_id
  where profile.player_key is not null
    and profile.selected_title_id is null
    and exists (
      select 1
      from public.community_title_awards as award
      where award.user_id = profile.user_id
        and award.title_id = default_title_id
    );

  if exists (select 1 from pg_temp.newly_granted_community_member_titles) then
    perform public.community_points_rebuild(
      configured_rules,
      old_summaries,
      old_competition_totals
    );
  end if;
end;
$$;

-- ===== 043_allow_zero_title_ranks.sql =====
-- Allow the spreadsheet's rank zero and accept it in the rules sync RPC.

alter table public.community_titles
  drop constraint if exists community_titles_rank_check;
alter table public.community_titles
  add constraint community_titles_rank_nonnegative_check
  check (rank >= 0);

create or replace function public.admin_sync_community_rules(
  rules_payload jsonb,
  title_rows jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  old_summaries jsonb;
  old_competition_totals jsonb;
  mapped_title_rows jsonb;
  player_count integer;
  title_count integer;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;
  if jsonb_typeof(rules_payload) is distinct from 'object'
    or rules_payload ->> 'rounding' is distinct from 'floor'
    or jsonb_typeof(rules_payload -> 'competitions') is distinct from 'object' then
    raise exception 'Community Points rules are invalid';
  end if;
  if exists (
    select 1
    from unnest(array[
      'peteroberts',
      'juniorclubnight',
      'sltc',
      'teams',
      'racketballclubnight',
      'boxleagues',
      'generationcup'
    ]) as required(competition)
    where jsonb_typeof(rules_payload #> array['competitions', required.competition]) is distinct from 'object'
  ) then
    raise exception 'Community Points rules are incomplete';
  end if;
  if jsonb_typeof(title_rows) is distinct from 'array' then
    raise exception 'The title catalogue must be supplied as an array';
  end if;
  if jsonb_array_length(title_rows) < 1
    or jsonb_array_length(title_rows) > 1000 then
    raise exception 'The title catalogue must contain between 1 and 1000 titles';
  end if;
  if exists (
    select 1
    from jsonb_to_recordset(title_rows) as title_row(
      title_id text,
      rank integer,
      title text,
      community_points numeric
    )
    where title_row.title_id is null
      or title_row.title is null
      or btrim(title_row.title) = ''
      or title_row.rank is null
      or title_row.rank < 0
      or title_row.community_points is null
      or title_row.community_points < 0
      or title_row.title_id <> btrim(
        regexp_replace(lower(btrim(title_row.title)), '[^a-z0-9]+', '-', 'g'),
        '-'
      )
  ) then
    raise exception 'The title catalogue contains an invalid title, ID, rank, or CP value';
  end if;
  if exists (
    select 1
    from jsonb_to_recordset(title_rows) as title_row(
      title_id text,
      rank integer,
      title text,
      community_points numeric
    )
    group by title_row.title_id
    having count(*) > 1
  ) or exists (
    select 1
    from jsonb_to_recordset(title_rows) as title_row(
      title_id text,
      rank integer,
      title text,
      community_points numeric
    )
    group by lower(btrim(title_row.title))
    having count(*) > 1
  ) then
    raise exception 'The title catalogue contains duplicate titles';
  end if;

  select jsonb_agg(
    jsonb_build_object(
      'title_id', coalesce(existing.title_id, title_row.title_id),
      'rank', title_row.rank,
      'title', btrim(title_row.title),
      'community_points', title_row.community_points
    )
    order by title_row.title_id
  )
  into mapped_title_rows
  from jsonb_to_recordset(title_rows) as title_row(
    title_id text,
    rank integer,
    title text,
    community_points numeric
  )
  left join lateral (
    select catalog.title_id
    from public.community_titles as catalog
    where lower(btrim(catalog.title)) = lower(btrim(title_row.title))
    order by (catalog.title = btrim(title_row.title)) desc, catalog.title_id
    limit 1
  ) as existing on true;

  if exists (
    select 1
    from jsonb_to_recordset(mapped_title_rows) as title_row(
      title_id text,
      rank integer,
      title text,
      community_points numeric
    )
    group by title_row.title_id
    having count(*) > 1
  ) then
    raise exception 'Spreadsheet titles map to the same existing title ID; resolve the duplicate catalogue entry before syncing';
  end if;

  select coalesce(jsonb_agg(to_jsonb(summary)), '[]'::jsonb)
  into old_summaries
  from public.player_summaries as summary;
  select coalesce(jsonb_agg(to_jsonb(totals)), '[]'::jsonb)
  into old_competition_totals
  from (
    select player_key, competition, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key, competition
  ) as totals;

  insert into public.community_titles (title_id, rank, title, community_points)
  select
    title_row.title_id,
    title_row.rank,
    title_row.title,
    title_row.community_points
  from jsonb_to_recordset(mapped_title_rows) as title_row(
    title_id text,
    rank integer,
    title text,
    community_points numeric
  )
  on conflict (title_id) do update
    set rank = excluded.rank,
        title = excluded.title,
        community_points = excluded.community_points;

  insert into public.community_points_rules (singleton, rules, updated_at)
  values (true, rules_payload, now())
  on conflict (singleton) do update
    set rules = excluded.rules,
        updated_at = excluded.updated_at;

  update public.competition_stats as stats
  set points = public.community_points_for_result(
    stats.competition,
    coalesce(stats.details, '{}'::jsonb),
    rules_payload
  )
  where stats.competition in (
    'peteroberts',
    'juniorclubnight',
    'sltc',
    'racketballclubnight',
    'boxleagues',
    'generationcup'
  );

  perform public.community_points_rebuild(
    rules_payload,
    old_summaries,
    old_competition_totals
  );
  select count(*) into player_count from public.player_summaries;
  title_count := jsonb_array_length(mapped_title_rows);
  return jsonb_build_object(
    'player_count', player_count,
    'title_count', title_count
  );
end;
$$;

-- ===== 044_automatic_community_titles.sql =====
-- Award database-derived community titles once. The newest season label for
-- each seasonal competition is treated as the season in progress. Rank-zero
-- schema and sync support are installed by migration 043.

-- Preserve the established rules/title validation and syncing behavior.
create or replace function public.admin_sync_community_rules(
  rules_payload jsonb,
  title_rows jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  old_summaries jsonb;
  old_competition_totals jsonb;
  mapped_title_rows jsonb;
  player_count integer;
  title_count integer;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;
  if jsonb_typeof(rules_payload) is distinct from 'object'
    or rules_payload ->> 'rounding' is distinct from 'floor'
    or jsonb_typeof(rules_payload -> 'competitions') is distinct from 'object' then
    raise exception 'Community Points rules are invalid';
  end if;
  if exists (
    select 1
    from unnest(array[
      'peteroberts',
      'juniorclubnight',
      'sltc',
      'teams',
      'racketballclubnight',
      'boxleagues',
      'generationcup'
    ]) as required(competition)
    where jsonb_typeof(rules_payload #> array['competitions', required.competition]) is distinct from 'object'
  ) then
    raise exception 'Community Points rules are incomplete';
  end if;
  if jsonb_typeof(title_rows) is distinct from 'array' then
    raise exception 'The title catalogue must be supplied as an array';
  end if;
  if jsonb_array_length(title_rows) < 1
    or jsonb_array_length(title_rows) > 1000 then
    raise exception 'The title catalogue must contain between 1 and 1000 titles';
  end if;
  if exists (
    select 1
    from jsonb_to_recordset(title_rows) as title_row(
      title_id text,
      rank integer,
      title text,
      community_points numeric
    )
    where title_row.title_id is null
      or title_row.title is null
      or btrim(title_row.title) = ''
      or title_row.rank is null
      or title_row.rank < 0
      or title_row.community_points is null
      or title_row.community_points < 0
      or title_row.title_id <> btrim(
        regexp_replace(lower(btrim(title_row.title)), '[^a-z0-9]+', '-', 'g'),
        '-'
      )
  ) then
    raise exception 'The title catalogue contains an invalid title, ID, rank, or CP value';
  end if;
  if exists (
    select 1
    from jsonb_to_recordset(title_rows) as title_row(
      title_id text,
      rank integer,
      title text,
      community_points numeric
    )
    group by title_row.title_id
    having count(*) > 1
  ) or exists (
    select 1
    from jsonb_to_recordset(title_rows) as title_row(
      title_id text,
      rank integer,
      title text,
      community_points numeric
    )
    group by lower(btrim(title_row.title))
    having count(*) > 1
  ) then
    raise exception 'The title catalogue contains duplicate titles';
  end if;

  select jsonb_agg(
    jsonb_build_object(
      'title_id', coalesce(existing.title_id, title_row.title_id),
      'rank', title_row.rank,
      'title', btrim(title_row.title),
      'community_points', title_row.community_points
    )
    order by title_row.title_id
  )
  into mapped_title_rows
  from jsonb_to_recordset(title_rows) as title_row(
    title_id text,
    rank integer,
    title text,
    community_points numeric
  )
  left join lateral (
    select catalog.title_id
    from public.community_titles as catalog
    where lower(btrim(catalog.title)) = lower(btrim(title_row.title))
    order by (catalog.title = btrim(title_row.title)) desc, catalog.title_id
    limit 1
  ) as existing on true;

  if exists (
    select 1
    from jsonb_to_recordset(mapped_title_rows) as title_row(
      title_id text,
      rank integer,
      title text,
      community_points numeric
    )
    group by title_row.title_id
    having count(*) > 1
  ) then
    raise exception 'Spreadsheet titles map to the same existing title ID; resolve the duplicate catalogue entry before syncing';
  end if;

  select coalesce(jsonb_agg(to_jsonb(summary)), '[]'::jsonb)
  into old_summaries
  from public.player_summaries as summary;
  select coalesce(jsonb_agg(to_jsonb(totals)), '[]'::jsonb)
  into old_competition_totals
  from (
    select player_key, competition, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key, competition
  ) as totals;

  insert into public.community_titles (title_id, rank, title, community_points)
  select
    title_row.title_id,
    title_row.rank,
    title_row.title,
    title_row.community_points
  from jsonb_to_recordset(mapped_title_rows) as title_row(
    title_id text,
    rank integer,
    title text,
    community_points numeric
  )
  on conflict (title_id) do update
    set rank = excluded.rank,
        title = excluded.title,
        community_points = excluded.community_points;

  insert into public.community_points_rules (singleton, rules, updated_at)
  values (true, rules_payload, now())
  on conflict (singleton) do update
    set rules = excluded.rules,
        updated_at = excluded.updated_at;

  update public.competition_stats as stats
  set points = public.community_points_for_result(
    stats.competition,
    coalesce(stats.details, '{}'::jsonb),
    rules_payload
  )
  where stats.competition in (
    'peteroberts',
    'juniorclubnight',
    'sltc',
    'racketballclubnight',
    'boxleagues',
    'generationcup'
  );

  perform public.community_points_rebuild(
    rules_payload,
    old_summaries,
    old_competition_totals
  );
  select count(*) into player_count from public.player_summaries;
  title_count := jsonb_array_length(mapped_title_rows);
  return jsonb_build_object(
    'player_count', player_count,
    'title_count', title_count
  );
end;
$$;

create function public.community_award_automatic_titles()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  configured_rules jsonb;
  old_summaries jsonb;
  old_competition_totals jsonb;
  last_activity_id bigint;
  inserted_count integer;
begin
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('community_automatic_title_awards', 0)
  );

  select rules
  into configured_rules
  from public.community_points_rules
  where singleton = true;
  if configured_rules is null then
    raise exception 'Community Points rules have not been loaded';
  end if;

  select coalesce(jsonb_agg(to_jsonb(summary)), '[]'::jsonb)
  into old_summaries
  from public.player_summaries as summary;
  select coalesce(jsonb_agg(to_jsonb(totals)), '[]'::jsonb)
  into old_competition_totals
  from (
    select player_key, competition, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key, competition
  ) as totals;
  select coalesce(max(activity_id), 0)
  into last_activity_id
  from public.stats_activity;

  drop table if exists pg_temp.new_automatic_title_awards;
  create temporary table new_automatic_title_awards (
    award_id bigint not null,
    player_key text not null,
    title_id text not null,
    awarded_points numeric not null
  ) on commit drop;

  with team_titles as (
    select
      public.community_resolve_player_key(stats.player_key) as player_key,
      case min(stats.highest_team)
        when 1 then 'first-team-player'
        when 2 then 'second-team-player'
        when 3 then 'third-team-player'
        when 4 then 'fourth-team-player'
        when 5 then 'fifth-team-player'
        when 6 then 'sixth-team-player'
      end as title_id,
      'Automatically awarded for the player''s strongest Main team'::text as award_reason
    from public.team_match_stats as stats
    where stats.competition_id = 'main'
      and stats.matches_played > 0
      and stats.highest_team between 1 and 6
    group by public.community_resolve_player_key(stats.player_key)
  ),
  ladies_titles as (
    select distinct
      public.community_resolve_player_key(stats.player_key) as player_key,
      'ladies-team-player'::text as title_id,
      'Automatically awarded for Ladies team match results'::text as award_reason
    from public.team_match_stats as stats
    where stats.competition_id = 'ladies'
      and stats.matches_played > 0
  ),
  box_league_titles as (
    select distinct
      public.community_resolve_player_key(stats.player_key) as player_key,
      'box-league-1-winner'::text as title_id,
      'Automatically awarded for winning Box League 1'::text as award_reason
    from public.competition_stats as stats
    where stats.competition = 'boxleagues'
      and public.community_points_json_number(
        coalesce(stats.details, '{}'::jsonb),
        'leagueChampions'
      ) >= 1
  ),
  season_scores as (
    select
      public.community_resolve_player_key(stats.player_key) as player_key,
      stats.competition,
      stats.season,
      sum(public.competition_ranking_score(stats.competition, stats.details)) as score
    from public.competition_stats as stats
    where stats.competition in ('peteroberts', 'generationcup', 'juniorclubnight')
      and stats.season ~ '^[0-9]{4}/[0-9]{2,4}$'
      and stats.points is not null
    group by
      public.community_resolve_player_key(stats.player_key),
      stats.competition,
      stats.season
  ),
  season_rankings as (
    select
      scores.player_key,
      scores.competition,
      scores.season,
      rank() over (
        partition by scores.competition, scores.season
        order by scores.score desc
      )::integer as season_rank,
      max(scores.season) over (
        partition by scores.competition
      ) as latest_season
    from season_scores as scores
  ),
  seasonal_titles as (
    select
      rankings.player_key,
      case rankings.competition
        when 'peteroberts' then
          case rankings.season_rank
            when 1 then 'wednesday-handicap-winner'
            when 2 then 'wednesday-handicap-runner-up'
          end
        when 'generationcup' then
          case rankings.season_rank
            when 1 then 'generation-cup-winner'
            when 2 then 'generation-cup-runner-up'
          end
        when 'juniorclubnight' then
          case rankings.season_rank
            when 1 then 'junior-handicap-winner'
            when 2 then 'junior-handicap-runner-up'
          end
      end as title_id,
      format(
        'Automatically awarded for finishing %s in the completed %s season (%s)',
        case rankings.season_rank when 1 then 'first' else 'second' end,
        case rankings.competition
          when 'peteroberts' then 'Wednesday Handicap'
          when 'generationcup' then 'Generation Cup'
          else 'Junior Handicap'
        end,
        rankings.season
      ) as award_reason
    from season_rankings as rankings
    where rankings.season <> rankings.latest_season
      and rankings.season_rank in (1, 2)
  ),
  moderator_titles as (
    select
      public.community_resolve_player_key(profile.player_key) as player_key,
      'moderator'::text as title_id,
      'Automatically awarded when moderator powers are granted'::text as award_reason
    from public.member_profiles as profile
    where profile.is_moderator
      and profile.player_key is not null
  ),
  candidates as (
    select * from team_titles where title_id is not null
    union all
    select * from ladies_titles
    union all
    select * from box_league_titles
    union all
    select * from seasonal_titles where title_id is not null
    union all
    select * from moderator_titles
  ),
  distinct_candidates as (
    select distinct on (candidate.player_key, candidate.title_id)
      candidate.player_key,
      candidate.title_id,
      candidate.award_reason
    from candidates as candidate
    where candidate.player_key is not null
    order by candidate.player_key, candidate.title_id, candidate.award_reason
  ),
  inserted_awards as (
    insert into public.community_title_awards (
      player_key,
      title_id,
      awarded_points,
      award_reason
    )
    select
      candidate.player_key,
      catalog.title_id,
      catalog.community_points,
      candidate.award_reason
    from distinct_candidates as candidate
    join public.community_titles as catalog
      on catalog.title_id = candidate.title_id
    where not exists (
      select 1
      from public.community_title_awards as existing
      where existing.title_id = candidate.title_id
        and public.community_resolve_player_key(existing.player_key)
          = candidate.player_key
    )
    on conflict (player_key, title_id) do nothing
    returning award_id, player_key, title_id, awarded_points
  )
  insert into pg_temp.new_automatic_title_awards (
    award_id,
    player_key,
    title_id,
    awarded_points
  )
  select award_id, player_key, title_id, awarded_points
  from inserted_awards;

  get diagnostics inserted_count = row_count;
  if inserted_count = 0 then
    return 0;
  end if;

  insert into public.competition_stats (
    player_key,
    player_name,
    competition,
    season,
    points,
    details
  )
  select
    award.player_key,
    coalesce(
      (
        select min(stats.player_name)
        from public.competition_stats as stats
        where stats.competition <> 'titles'
          and public.community_resolve_player_key(stats.player_key) = award.player_key
      ),
      (
        select min(stats.player_name)
        from public.team_match_stats as stats
        where public.community_resolve_player_key(stats.player_key) = award.player_key
      ),
      award.player_key
    ),
    'titles',
    'Lifetime',
    award.awarded_points,
    jsonb_build_object(
      'source', 'community_title_award',
      'title_id', award.title_id,
      'award_id', award.award_id
    )
  from pg_temp.new_automatic_title_awards as award;

  perform public.community_points_rebuild(
    configured_rules,
    old_summaries,
    old_competition_totals
  );

  update public.stats_activity as activity
  set changed_competitions = (
    select coalesce(
      jsonb_agg(ordered_events.event order by ordered_events.event_order),
      '[]'::jsonb
    )
    from (
      select
        event.ordinality as event_order,
        event.value as event
      from jsonb_array_elements(activity.changed_competitions)
        with ordinality as event(value, ordinality)
      where event.value ->> 'competition' is distinct from 'titles'
      union all
      select
        100000 + row_number() over (order by award.award_id),
        jsonb_build_object(
          'competition', 'titles',
          'title_id', award.title_id,
          'title', catalog.title,
          'rank', catalog.rank,
          'points_gained', award.awarded_points,
          'reason', ledger.award_reason
        )
      from pg_temp.new_automatic_title_awards as award
      join public.community_title_awards as ledger
        on ledger.award_id = award.award_id
      join public.community_titles as catalog
        on catalog.title_id = award.title_id
      where award.player_key = activity.player_key
    ) as ordered_events
  )
  where activity.activity_id > last_activity_id
    and exists (
      select 1
      from pg_temp.new_automatic_title_awards as award
      where award.player_key = activity.player_key
    );

  insert into public.stats_activity (
    player_key,
    activity_type,
    previous_value,
    new_value,
    changed_competitions
  )
  select
    award.player_key,
    'stats_update',
    0,
    1,
    jsonb_build_array(jsonb_build_object(
      'competition', 'titles',
      'title_id', award.title_id,
      'title', catalog.title,
      'rank', catalog.rank,
      'points_gained', award.awarded_points,
      'reason', ledger.award_reason
    ))
  from pg_temp.new_automatic_title_awards as award
  join public.community_title_awards as ledger
    on ledger.award_id = award.award_id
  join public.community_titles as catalog
    on catalog.title_id = award.title_id
  where not exists (
    select 1
    from public.stats_activity as activity
    where activity.activity_id > last_activity_id
      and activity.player_key = award.player_key
      and activity.changed_competitions @> jsonb_build_array(jsonb_build_object(
        'competition', 'titles',
        'title_id', award.title_id
      ))
  );

  return inserted_count;
end;
$$;

revoke all on function public.community_award_automatic_titles()
  from public, anon, authenticated;

-- Preserve the existing validated import and calculation logic, adding one
-- automatic-title check after each successful refresh.
alter function public.admin_import_community_points(jsonb, jsonb)
  rename to admin_import_community_points_without_automatic_titles;
revoke all on function public.admin_import_community_points_without_automatic_titles(jsonb, jsonb)
  from public, anon, authenticated;
create function public.admin_import_community_points(
  stat_rows jsonb,
  rules_payload jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  import_result jsonb;
begin
  import_result := public.admin_import_community_points_without_automatic_titles(
    stat_rows,
    rules_payload
  );
  drop table if exists pg_temp.rebuilt_player_summaries;
  perform public.community_award_automatic_titles();
  return import_result;
end;
$$;
revoke all on function public.admin_import_community_points(jsonb, jsonb)
  from public, anon, authenticated;
grant execute on function public.admin_import_community_points(jsonb, jsonb)
  to authenticated;

alter function public.admin_recalculate_community_points()
  rename to admin_recalculate_community_points_without_automatic_titles;
revoke all on function public.admin_recalculate_community_points_without_automatic_titles()
  from public, anon, authenticated;
create function public.admin_recalculate_community_points()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  updated_players integer;
begin
  updated_players :=
    public.admin_recalculate_community_points_without_automatic_titles();
  drop table if exists pg_temp.rebuilt_player_summaries;
  perform public.community_award_automatic_titles();
  return updated_players;
end;
$$;
revoke all on function public.admin_recalculate_community_points()
  from public, anon, authenticated;
grant execute on function public.admin_recalculate_community_points()
  to authenticated;

alter function public.admin_set_community_moderator(uuid, boolean)
  rename to admin_set_community_moderator_without_automatic_titles;
revoke all on function public.admin_set_community_moderator_without_automatic_titles(uuid, boolean)
  from public, anon, authenticated;
create function public.admin_set_community_moderator(
  target_user_id uuid,
  make_moderator boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.admin_set_community_moderator_without_automatic_titles(
    target_user_id,
    make_moderator
  );
  if make_moderator then
    perform public.community_award_automatic_titles();
  end if;
end;
$$;
revoke all on function public.admin_set_community_moderator(uuid, boolean)
  from public, anon, authenticated;
grant execute on function public.admin_set_community_moderator(uuid, boolean)
  to authenticated;

-- Add rank metadata to existing title events, including the default title.
update public.stats_activity as activity
set changed_competitions = (
  select coalesce(
    jsonb_agg(
      case
        when event.value ->> 'competition' = 'titles'
          and catalog.title_id is not null
          then event.value || jsonb_build_object(
            'title', catalog.title,
            'rank', catalog.rank
          )
        else event.value
      end
      order by event.ordinality
    ),
    '[]'::jsonb
  )
  from jsonb_array_elements(activity.changed_competitions)
    with ordinality as event(value, ordinality)
  left join public.community_titles as catalog
    on catalog.title_id = event.value ->> 'title_id'
)
where jsonb_typeof(activity.changed_competitions) = 'array'
  and exists (
    select 1
    from jsonb_array_elements(activity.changed_competitions) as event(value)
    where event.value ->> 'competition' = 'titles'
      and event.value ->> 'title_id' is not null
  );

-- Include zero-point title unlocks in both activity feeds.
create or replace function public.community_player_activity(
  target_player_key text,
  include_all_history boolean default false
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
  changed_competitions jsonb,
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
    select 1 from public.competition_stats as stats
    where stats.player_key = $1
  ) and not exists (
    select 1 from public.team_match_stats as team
    where team.player_key = $1
  ) then
    raise exception 'Player profile not found';
  end if;
  if exists (
    select 1 from public.member_profiles as profile
    where profile.player_key = $1
      and not profile.share_competition_stats
  ) then
    raise exception 'This player profile is not available';
  end if;

  return query
  with activity_progress as (
    select
      activity.*,
      coalesce(activity.previous_rank,
        case when activity.activity_type = 'rank_change' then activity.previous_value end) as progress_previous_rank,
      coalesce(activity.new_rank,
        case when activity.activity_type = 'rank_change' then activity.new_value end) as progress_new_rank,
      coalesce(activity.previous_level,
        case when activity.activity_type = 'level_up' then activity.previous_value end) as progress_previous_level,
      coalesce(activity.new_level,
        case when activity.activity_type = 'level_up' then activity.new_value end) as progress_new_level
    from public.stats_activity as activity
    where activity.player_key = $1
  )
  select
    activity.activity_id,
    activity.activity_type,
    case when activity.points_gained > 0 then activity.points_gained end,
    activity.previous_points,
    activity.new_points,
    activity.progress_previous_rank,
    activity.progress_new_rank,
    activity.progress_previous_level,
    activity.progress_new_level,
    coalesce(
      (
        select jsonb_agg(event.value order by event.ordinality)
        from jsonb_array_elements(activity.changed_competitions)
          with ordinality as event(value, ordinality)
        where coalesce((event.value ->> 'points_gained')::numeric, 0) > 0
          or event.value ->> 'title_id' is not null
          or (
            jsonb_typeof(event.value -> 'team_matches') = 'array'
            and jsonb_array_length(event.value -> 'team_matches') > 0
          )
          or (
            (event.value ->> 'previous_rank') ~ '^[0-9]+$'
            and (event.value ->> 'new_rank') ~ '^[0-9]+$'
            and (event.value ->> 'new_rank')::integer < (event.value ->> 'previous_rank')::integer
          )
      ),
      '[]'::jsonb
    ),
    activity.created_at
  from activity_progress as activity
  where coalesce(activity.points_gained, 0) > 0
     or (
       activity.progress_previous_rank is not null
       and activity.progress_new_rank is not null
       and activity.progress_new_rank < activity.progress_previous_rank
     )
     or (
       activity.progress_previous_level is not null
       and activity.progress_new_level > activity.progress_previous_level
     )
     or exists (
       select 1
       from jsonb_array_elements(activity.changed_competitions) as event(value)
       where coalesce((event.value ->> 'points_gained')::numeric, 0) > 0
          or event.value ->> 'title_id' is not null
         or (
           (event.value ->> 'previous_rank') ~ '^[0-9]+$'
           and (event.value ->> 'new_rank') ~ '^[0-9]+$'
           and (event.value ->> 'new_rank')::integer < (event.value ->> 'previous_rank')::integer
         )
         or (
           jsonb_typeof(event.value -> 'team_matches') = 'array'
           and jsonb_array_length(event.value -> 'team_matches') > 0
         )
     )
  order by activity.created_at desc, activity.activity_id desc
  limit case when include_all_history then null else 5 end;
end;
$$;

create or replace function public.community_recent_stats_activity(
  limit_count integer default 101,
  offset_count integer default 0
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
  changed_competitions jsonb,
  created_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  with activity_progress as (
    select
      activity.*,
      coalesce(activity.previous_rank,
        case when activity.activity_type = 'rank_change' then activity.previous_value end) as progress_previous_rank,
      coalesce(activity.new_rank,
        case when activity.activity_type = 'rank_change' then activity.new_value end) as progress_new_rank,
      coalesce(activity.previous_level,
        case when activity.activity_type = 'level_up' then activity.previous_value end) as progress_previous_level,
      coalesce(activity.new_level,
        case when activity.activity_type = 'level_up' then activity.new_value end) as progress_new_level
    from public.stats_activity as activity
  )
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
      when coalesce(member.share_competition_stats, true) then activity.player_key
      else null
    end,
    case when activity.points_gained > 0 then activity.points_gained end,
    activity.progress_previous_rank,
    activity.progress_new_rank,
    activity.progress_previous_level,
    activity.progress_new_level,
    coalesce(
      (
        select jsonb_agg(event.value order by event.ordinality)
        from jsonb_array_elements(activity.changed_competitions)
          with ordinality as event(value, ordinality)
        where coalesce((event.value ->> 'points_gained')::numeric, 0) > 0
          or event.value ->> 'title_id' is not null
            or (
              (event.value ->> 'previous_rank') ~ '^[0-9]+$'
              and (event.value ->> 'new_rank') ~ '^[0-9]+$'
              and (event.value ->> 'new_rank')::integer < (event.value ->> 'previous_rank')::integer
            )
            or (
              jsonb_typeof(event.value -> 'team_matches') = 'array'
              and jsonb_array_length(event.value -> 'team_matches') > 0
            )
      ),
      '[]'::jsonb
    ),
    activity.created_at
  from activity_progress as activity
  left join public.member_profiles as member
    on member.player_key = activity.player_key
  where (select auth.uid()) is not null
    and (
      coalesce(activity.points_gained, 0) > 0
      or (
        activity.progress_previous_rank is not null
        and activity.progress_new_rank is not null
        and activity.progress_new_rank < activity.progress_previous_rank
      )
      or (
        activity.progress_previous_level is not null
        and activity.progress_new_level > activity.progress_previous_level
      )
      or exists (
        select 1
        from jsonb_array_elements(activity.changed_competitions) as event(value)
        where coalesce((event.value ->> 'points_gained')::numeric, 0) > 0
          or event.value ->> 'title_id' is not null
          or (
            (event.value ->> 'previous_rank') ~ '^[0-9]+$'
            and (event.value ->> 'new_rank') ~ '^[0-9]+$'
            and (event.value ->> 'new_rank')::integer < (event.value ->> 'previous_rank')::integer
          )
          or (
            jsonb_typeof(event.value -> 'team_matches') = 'array'
            and jsonb_array_length(event.value -> 'team_matches') > 0
          )
      )
    )
  order by activity.created_at desc, activity.activity_id desc
  limit greatest(1, least(coalesce(limit_count, 101), 101))
  offset greatest(0, coalesce(offset_count, 0));
$$;

revoke all on function public.community_player_activity(text, boolean)
  from public, anon, authenticated;
grant execute on function public.community_player_activity(text, boolean)
  to authenticated;
revoke all on function public.community_recent_stats_activity(integer, integer)
  from public, anon, authenticated;
grant execute on function public.community_recent_stats_activity(integer, integer)
  to authenticated;

do $$
begin
  perform public.community_award_automatic_titles();
end;
$$;

-- ===== 045_stable_competition_stats_pagination.sql =====
-- Expose each source result's unique ID so clients can paginate standings
-- deterministically instead of relying on an unspecified database row order.

create or replace view public.member_competition_stats
with (security_invoker = false)
as
with season_scores as (
  select
    stats.player_key,
    stats.competition,
    stats.season,
    sum(public.competition_ranking_score(stats.competition, stats.details)) as score
  from public.competition_stats as stats
  group by stats.player_key, stats.competition, stats.season
),
season_rankings as (
  select
    player_key,
    competition,
    season,
    rank() over (
      partition by competition, season
      order by score desc
    )::integer as season_rank
  from season_scores
),
all_time_scores as (
  select
    stats.player_key,
    stats.competition,
    sum(public.competition_ranking_score(stats.competition, stats.details)) as score
  from public.competition_stats as stats
  group by stats.player_key, stats.competition
),
all_time_rankings as (
  select
    player_key,
    competition,
    rank() over (
      partition by competition
      order by score desc
    )::integer as all_time_rank
  from all_time_scores
)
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
  end as player_key,
  season_rankings.season_rank,
  all_time_rankings.all_time_rank,
  stats.id as result_id
from public.competition_stats as stats
left join public.member_profiles as member
  on member.player_key = stats.player_key
left join season_rankings
  on season_rankings.player_key = stats.player_key
  and season_rankings.competition = stats.competition
  and season_rankings.season = stats.season
left join all_time_rankings
  on all_time_rankings.player_key = stats.player_key
  and all_time_rankings.competition = stats.competition;

revoke all on public.member_competition_stats from public, anon;
grant select on public.member_competition_stats to authenticated;

-- ===== 046_spreadsheet_tie_break_rankings.sql =====
-- Keep score as the primary ranking metric, using the source sheet's place
-- only to break ties.

create or replace function public.competition_ranking_spreadsheet_place(
  result_details jsonb
)
returns numeric
language sql
immutable
set search_path = ''
as $$
  select case
    when result_details ->> 'place' ~ '^[0-9]+(\.[0-9]+)?$'
      then (result_details ->> 'place')::numeric
    else null
  end;
$$;

revoke all on function public.competition_ranking_spreadsheet_place(jsonb)
  from public, anon, authenticated;
grant execute on function public.competition_ranking_spreadsheet_place(jsonb)
  to authenticated;

create or replace view public.member_competition_stats
with (security_invoker = false)
as
with season_scores as (
  select
    stats.player_key,
    stats.competition,
    stats.season,
    sum(public.competition_ranking_score(stats.competition, stats.details)) as score,
    min(public.competition_ranking_spreadsheet_place(stats.details)) as spreadsheet_place
  from public.competition_stats as stats
  group by stats.player_key, stats.competition, stats.season
),
season_rankings as (
  select
    player_key,
    competition,
    season,
    rank() over (
      partition by competition, season
      order by score desc, spreadsheet_place asc nulls last
    )::integer as season_rank
  from season_scores
),
all_time_scores as (
  select
    stats.player_key,
    stats.competition,
    sum(public.competition_ranking_score(stats.competition, stats.details)) as score,
    min(public.competition_ranking_spreadsheet_place(stats.details)) as spreadsheet_place
  from public.competition_stats as stats
  group by stats.player_key, stats.competition
),
all_time_rankings as (
  select
    player_key,
    competition,
    rank() over (
      partition by competition
      order by score desc, spreadsheet_place asc nulls last
    )::integer as all_time_rank
  from all_time_scores
)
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
  end as player_key,
  season_rankings.season_rank,
  all_time_rankings.all_time_rank,
  stats.id as result_id
from public.competition_stats as stats
left join public.member_profiles as member
  on member.player_key = stats.player_key
left join season_rankings
  on season_rankings.player_key = stats.player_key
  and season_rankings.competition = stats.competition
  and season_rankings.season = stats.season
left join all_time_rankings
  on all_time_rankings.player_key = stats.player_key
  and all_time_rankings.competition = stats.competition;

revoke all on public.member_competition_stats from public, anon;
grant select on public.member_competition_stats to authenticated;

create or replace view public.member_player_profiles
with (security_invoker = false)
as
with season_scores as (
  select
    stats.player_key,
    stats.competition,
    stats.season,
    sum(public.competition_ranking_score(stats.competition, stats.details)) as score,
    min(public.competition_ranking_spreadsheet_place(stats.details)) as spreadsheet_place
  from public.competition_stats as stats
  group by stats.player_key, stats.competition, stats.season
),
season_rankings as (
  select
    player_key,
    competition,
    season,
    rank() over (
      partition by competition, season
      order by score desc, spreadsheet_place asc nulls last
    )::integer as season_rank
  from season_scores
),
all_time_scores as (
  select
    stats.player_key,
    stats.competition,
    sum(public.competition_ranking_score(stats.competition, stats.details)) as score,
    min(public.competition_ranking_spreadsheet_place(stats.details)) as spreadsheet_place
  from public.competition_stats as stats
  group by stats.player_key, stats.competition
),
all_time_rankings as (
  select
    player_key,
    competition,
    rank() over (
      partition by competition
      order by score desc, spreadsheet_place asc nulls last
    )::integer as all_time_rank
  from all_time_scores
)
select
  summary.player_key,
  coalesce(
    (
      select min(stats.player_name)
      from public.competition_stats as stats
      where stats.player_key = summary.player_key
    ),
    member.display_name
  ) as player_name,
  summary.level,
  summary.total_points,
  summary.rank,
  coalesce(
    (
      select jsonb_agg(
        jsonb_build_object(
          'competition_id', stats.competition,
          'competition',
            case stats.competition
              when 'peteroberts' then 'Wednesday Handicap'
              when 'sltc' then 'Squash Levels Team Challenge'
              when 'generationcup' then 'Generation Cup'
              when 'juniorclubnight' then 'Junior Handicap'
              when 'racketballclubnight' then 'Racketball Handicap'
              when 'boxleagues' then 'Box Leagues'
              else stats.competition
            end,
          'season', stats.season,
          'points', stats.points,
          'details', stats.details,
          'season_rank', season_rankings.season_rank,
          'all_time_rank', all_time_rankings.all_time_rank
        )
        order by stats.season desc
      )
      from public.competition_stats as stats
      left join season_rankings
        on season_rankings.player_key = stats.player_key
        and season_rankings.competition = stats.competition
        and season_rankings.season = stats.season
      left join all_time_rankings
        on all_time_rankings.player_key = stats.player_key
        and all_time_rankings.competition = stats.competition
      where stats.player_key = summary.player_key
    ),
    '[]'::jsonb
  ) as results
from public.player_summaries as summary
left join public.member_profiles as member
  on member.player_key = summary.player_key
where coalesce(member.share_competition_stats, true);

revoke all on public.member_player_profiles from public, anon;
grant select on public.member_player_profiles to authenticated;

create or replace function public.my_competition_neighborhoods()
returns table (
  competition_id text,
  competition text,
  season text,
  rank_position bigint,
  place text,
  player_name text,
  points numeric,
  details jsonb,
  is_your_result boolean,
  all_time_rank bigint
)
language sql
stable
security definer
set search_path = ''
as $$
  with my_profile as (
    select profile.player_key
    from public.member_profiles as profile
    where profile.user_id = (select auth.uid())
  ),
  season_scores as (
    select
      stats.player_key,
      stats.competition,
      stats.season,
      sum(public.competition_ranking_score(stats.competition, stats.details)) as score,
      min(public.competition_ranking_spreadsheet_place(stats.details)) as spreadsheet_place
    from public.competition_stats as stats
    where stats.points is not null
    group by stats.player_key, stats.competition, stats.season
  ),
  season_rankings as (
    select
      player_key,
      competition,
      season,
      rank() over (
        partition by competition, season
        order by score desc, spreadsheet_place asc nulls last
      ) as season_rank
    from season_scores
  ),
  all_time_scores as (
    select
      stats.player_key,
      stats.competition,
      sum(public.competition_ranking_score(stats.competition, stats.details)) as score,
      min(public.competition_ranking_spreadsheet_place(stats.details)) as spreadsheet_place
    from public.competition_stats as stats
    where stats.points is not null
    group by stats.player_key, stats.competition
  ),
  all_time_rankings as (
    select
      player_key,
      competition,
      rank() over (
        partition by competition
        order by score desc, spreadsheet_place asc nulls last
      ) as all_time_rank
    from all_time_scores
  ),
  ranked_results as (
    select
      stats.id,
      stats.player_key,
      stats.competition,
      stats.season,
      stats.points,
      stats.details,
      season_rankings.season_rank as rank_position,
      all_time_rankings.all_time_rank,
      case
        when coalesce(member.share_competition_stats, true)
          then stats.player_name
        else 'Anonymous player'
      end as visible_player_name
    from public.competition_stats as stats
    join season_rankings
      on season_rankings.player_key = stats.player_key
      and season_rankings.competition = stats.competition
      and season_rankings.season = stats.season
    join all_time_rankings
      on all_time_rankings.player_key = stats.player_key
      and all_time_rankings.competition = stats.competition
    left join public.member_profiles as member
      on member.player_key = stats.player_key
    where stats.points is not null
  ),
  my_positions as (
    select
      ranked_results.competition,
      ranked_results.season,
      ranked_results.rank_position
    from ranked_results
    join my_profile
      on my_profile.player_key = ranked_results.player_key
  )
  select
    ranked_results.competition,
    case ranked_results.competition
      when 'peteroberts' then 'Wednesday Handicap'
      when 'sltc' then 'Squash Levels Team Challenge'
      when 'generationcup' then 'Generation Cup'
      when 'juniorclubnight' then 'Junior Handicap'
      when 'racketballclubnight' then 'Racketball Handicap'
      when 'boxleagues' then 'Box Leagues'
      else ranked_results.competition
    end,
    ranked_results.season,
    ranked_results.rank_position,
    ranked_results.rank_position::text,
    ranked_results.visible_player_name,
    ranked_results.points,
    ranked_results.details,
    ranked_results.player_key = my_profile.player_key,
    ranked_results.all_time_rank
  from ranked_results
  join my_positions
    on my_positions.competition = ranked_results.competition
    and my_positions.season = ranked_results.season
    and ranked_results.rank_position between
      greatest(my_positions.rank_position - 10, 1)
      and my_positions.rank_position + 10
  cross join my_profile
  order by
    ranked_results.season desc,
    ranked_results.competition,
    ranked_results.rank_position,
    ranked_results.player_key;
$$;

revoke all on function public.my_competition_neighborhoods()
  from public, anon;
grant execute on function public.my_competition_neighborhoods()
  to authenticated;

create or replace function public.community_award_automatic_titles()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  configured_rules jsonb;
  old_summaries jsonb;
  old_competition_totals jsonb;
  last_activity_id bigint;
  inserted_count integer;
begin
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('community_automatic_title_awards', 0)
  );

  select rules
  into configured_rules
  from public.community_points_rules
  where singleton = true;
  if configured_rules is null then
    raise exception 'Community Points rules have not been loaded';
  end if;

  select coalesce(jsonb_agg(to_jsonb(summary)), '[]'::jsonb)
  into old_summaries
  from public.player_summaries as summary;
  select coalesce(jsonb_agg(to_jsonb(totals)), '[]'::jsonb)
  into old_competition_totals
  from (
    select player_key, competition, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key, competition
  ) as totals;
  select coalesce(max(activity_id), 0)
  into last_activity_id
  from public.stats_activity;

  drop table if exists pg_temp.new_automatic_title_awards;
  create temporary table new_automatic_title_awards (
    award_id bigint not null,
    player_key text not null,
    title_id text not null,
    awarded_points numeric not null
  ) on commit drop;

  with team_titles as (
    select
      public.community_resolve_player_key(stats.player_key) as player_key,
      case min(stats.highest_team)
        when 1 then 'first-team-player'
        when 2 then 'second-team-player'
        when 3 then 'third-team-player'
        when 4 then 'fourth-team-player'
        when 5 then 'fifth-team-player'
        when 6 then 'sixth-team-player'
      end as title_id,
      'Automatically awarded for the player''s strongest Main team'::text as award_reason
    from public.team_match_stats as stats
    where stats.competition_id = 'main'
      and stats.matches_played > 0
      and stats.highest_team between 1 and 6
    group by public.community_resolve_player_key(stats.player_key)
  ),
  ladies_titles as (
    select distinct
      public.community_resolve_player_key(stats.player_key) as player_key,
      'ladies-team-player'::text as title_id,
      'Automatically awarded for Ladies team match results'::text as award_reason
    from public.team_match_stats as stats
    where stats.competition_id = 'ladies'
      and stats.matches_played > 0
  ),
  box_league_titles as (
    select distinct
      public.community_resolve_player_key(stats.player_key) as player_key,
      'box-league-1-winner'::text as title_id,
      'Automatically awarded for winning Box League 1'::text as award_reason
    from public.competition_stats as stats
    where stats.competition = 'boxleagues'
      and public.community_points_json_number(
        coalesce(stats.details, '{}'::jsonb),
        'leagueChampions'
      ) >= 1
  ),
  season_scores as (
    select
      public.community_resolve_player_key(stats.player_key) as player_key,
      stats.competition,
      stats.season,
      sum(public.competition_ranking_score(stats.competition, stats.details)) as score,
      min(public.competition_ranking_spreadsheet_place(stats.details)) as spreadsheet_place
    from public.competition_stats as stats
    where stats.competition in ('peteroberts', 'generationcup', 'juniorclubnight')
      and stats.season ~ '^[0-9]{4}/[0-9]{2,4}$'
      and stats.points is not null
    group by
      public.community_resolve_player_key(stats.player_key),
      stats.competition,
      stats.season
  ),
  season_rankings as (
    select
      scores.player_key,
      scores.competition,
      scores.season,
      rank() over (
        partition by scores.competition, scores.season
        order by scores.score desc, scores.spreadsheet_place asc nulls last
      )::integer as season_rank,
      max(scores.season) over (
        partition by scores.competition
      ) as latest_season
    from season_scores as scores
  ),
  seasonal_titles as (
    select
      rankings.player_key,
      case rankings.competition
        when 'peteroberts' then
          case rankings.season_rank
            when 1 then 'wednesday-handicap-winner'
            when 2 then 'wednesday-handicap-runner-up'
          end
        when 'generationcup' then
          case rankings.season_rank
            when 1 then 'generation-cup-winner'
            when 2 then 'generation-cup-runner-up'
          end
        when 'juniorclubnight' then
          case rankings.season_rank
            when 1 then 'junior-handicap-winner'
            when 2 then 'junior-handicap-runner-up'
          end
      end as title_id,
      format(
        'Automatically awarded for finishing %s in the completed %s season (%s)',
        case rankings.season_rank when 1 then 'first' else 'second' end,
        case rankings.competition
          when 'peteroberts' then 'Wednesday Handicap'
          when 'generationcup' then 'Generation Cup'
          else 'Junior Handicap'
        end,
        rankings.season
      ) as award_reason
    from season_rankings as rankings
    where rankings.season <> rankings.latest_season
      and rankings.season_rank in (1, 2)
  ),
  moderator_titles as (
    select
      public.community_resolve_player_key(profile.player_key) as player_key,
      'moderator'::text as title_id,
      'Automatically awarded when moderator powers are granted'::text as award_reason
    from public.member_profiles as profile
    where profile.is_moderator
      and profile.player_key is not null
  ),
  candidates as (
    select * from team_titles where title_id is not null
    union all
    select * from ladies_titles
    union all
    select * from box_league_titles
    union all
    select * from seasonal_titles where title_id is not null
    union all
    select * from moderator_titles
  ),
  distinct_candidates as (
    select distinct on (candidate.player_key, candidate.title_id)
      candidate.player_key,
      candidate.title_id,
      candidate.award_reason
    from candidates as candidate
    where candidate.player_key is not null
    order by candidate.player_key, candidate.title_id, candidate.award_reason
  ),
  inserted_awards as (
    insert into public.community_title_awards (
      player_key,
      title_id,
      awarded_points,
      award_reason
    )
    select
      candidate.player_key,
      catalog.title_id,
      catalog.community_points,
      candidate.award_reason
    from distinct_candidates as candidate
    join public.community_titles as catalog
      on catalog.title_id = candidate.title_id
    where not exists (
      select 1
      from public.community_title_awards as existing
      where existing.title_id = candidate.title_id
        and public.community_resolve_player_key(existing.player_key)
          = candidate.player_key
    )
    on conflict (player_key, title_id) do nothing
    returning award_id, player_key, title_id, awarded_points
  )
  insert into pg_temp.new_automatic_title_awards (
    award_id,
    player_key,
    title_id,
    awarded_points
  )
  select award_id, player_key, title_id, awarded_points
  from inserted_awards;

  get diagnostics inserted_count = row_count;
  if inserted_count = 0 then
    return 0;
  end if;

  insert into public.competition_stats (
    player_key,
    player_name,
    competition,
    season,
    points,
    details
  )
  select
    award.player_key,
    coalesce(
      (
        select min(stats.player_name)
        from public.competition_stats as stats
        where stats.competition <> 'titles'
          and public.community_resolve_player_key(stats.player_key) = award.player_key
      ),
      (
        select min(stats.player_name)
        from public.team_match_stats as stats
        where public.community_resolve_player_key(stats.player_key) = award.player_key
      ),
      award.player_key
    ),
    'titles',
    'Lifetime',
    award.awarded_points,
    jsonb_build_object(
      'source', 'community_title_award',
      'title_id', award.title_id,
      'award_id', award.award_id
    )
  from pg_temp.new_automatic_title_awards as award;

  perform public.community_points_rebuild(
    configured_rules,
    old_summaries,
    old_competition_totals
  );

  update public.stats_activity as activity
  set changed_competitions = (
    select coalesce(
      jsonb_agg(ordered_events.event order by ordered_events.event_order),
      '[]'::jsonb
    )
    from (
      select
        event.ordinality as event_order,
        event.value as event
      from jsonb_array_elements(activity.changed_competitions)
        with ordinality as event(value, ordinality)
      where event.value ->> 'competition' is distinct from 'titles'
      union all
      select
        100000 + row_number() over (order by award.award_id),
        jsonb_build_object(
          'competition', 'titles',
          'title_id', award.title_id,
          'title', catalog.title,
          'rank', catalog.rank,
          'points_gained', award.awarded_points,
          'reason', ledger.award_reason
        )
      from pg_temp.new_automatic_title_awards as award
      join public.community_title_awards as ledger
        on ledger.award_id = award.award_id
      join public.community_titles as catalog
        on catalog.title_id = award.title_id
      where award.player_key = activity.player_key
    ) as ordered_events
  )
  where activity.activity_id > last_activity_id
    and exists (
      select 1
      from pg_temp.new_automatic_title_awards as award
      where award.player_key = activity.player_key
    );

  insert into public.stats_activity (
    player_key,
    activity_type,
    previous_value,
    new_value,
    changed_competitions
  )
  select
    award.player_key,
    'stats_update',
    0,
    1,
    jsonb_build_array(jsonb_build_object(
      'competition', 'titles',
      'title_id', award.title_id,
      'title', catalog.title,
      'rank', catalog.rank,
      'points_gained', award.awarded_points,
      'reason', ledger.award_reason
    ))
  from pg_temp.new_automatic_title_awards as award
  join public.community_title_awards as ledger
    on ledger.award_id = award.award_id
  join public.community_titles as catalog
    on catalog.title_id = award.title_id
  where not exists (
    select 1
    from public.stats_activity as activity
    where activity.activity_id > last_activity_id
      and activity.player_key = award.player_key
      and activity.changed_competitions @> jsonb_build_array(jsonb_build_object(
        'competition', 'titles',
        'title_id', award.title_id
      ))
  );

  return inserted_count;
end;
$$;

revoke all on function public.community_award_automatic_titles()
  from public, anon, authenticated;

-- ===== 047_admin_title_award_feed_announcements.sql =====
-- Attach title details to activity created by the manual admin award RPC.
-- This only enriches feed metadata; it does not change awards or point totals.

update public.stats_activity as activity
set changed_competitions = (
  select coalesce(
    jsonb_agg(
      case
        when event.value ->> 'competition' = 'titles'
          and event.value ->> 'title_id' is null
          and award.award_id is not null
          then event.value || jsonb_build_object(
            'award_id', award.award_id,
            'title_id', award.title_id,
            'title', catalog.title,
            'rank', catalog.rank,
            'points_gained', award.awarded_points
          )
        else event.value
      end
      order by event.ordinality
    ),
    '[]'::jsonb
  )
  from jsonb_array_elements(
    coalesce(activity.changed_competitions, '[]'::jsonb)
  ) with ordinality as event(value, ordinality)
  left join lateral (
    select
      title_award.award_id,
      title_award.title_id,
      title_award.awarded_points
    from public.community_title_awards as title_award
    where title_award.awarded_by is not null
      and title_award.created_at = activity.created_at
      and public.community_resolve_player_key(title_award.player_key)
        = public.community_resolve_player_key(activity.player_key)
    order by title_award.award_id desc
    limit 1
  ) as award
    on event.value ->> 'competition' = 'titles'
    and event.value ->> 'title_id' is null
  left join public.community_titles as catalog
    on catalog.title_id = award.title_id
)
where jsonb_typeof(activity.changed_competitions) = 'array'
  and exists (
    select 1
    from jsonb_array_elements(activity.changed_competitions) as event(value)
    where event.value ->> 'competition' = 'titles'
      and event.value ->> 'title_id' is null
      and exists (
        select 1
        from public.community_title_awards as title_award
        where title_award.awarded_by is not null
          and title_award.created_at = activity.created_at
          and public.community_resolve_player_key(title_award.player_key)
            = public.community_resolve_player_key(activity.player_key)
      )
  );

alter function public.admin_award_community_title(text, text, text)
  rename to admin_award_community_title_before_feed_announcement;
revoke all on function public.admin_award_community_title_before_feed_announcement(text, text, text)
  from public, anon, authenticated;

create function public.admin_award_community_title(
  target_player_key text,
  target_title_id text,
  award_reason text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  previous_activity_id bigint;
  canonical_player_key text;
  awarded_id bigint;
  awarded_player_key text;
  awarded_points numeric;
  title_name text;
  title_rank integer;
  updated_activity_count integer;
  title_event jsonb;
begin
  select coalesce(max(activity.activity_id), 0)
  into previous_activity_id
  from public.stats_activity as activity;

  perform public.admin_award_community_title_before_feed_announcement(
    target_player_key,
    target_title_id,
    award_reason
  );

  canonical_player_key :=
    public.community_resolve_player_key(target_player_key);
  select
    award.award_id,
    award.player_key,
    award.awarded_points,
    catalog.title,
    catalog.rank
  into
    awarded_id,
    awarded_player_key,
    awarded_points,
    title_name,
    title_rank
  from public.community_title_awards as award
  join public.community_titles as catalog
    on catalog.title_id = award.title_id
  where award.title_id = target_title_id
    and public.community_resolve_player_key(award.player_key)
      = canonical_player_key
  order by award.created_at desc, award.award_id desc
  limit 1;

  if not found then
    raise exception 'The title award was saved, but its feed details could not be loaded';
  end if;

  title_event := jsonb_build_object(
    'competition', 'titles',
    'award_id', awarded_id,
    'title_id', target_title_id,
    'title', title_name,
    'rank', title_rank,
    'points_gained', awarded_points
  );

  update public.stats_activity as activity
  set changed_competitions = (
    select coalesce(
      jsonb_agg(
        case
          when event.value ->> 'competition' = 'titles'
            and event.value ->> 'title_id' is null
            then event.value || title_event
          else event.value
        end
        order by event.ordinality
      ),
      '[]'::jsonb
    )
    from jsonb_array_elements(
      coalesce(activity.changed_competitions, '[]'::jsonb)
    ) with ordinality as event(value, ordinality)
  )
  where activity.activity_id > previous_activity_id
    and activity.player_key = awarded_player_key
    and jsonb_typeof(activity.changed_competitions) = 'array'
    and exists (
      select 1
      from jsonb_array_elements(activity.changed_competitions) as event(value)
      where event.value ->> 'competition' = 'titles'
        and event.value ->> 'title_id' is null
    );
  get diagnostics updated_activity_count = row_count;

  if updated_activity_count = 0 then
    insert into public.stats_activity (
      player_key,
      activity_type,
      previous_value,
      new_value,
      points_gained,
      changed_competitions
    )
    values (
      awarded_player_key,
      'stats_update',
      0,
      1,
      awarded_points,
      jsonb_build_array(title_event)
    );
  end if;
end;
$$;

revoke all on function public.admin_award_community_title(text, text, text)
  from public, anon, authenticated;
grant execute on function public.admin_award_community_title(text, text, text)
  to authenticated;

-- ===== 048_admin_progress_preview.sql =====
-- Admin preview progress messages (migration 048).
--
-- This adds a separate messages store used only by the admin preview of the
-- Stats overview. The old stats_activity history and every live feed are left
-- as they are.
--
-- Rules:
--   * A message is saved only for player-caused progress: points gained in a
--     competition, a team result, a title unlock, or a level-up.
--   * A rank change on its own saves NO message. Rank values are kept on a
--     message only as background detail when the player did earn something.
--   * Each message stores the values as they were when it was created. Old
--     messages are not rewritten when rules or titles later change.
--   * Messages are listed newest first by the preview functions.
--
-- How messages are created: a trigger copies eligible progress out of each
-- new or updated stats_activity row into this store. stats_activity is still
-- written by the old rebuilds (including its rank-only rows); those rows
-- simply produce no message here. If the old row is updated again in the same
-- refresh (for example when title details are added), its messages are
-- rebuilt from the updated row before anyone can see them.

drop view if exists public.community_progress_updates;
drop function if exists public.admin_preview_progress_totals();
drop function if exists public.admin_preview_progress_activity(integer, integer);

create table if not exists public.community_progress_messages (
  message_id bigint generated always as identity primary key,
  source_activity_id bigint not null,
  source_event_index integer not null,
  kind text not null
    check (kind in ('points', 'team', 'title', 'level_up')),
  player_key text not null,
  competition text,
  season text,
  points_gained numeric,
  previous_points numeric,
  new_points numeric,
  previous_rank integer,
  new_rank integer,
  previous_level integer,
  new_level integer,
  title_id text,
  title text,
  title_rank integer,
  title_points numeric,
  team_matches jsonb,
  created_at timestamptz not null,
  constraint community_progress_messages_source_event_unique
    unique (source_activity_id, source_event_index, kind)
);

create index if not exists community_progress_messages_time_idx
  on public.community_progress_messages (created_at desc, message_id desc);
create index if not exists community_progress_messages_activity_idx
  on public.community_progress_messages (source_activity_id);
create index if not exists community_progress_messages_player_idx
  on public.community_progress_messages (player_key, created_at desc, message_id desc);

alter table public.community_progress_messages enable row level security;
revoke all on public.community_progress_messages from public, anon, authenticated;

create or replace function public.community_progress_sync_activity(
  target_activity_id bigint
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  activity record;
  previous_rank_value integer;
  new_rank_value integer;
  previous_level_value integer;
  new_level_value integer;
  event_value jsonb;
  event_index bigint;
  entry_points numeric;
  entry_previous_points numeric;
  entry_new_points numeric;
  inserted_count integer := 0;
  inserted_event boolean := false;
  activity_found boolean;
begin
  select *
  into activity
  from public.stats_activity
  where activity_id = target_activity_id;
  activity_found := found;

  delete from public.community_progress_messages
  where source_activity_id = target_activity_id;

  if not activity_found then
    return 0;
  end if;

  previous_rank_value := coalesce(
    activity.previous_rank,
    case when activity.activity_type = 'rank_change' then activity.previous_value end
  );
  new_rank_value := coalesce(
    activity.new_rank,
    case when activity.activity_type = 'rank_change' then activity.new_value end
  );
  previous_level_value := coalesce(
    activity.previous_level,
    case when activity.activity_type = 'level_up' then activity.previous_value end
  );
  new_level_value := coalesce(
    activity.new_level,
    case when activity.activity_type = 'level_up' then activity.new_value end
  );

  if jsonb_typeof(activity.changed_competitions) = 'array' then
    for event_value, event_index in
      select event.value, event.ordinality
      from jsonb_array_elements(activity.changed_competitions)
        with ordinality as event(value, ordinality)
    loop
      if jsonb_typeof(event_value) is distinct from 'object' then
        continue;
      end if;

      entry_points := case
        when (event_value ->> 'points_gained') ~ '^-?[0-9]+(\.[0-9]+)?$'
          then (event_value ->> 'points_gained')::numeric
      end;
      entry_previous_points := case
        when (event_value ->> 'previous_points') ~ '^-?[0-9]+(\.[0-9]+)?$'
          then (event_value ->> 'previous_points')::numeric
      end;
      entry_new_points := case
        when (event_value ->> 'new_points') ~ '^-?[0-9]+(\.[0-9]+)?$'
          then (event_value ->> 'new_points')::numeric
      end;

      if jsonb_typeof(event_value -> 'team_matches') = 'array'
         and jsonb_array_length(event_value -> 'team_matches') > 0 then
        insert into public.community_progress_messages (
          source_activity_id,
          source_event_index,
          kind,
          player_key,
          competition,
          season,
          points_gained,
          previous_points,
          new_points,
          previous_rank,
          new_rank,
          previous_level,
          new_level,
          team_matches,
          created_at
        ) values (
          activity.activity_id,
          event_index::integer,
          'team',
          activity.player_key,
          event_value ->> 'competition',
          event_value ->> 'season',
          entry_points,
          entry_previous_points,
          entry_new_points,
          previous_rank_value,
          new_rank_value,
          previous_level_value,
          new_level_value,
          event_value -> 'team_matches',
          activity.created_at
        );
        inserted_count := inserted_count + 1;
        inserted_event := true;
      elsif event_value ->> 'title_id' is not null
         or event_value ->> 'title' is not null then
        insert into public.community_progress_messages (
          source_activity_id,
          source_event_index,
          kind,
          player_key,
          competition,
          season,
          points_gained,
          previous_points,
          new_points,
          previous_rank,
          new_rank,
          previous_level,
          new_level,
          title_id,
          title,
          title_rank,
          title_points,
          created_at
        ) values (
          activity.activity_id,
          event_index::integer,
          'title',
          activity.player_key,
          event_value ->> 'competition',
          event_value ->> 'season',
          entry_points,
          entry_previous_points,
          entry_new_points,
          previous_rank_value,
          new_rank_value,
          previous_level_value,
          new_level_value,
          event_value ->> 'title_id',
          event_value ->> 'title',
          case
            when (event_value ->> 'rank') ~ '^-?[0-9]+$'
              then (event_value ->> 'rank')::integer
          end,
          entry_points,
          activity.created_at
        );
        inserted_count := inserted_count + 1;
        inserted_event := true;
      elsif entry_points is not null and entry_points > 0 then
        insert into public.community_progress_messages (
          source_activity_id,
          source_event_index,
          kind,
          player_key,
          competition,
          season,
          points_gained,
          previous_points,
          new_points,
          previous_rank,
          new_rank,
          previous_level,
          new_level,
          created_at
        ) values (
          activity.activity_id,
          event_index::integer,
          'points',
          activity.player_key,
          event_value ->> 'competition',
          event_value ->> 'season',
          entry_points,
          entry_previous_points,
          entry_new_points,
          previous_rank_value,
          new_rank_value,
          previous_level_value,
          new_level_value,
          activity.created_at
        );
        inserted_count := inserted_count + 1;
        inserted_event := true;
      end if;
    end loop;
  end if;

  if previous_level_value is not null
     and new_level_value is not null
     and new_level_value > previous_level_value then
    insert into public.community_progress_messages (
      source_activity_id,
      source_event_index,
      kind,
      player_key,
      points_gained,
      previous_points,
      new_points,
      previous_rank,
      new_rank,
      previous_level,
      new_level,
      created_at
    ) values (
      activity.activity_id,
      -1,
      'level_up',
      activity.player_key,
      case
        when coalesce(activity.points_gained, 0) > 0 then activity.points_gained
      end,
      activity.previous_points,
      activity.new_points,
      previous_rank_value,
      new_rank_value,
      previous_level_value,
      new_level_value,
      activity.created_at
    );
    inserted_count := inserted_count + 1;
    inserted_event := true;
  end if;

  if not inserted_event and coalesce(activity.points_gained, 0) > 0 then
    insert into public.community_progress_messages (
      source_activity_id,
      source_event_index,
      kind,
      player_key,
      points_gained,
      previous_points,
      new_points,
      previous_rank,
      new_rank,
      previous_level,
      new_level,
      created_at
    ) values (
      activity.activity_id,
      -2,
      'points',
      activity.player_key,
      activity.points_gained,
      activity.previous_points,
      activity.new_points,
      previous_rank_value,
      new_rank_value,
      previous_level_value,
      new_level_value,
      activity.created_at
    );
    inserted_count := inserted_count + 1;
  end if;

  return inserted_count;
end;
$$;

revoke all on function public.community_progress_sync_activity(bigint)
  from public, anon, authenticated;

create or replace function public.community_progress_messages_from_activity()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.community_progress_sync_activity(new.activity_id);
  return new;
end;
$$;

revoke all on function public.community_progress_messages_from_activity()
  from public, anon, authenticated;

drop trigger if exists community_progress_messages_from_activity
  on public.stats_activity;
create trigger community_progress_messages_from_activity
  after insert or update on public.stats_activity
  for each row execute function public.community_progress_messages_from_activity();

-- Fill the store from the history that already exists. Rank-only rows
-- produce no message and are skipped.
do $$
declare
  activity_id_value bigint;
begin
  for activity_id_value in
    select activity_id
    from public.stats_activity
    order by activity_id
  loop
    perform public.community_progress_sync_activity(activity_id_value);
  end loop;
end;
$$;

create function public.admin_preview_progress_activity(
  limit_count integer default 50,
  offset_count integer default 0
)
returns table (
  activity_id bigint,
  player_key text,
  player_name text,
  created_at timestamptz,
  points_gained numeric,
  previous_rank integer,
  new_rank integer,
  previous_level integer,
  new_level integer,
  events jsonb,
  total_count bigint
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
  with grouped_activities as (
    select
      message.source_activity_id,
      min(message.created_at) as created_at
    from public.community_progress_messages as message
    group by message.source_activity_id
    order by min(message.created_at) desc, message.source_activity_id desc
    limit greatest(1, least(coalesce(limit_count, 50), 201))
    offset greatest(0, coalesce(offset_count, 0))
  ),
  grouped as (
    select
      activity.source_activity_id,
      activity.created_at,
      public.community_resolve_player_key(min(message.player_key)) as resolved_player_key,
      coalesce(
        sum(
          case
            when message.kind in ('points', 'title')
             and coalesce(message.points_gained, 0) > 0
              then message.points_gained
          end
        ),
        0
      ) as gained_points,
      min(message.previous_rank) as previous_rank,
      min(message.new_rank) as new_rank,
      min(message.previous_level) as previous_level,
      max(message.new_level) as new_level,
      coalesce(
        jsonb_agg(
          case message.kind
            when 'team' then jsonb_build_object(
              'kind', 'team',
              'competition', message.competition,
              'season', message.season,
              'matches', message.team_matches
            )
            when 'title' then jsonb_build_object(
              'kind', 'title',
              'title_id', message.title_id,
              'title', message.title,
              'rank', message.title_rank,
              'points_gained', message.title_points
            )
            when 'points' then jsonb_build_object(
              'kind', 'points',
              'competition', message.competition,
              'season', message.season,
              'points_gained', message.points_gained,
              'previous_points', message.previous_points,
              'new_points', message.new_points
            )
          end
          order by message.source_event_index, message.message_id
        ) filter (
          where message.kind in ('points', 'team', 'title')
            and not (message.kind = 'points' and message.source_event_index = -2)
        ),
        '[]'::jsonb
      ) as events
    from grouped_activities as activity
    join public.community_progress_messages as message
      on message.source_activity_id = activity.source_activity_id
    group by activity.source_activity_id, activity.created_at
  ),
  totals as (
    select count(*) as progress_count
    from (
      select source_activity_id
      from public.community_progress_messages
      group by source_activity_id
    ) as distinct_activities
  )
  select
    grouped.source_activity_id,
    case
      when coalesce(member.share_competition_stats, true)
        then grouped.resolved_player_key
    end,
    case
      when coalesce(member.share_competition_stats, true) then coalesce(
        (
          select min(stats.player_name)
          from public.competition_stats as stats
          where public.community_resolve_player_key(stats.player_key)
            = grouped.resolved_player_key
        ),
        member.display_name,
        'Community player'
      )
      else 'Anonymous player'
    end,
    grouped.created_at,
    case when grouped.gained_points > 0 then grouped.gained_points end,
    grouped.previous_rank,
    grouped.new_rank,
    grouped.previous_level,
    grouped.new_level,
    grouped.events,
    totals.progress_count
  from grouped
  cross join totals
  left join lateral (
    select profile.share_competition_stats, profile.display_name
    from public.member_profiles as profile
    where public.community_resolve_player_key(profile.player_key)
      = grouped.resolved_player_key
    order by profile.display_name nulls last
    limit 1
  ) as member on true
  order by grouped.created_at desc, grouped.source_activity_id desc;
end;
$$;

create function public.admin_preview_progress_totals()
returns table (
  stored_activity_rows bigint,
  progress_rows bigint,
  message_rows bigint,
  hidden_rows bigint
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
  with stored as (
    select count(*) as stored_count from public.stats_activity
  ),
  progress as (
    select count(distinct source_activity_id) as progress_count
    from public.community_progress_messages
  ),
  messages as (
    select count(*) as message_count
    from public.community_progress_messages
  )
  select
    stored.stored_count,
    progress.progress_count,
    messages.message_count,
    stored.stored_count - progress.progress_count
  from stored, progress, messages;
end;
$$;

revoke all on function public.admin_preview_progress_activity(integer, integer)
  from public, anon, authenticated;
grant execute on function public.admin_preview_progress_activity(integer, integer)
  to authenticated;

revoke all on function public.admin_preview_progress_totals()
  from public, anon, authenticated;
grant execute on function public.admin_preview_progress_totals()
  to authenticated;
