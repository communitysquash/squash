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
