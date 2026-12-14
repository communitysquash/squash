-- Baseline part 4 of 4 (2026-12-14).
-- FRESH DATABASES ONLY: run parts 1-4 in order, then numbered migrations
-- from 065 onwards. Do NOT run on the existing production database,
-- which already has these applied. Original files are archived in
-- migrations/archive-001-064/.
-- ===== 049_no_rank_only_activity_updates.sql =====
-- Stop the points rebuild recording non-progress changes as activity.
-- This is migration 036 with one change: the activity insert at the end.
--
-- Before: a stats_activity row was written whenever a player's points,
-- rank OR level changed at all. Because ranks are recalculated for every
-- player on every refresh, a handful of players earning points shuffled
-- hundreds of other players into new rank numbers -- and each of those
-- got a recorded "update" even though their own points never moved.
--
-- After: a row is written only for player-caused progress:
--   * the player's total points went up, or
--   * a competition of theirs gained points, or
--   * the player levelled up.
-- Rank changes on their own, and points decreases/corrections on their
-- own, write no row. Title unlocks with no points are unaffected: they
-- are recorded by the title functions' own fallback activity rows.
--
-- Rows already recorded in stats_activity are left as they are. The
-- messages store from migration 048 already ignores them; this stops
-- any more of them being written.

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
  where coalesce(current.total_points, 0) > coalesce(old.total_points, 0)
     or (
       old.level is not null
       and current.level is not null
       and current.level > old.level
     )
     or exists (
       select 1
       from jsonb_array_elements(
         coalesce(events.changed_competitions, '[]'::jsonb)
       ) as event(value)
       where coalesce((event.value ->> 'points_gained')::numeric, 0) > 0
     );

  return updated_players;
end;
$$;

-- ===== 050_player_feed_messages.sql =====
-- Player Feed from the messages store (migration 050).
--
-- The live player profile feed previously read community_player_activity,
-- which returns old stats_activity rows -- including rank-only rows, which
-- the feed then showed as a generic "competition progress was updated".
--
-- This function returns the same columns in the same shape, but built only
-- from community_progress_messages (migration 048): points gained, team
-- results, title unlocks and level-ups. Rank changes on their own produce
-- no row, just as on the new Stats overview. The feed's own wording and
-- styling are unchanged; only its data source changes.
--
-- Row-level fields (points, ranks, levels, recorded time) are taken from
-- the source stats_activity row. The changed_competitions list is rebuilt
-- from that row's messages, preserving their original order and the values
-- stored when each message was created.

drop function if exists public.community_player_progress_activity(text, boolean);

create function public.community_player_progress_activity(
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
declare
  resolved_player_key text;
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required to view player activity';
  end if;

  resolved_player_key := public.community_resolve_player_key(target_player_key);

  if not exists (
    select 1
    from public.competition_stats as stats
    where public.community_resolve_player_key(stats.player_key)
      = resolved_player_key
  ) and not exists (
    select 1
    from public.team_match_stats as team
    where public.community_resolve_player_key(team.player_key)
      = resolved_player_key
  ) then
    raise exception 'Player profile not found';
  end if;

  if exists (
    select 1
    from public.member_profiles as profile
    where public.community_resolve_player_key(profile.player_key)
        = resolved_player_key
      and not profile.share_competition_stats
  ) then
    raise exception 'This player profile is not available';
  end if;

  return query
  with grouped_activities as (
    select
      message.source_activity_id,
      min(message.created_at) as created_at
    from public.community_progress_messages as message
    where public.community_resolve_player_key(message.player_key)
      = resolved_player_key
    group by message.source_activity_id
    order by min(message.created_at) desc, message.source_activity_id desc
    limit case when include_all_history then null else 5 end
  )
  select
    grouped.source_activity_id,
    'stats_update',
    case when activity.points_gained > 0 then activity.points_gained end,
    activity.previous_points,
    activity.new_points,
    coalesce(
      activity.previous_rank,
      case when activity.activity_type = 'rank_change' then activity.previous_value end
    ),
    coalesce(
      activity.new_rank,
      case when activity.activity_type = 'rank_change' then activity.new_value end
    ),
    coalesce(
      activity.previous_level,
      case when activity.activity_type = 'level_up' then activity.previous_value end
    ),
    coalesce(
      activity.new_level,
      case when activity.activity_type = 'level_up' then activity.new_value end
    ),
    coalesce(
      jsonb_agg(
        case message.kind
          when 'team' then jsonb_build_object(
            'competition', message.competition,
            'season', message.season,
            'team_matches', message.team_matches
          )
          when 'title' then jsonb_build_object(
            'competition', coalesce(message.competition, 'titles'),
            'title_id', message.title_id,
            'title', message.title,
            'rank', message.title_rank,
            'points_gained', message.title_points
          )
          when 'points' then jsonb_build_object(
            'competition', message.competition,
            'season', message.season,
            'previous_points', message.previous_points,
            'new_points', message.new_points,
            'points_gained', message.points_gained
          )
        end
        order by message.source_event_index, message.message_id
      ) filter (
        where message.kind in ('points', 'team', 'title')
          and not (message.kind = 'points' and message.source_event_index = -2)
      ),
      '[]'::jsonb
    ),
    activity.created_at
  from grouped_activities as grouped
  join public.stats_activity as activity
    on activity.activity_id = grouped.source_activity_id
  join public.community_progress_messages as message
    on message.source_activity_id = grouped.source_activity_id
  group by
    grouped.source_activity_id,
    grouped.created_at,
    activity.activity_type,
    activity.points_gained,
    activity.previous_points,
    activity.new_points,
    activity.previous_rank,
    activity.new_rank,
    activity.previous_level,
    activity.new_level,
    activity.previous_value,
    activity.new_value,
    activity.created_at
  order by grouped.created_at desc, grouped.source_activity_id desc;
end;
$$;

revoke all on function public.community_player_progress_activity(text, boolean)
  from public, anon, authenticated;
grant execute on function public.community_player_progress_activity(text, boolean)
  to authenticated;

-- ===== 051_live_stats_overview_messages.sql =====
-- Live Stats overview from the messages store (migration 051).
--
-- Same grouped messages read as the admin preview function from migration
-- 048, but for signed-in members instead of administrators only. The
-- preview function remains in place and is no longer used by the site.

drop function if exists public.community_stats_overview_activity(integer, integer);

create function public.community_stats_overview_activity(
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
  if (select auth.uid()) is null then
    raise exception 'Sign in is required to view progress history';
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

revoke all on function public.community_stats_overview_activity(integer, integer)
  from public, anon, authenticated;
grant execute on function public.community_stats_overview_activity(integer, integer)
  to authenticated;

-- ===== 052_coach_sessions.sql =====
-- Coach-created session pages from spreadsheets (migration 052).
--
-- A coach spreadsheet (currently Mark's) holds one tab per session page.
-- Each tab lists the labelled fields of the standard session page in
-- column B, with the editor's values in column C. The Admin "Mark's
-- sessions" button reads the spreadsheet and replaces that spreadsheet's
-- rows here through admin_sync_coach_sessions below.
--
-- Rows are published: the public site (anonymous visitors included) can
-- read them, and builds one extra tab per row in the Racketball section,
-- after Racketball Night, using the stored values in the standard
-- session page layout.

create table if not exists public.community_coach_sessions (
  session_row_id bigint generated always as identity primary key,
  source_spreadsheet_id text not null,
  source_gid text not null,
  source_tab_name text not null,
  page_id text not null,
  tab_name text not null,
  title1_overview text not null default '',
  title2_describer text not null default '',
  description text not null default '',
  when_value text not null default '',
  when_note text not null default '',
  cost_value text not null default '',
  cost_note text not null default '',
  coach_value text not null default '',
  coach_note text not null default '',
  footnote_lime text not null default '',
  footnote_title text not null default '',
  footnote_describer text not null default '',
  sort_order integer not null default 0,
  updated_at timestamptz not null default now(),
  constraint community_coach_sessions_source_unique
    unique (source_spreadsheet_id, source_gid),
  constraint community_coach_sessions_page_unique
    unique (page_id)
);

create index if not exists community_coach_sessions_order_idx
  on public.community_coach_sessions (sort_order, source_gid);

alter table public.community_coach_sessions enable row level security;

revoke all on public.community_coach_sessions from public, anon, authenticated;
grant select on public.community_coach_sessions to anon, authenticated;

drop policy if exists community_coach_sessions_public_read
  on public.community_coach_sessions;
create policy community_coach_sessions_public_read
  on public.community_coach_sessions
  for select
  to anon, authenticated
  using (true);

create or replace function public.admin_sync_coach_sessions(
  sessions_payload jsonb,
  spreadsheet_id text
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  session_record record;
  synced_count integer := 0;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;

  if jsonb_typeof(sessions_payload) is distinct from 'array'
     or jsonb_array_length(sessions_payload) = 0 then
    raise exception 'No coach sessions were supplied; existing sessions were kept';
  end if;

  delete from public.community_coach_sessions as existing
  where existing.source_spreadsheet_id = spreadsheet_id
    and not exists (
      select 1
      from jsonb_array_elements(sessions_payload) as incoming(value)
      where incoming.value ->> 'source_gid' = existing.source_gid
    );

  for session_record in
    select value
    from jsonb_array_elements(sessions_payload) as incoming(value)
  loop
    insert into public.community_coach_sessions (
      source_spreadsheet_id,
      source_gid,
      source_tab_name,
      page_id,
      tab_name,
      title1_overview,
      title2_describer,
      description,
      when_value,
      when_note,
      cost_value,
      cost_note,
      coach_value,
      coach_note,
      footnote_lime,
      footnote_title,
      footnote_describer,
      sort_order,
      updated_at
    ) values (
      spreadsheet_id,
      session_record.value ->> 'source_gid',
      coalesce(session_record.value ->> 'source_tab_name', ''),
      session_record.value ->> 'page_id',
      session_record.value ->> 'tab_name',
      coalesce(session_record.value ->> 'title1_overview', ''),
      coalesce(session_record.value ->> 'title2_describer', ''),
      coalesce(session_record.value ->> 'description', ''),
      coalesce(session_record.value ->> 'when_value', ''),
      coalesce(session_record.value ->> 'when_note', ''),
      coalesce(session_record.value ->> 'cost_value', ''),
      coalesce(session_record.value ->> 'cost_note', ''),
      coalesce(session_record.value ->> 'coach_value', ''),
      coalesce(session_record.value ->> 'coach_note', ''),
      coalesce(session_record.value ->> 'footnote_lime', ''),
      coalesce(session_record.value ->> 'footnote_title', ''),
      coalesce(session_record.value ->> 'footnote_describer', ''),
      coalesce(
        case
          when (session_record.value ->> 'sort_order') ~ '^-?[0-9]+$'
            then (session_record.value ->> 'sort_order')::integer
        end,
        0
      ),
      now()
    )
    on conflict (source_spreadsheet_id, source_gid) do update
    set
      source_tab_name = excluded.source_tab_name,
      page_id = excluded.page_id,
      tab_name = excluded.tab_name,
      title1_overview = excluded.title1_overview,
      title2_describer = excluded.title2_describer,
      description = excluded.description,
      when_value = excluded.when_value,
      when_note = excluded.when_note,
      cost_value = excluded.cost_value,
      cost_note = excluded.cost_note,
      coach_value = excluded.coach_value,
      coach_note = excluded.coach_note,
      footnote_lime = excluded.footnote_lime,
      footnote_title = excluded.footnote_title,
      footnote_describer = excluded.footnote_describer,
      sort_order = excluded.sort_order,
      updated_at = now();

    synced_count := synced_count + 1;
  end loop;

  return synced_count;
end;
$$;

revoke all on function public.admin_sync_coach_sessions(jsonb, text)
  from public, anon, authenticated;
grant execute on function public.admin_sync_coach_sessions(jsonb, text)
  to authenticated;

-- ===== 053_scoped_tool_access.sql =====
-- Scoped tool access for members (migration 053).
--
-- Administrators keep full access. Other members can be granted individual
-- tools, scoped to one spreadsheet or section, without becoming admins:
--
--   tool = 'coach_sessions', scope = '<spreadsheet id>'
--
-- A grant with scope '' covers every scope of that tool. The coach
-- sessions sync function accepts administrators and holders of the
-- matching grant, and nobody else. Future tools follow the same shape:
-- one row grants one tool (optionally for one scope) to one member.
--
-- Grants are managed in the Admin panel under "Tool access"
-- (administrators only) through the functions below.

create table if not exists public.member_tool_grants (
  grant_id bigint generated always as identity primary key,
  user_id uuid not null references public.member_profiles (user_id) on delete cascade,
  tool text not null check (tool in ('coach_sessions')),
  scope text not null default '',
  granted_by uuid references public.member_profiles (user_id) on delete set null,
  created_at timestamptz not null default now(),
  constraint member_tool_grants_user_tool_scope_unique
    unique (user_id, tool, scope)
);

alter table public.member_tool_grants enable row level security;

revoke all on public.member_tool_grants from public, anon, authenticated;
grant select on public.member_tool_grants to authenticated;

drop policy if exists member_tool_grants_own_read
  on public.member_tool_grants;
create policy member_tool_grants_own_read
  on public.member_tool_grants
  for select
  to authenticated
  using (
    user_id = (select auth.uid())
    or (select public.is_member_admin())
  );

create or replace function public.has_tool_grant(
  tool_name text,
  tool_scope text default ''
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.member_tool_grants as grants
    where grants.user_id = (select auth.uid())
      and grants.tool = tool_name
      and (grants.scope = '' or grants.scope = coalesce(tool_scope, ''))
  );
$$;

revoke all on function public.has_tool_grant(text, text)
  from public, anon, authenticated;
grant execute on function public.has_tool_grant(text, text)
  to authenticated;

create or replace function public.current_member_tool_grants()
returns table (
  tool text,
  scope text
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if (select auth.uid()) is null then
    return;
  end if;

  return query
  select grants.tool, grants.scope
  from public.member_tool_grants as grants
  where grants.user_id = (select auth.uid())
  order by grants.tool, grants.scope;
end;
$$;

revoke all on function public.current_member_tool_grants()
  from public, anon, authenticated;
grant execute on function public.current_member_tool_grants()
  to authenticated;

create or replace function public.admin_list_member_tool_grants()
returns table (
  user_id uuid,
  display_name text,
  email text,
  tool text,
  scope text,
  created_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    profile.user_id,
    profile.display_name,
    account.email::text,
    grants.tool,
    grants.scope,
    grants.created_at
  from public.member_tool_grants as grants
  join public.member_profiles as profile
    on profile.user_id = grants.user_id
  join auth.users as account
    on account.id = grants.user_id
  where public.is_member_admin()
  order by profile.display_name, grants.tool, grants.scope;
$$;

revoke all on function public.admin_list_member_tool_grants()
  from public, anon, authenticated;
grant execute on function public.admin_list_member_tool_grants()
  to authenticated;

create or replace function public.admin_grant_member_tool(
  target_user_id uuid,
  tool_name text,
  tool_scope text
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

  if tool_name is distinct from 'coach_sessions' then
    raise exception 'Unknown tool: %', tool_name;
  end if;

  if not exists (
    select 1
    from public.member_profiles as profile
    where profile.user_id = target_user_id
  ) then
    raise exception 'Member not found';
  end if;

  insert into public.member_tool_grants (
    user_id,
    tool,
    scope,
    granted_by
  ) values (
    target_user_id,
    tool_name,
    coalesce(tool_scope, ''),
    (select auth.uid())
  )
  on conflict (user_id, tool, scope) do nothing;
end;
$$;

revoke all on function public.admin_grant_member_tool(uuid, text, text)
  from public, anon, authenticated;
grant execute on function public.admin_grant_member_tool(uuid, text, text)
  to authenticated;

create or replace function public.admin_revoke_member_tool(
  target_user_id uuid,
  tool_name text,
  tool_scope text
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

  delete from public.member_tool_grants as grants
  where grants.user_id = target_user_id
    and grants.tool = tool_name
    and grants.scope = coalesce(tool_scope, '');
end;
$$;

revoke all on function public.admin_revoke_member_tool(uuid, text, text)
  from public, anon, authenticated;
grant execute on function public.admin_revoke_member_tool(uuid, text, text)
  to authenticated;

-- The coach sessions sync, updated to accept tool-grant holders.
create or replace function public.admin_sync_coach_sessions(
  sessions_payload jsonb,
  spreadsheet_id text
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  session_record record;
  synced_count integer := 0;
begin
  if not (public.is_member_admin() or public.has_tool_grant('coach_sessions', spreadsheet_id)) then
    raise exception 'Coach sessions access required';
  end if;

  if jsonb_typeof(sessions_payload) is distinct from 'array'
     or jsonb_array_length(sessions_payload) = 0 then
    raise exception 'No coach sessions were supplied; existing sessions were kept';
  end if;

  delete from public.community_coach_sessions as existing
  where existing.source_spreadsheet_id = spreadsheet_id
    and not exists (
      select 1
      from jsonb_array_elements(sessions_payload) as incoming(value)
      where incoming.value ->> 'source_gid' = existing.source_gid
    );

  for session_record in
    select value
    from jsonb_array_elements(sessions_payload) as incoming(value)
  loop
    insert into public.community_coach_sessions (
      source_spreadsheet_id,
      source_gid,
      source_tab_name,
      page_id,
      tab_name,
      title1_overview,
      title2_describer,
      description,
      when_value,
      when_note,
      cost_value,
      cost_note,
      coach_value,
      coach_note,
      footnote_lime,
      footnote_title,
      footnote_describer,
      sort_order,
      updated_at
    ) values (
      spreadsheet_id,
      session_record.value ->> 'source_gid',
      coalesce(session_record.value ->> 'source_tab_name', ''),
      session_record.value ->> 'page_id',
      session_record.value ->> 'tab_name',
      coalesce(session_record.value ->> 'title1_overview', ''),
      coalesce(session_record.value ->> 'title2_describer', ''),
      coalesce(session_record.value ->> 'description', ''),
      coalesce(session_record.value ->> 'when_value', ''),
      coalesce(session_record.value ->> 'when_note', ''),
      coalesce(session_record.value ->> 'cost_value', ''),
      coalesce(session_record.value ->> 'cost_note', ''),
      coalesce(session_record.value ->> 'coach_value', ''),
      coalesce(session_record.value ->> 'coach_note', ''),
      coalesce(session_record.value ->> 'footnote_lime', ''),
      coalesce(session_record.value ->> 'footnote_title', ''),
      coalesce(session_record.value ->> 'footnote_describer', ''),
      coalesce(
        case
          when (session_record.value ->> 'sort_order') ~ '^-?[0-9]+$'
            then (session_record.value ->> 'sort_order')::integer
        end,
        0
      ),
      now()
    )
    on conflict (source_spreadsheet_id, source_gid) do update
    set
      source_tab_name = excluded.source_tab_name,
      page_id = excluded.page_id,
      tab_name = excluded.tab_name,
      title1_overview = excluded.title1_overview,
      title2_describer = excluded.title2_describer,
      description = excluded.description,
      when_value = excluded.when_value,
      when_note = excluded.when_note,
      cost_value = excluded.cost_value,
      cost_note = excluded.cost_note,
      coach_value = excluded.coach_value,
      coach_note = excluded.coach_note,
      footnote_lime = excluded.footnote_lime,
      footnote_title = excluded.footnote_title,
      footnote_describer = excluded.footnote_describer,
      sort_order = excluded.sort_order,
      updated_at = now();

    synced_count := synced_count + 1;
  end loop;

  return synced_count;
end;
$$;

revoke all on function public.admin_sync_coach_sessions(jsonb, text)
  from public, anon, authenticated;
grant execute on function public.admin_sync_coach_sessions(jsonb, text)
  to authenticated;

-- ===== 054_club_team_buckets.sql =====
-- Club buckets for team results (migration 054).
--
-- First club-layer step (see docs/club-layering.md): team results are
-- scraped for more than one club. Lee matches put points in the Lee
-- bucket; Abshot matches put points in the Abshot bucket. Combined
-- Community Points totals are unchanged (they sum every bucket).
--
--   clubs               — the clubs whose team results we hold
--                         (LeagueMaster club ids for the scraper).
--   club_player_links   — automatic player affiliation: created when a
--                         player first appears for a club, updated while
--                         they keep playing. Never manually removed.
--   team_match_stats / team_player_match_stats / competition_stats
--                       — gain club_id (the bucket). Existing rows are
--                         Lee, as before.
--
-- admin_replace_team_stats_for_competition gains a target_club_id
-- parameter; the old four-argument form is dropped. The existing
-- admin_replace_team_stats wrapper keeps working as Lee Main.

create table if not exists public.clubs (
  club_id text primary key,
  display_name text not null,
  league_master_club_id integer unique,
  created_at timestamptz not null default now()
);

insert into public.clubs (club_id, display_name, league_master_club_id) values
  ('lee', 'Lee-On-Solent', 4),
  ('abshot', 'Abshot', 9)
on conflict (club_id) do update
set
  display_name = excluded.display_name,
  league_master_club_id = excluded.league_master_club_id;

alter table public.clubs enable row level security;
revoke all on public.clubs from public, anon, authenticated;
grant select on public.clubs to anon, authenticated;

drop policy if exists clubs_public_read on public.clubs;
create policy clubs_public_read
  on public.clubs
  for select
  to anon, authenticated
  using (true);

create table if not exists public.club_player_links (
  club_id text not null references public.clubs (club_id),
  player_key text not null,
  user_id uuid references public.member_profiles (user_id) on delete set null,
  first_seen_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  primary key (club_id, player_key)
);

alter table public.club_player_links enable row level security;
revoke all on public.club_player_links from public, anon, authenticated;
grant select on public.club_player_links to authenticated;

drop policy if exists club_player_links_own_read
  on public.club_player_links;
create policy club_player_links_own_read
  on public.club_player_links
  for select
  to authenticated
  using (
    user_id = (select auth.uid())
    or (select public.is_member_admin())
  );

alter table public.team_match_stats
  add column if not exists club_id text not null default 'lee'
    references public.clubs (club_id);
alter table public.team_player_match_stats
  add column if not exists club_id text not null default 'lee'
    references public.clubs (club_id);
alter table public.competition_stats
  add column if not exists club_id text not null default 'lee'
    references public.clubs (club_id);

alter table public.team_player_match_stats
  drop constraint if exists team_player_match_stats_club_competition_season_player_fkey;
alter table public.team_player_match_stats
  drop constraint if exists team_player_match_stats_competition_season_player_fkey;
alter table public.team_player_match_stats
  drop constraint if exists team_player_match_stats_pkey;
alter table public.team_match_stats
  drop constraint if exists team_match_stats_pkey;

alter table public.team_match_stats
  add primary key (club_id, competition_id, season, source_player_id);
alter table public.team_player_match_stats
  add primary key (club_id, competition_id, season, source_player_id, fixture_id);
alter table public.team_player_match_stats
  add constraint team_player_match_stats_club_competition_season_player_fkey
  foreign key (club_id, competition_id, season, source_player_id)
  references public.team_match_stats (club_id, competition_id, season, source_player_id)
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
  stats.competition_id,
  stats.club_id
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
  match_stats.competition_id,
  match_stats.club_id
from public.team_player_match_stats as match_stats
join public.team_match_stats as team_stats
  on team_stats.club_id = match_stats.club_id
  and team_stats.competition_id = match_stats.competition_id
  and team_stats.season = match_stats.season
  and team_stats.source_player_id = match_stats.source_player_id
left join public.member_profiles as member
  on member.player_key = team_stats.player_key;

-- Existing players are affiliated with Lee, the club they played for.
insert into public.club_player_links (
  club_id,
  player_key,
  user_id,
  first_seen_at,
  last_seen_at
)
select
  'lee',
  known.player_key,
  profile.user_id,
  now(),
  now()
from (
  select player_key from public.competition_stats
  union
  select player_key from public.team_match_stats
) as known
left join public.member_profiles as profile
  on profile.player_key = known.player_key
on conflict (club_id, player_key) do nothing;

-- The Lee-only wrapper depends on the old four-argument function, so
-- it must be dropped first; it is recreated below with the new call.
drop function if exists public.admin_replace_team_stats(text, jsonb, jsonb);
drop function if exists public.admin_replace_team_stats_for_competition(text, text, jsonb, jsonb);


create or replace function public.admin_replace_team_stats_for_competition(
  target_club_id text,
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
  if target_club_id is null or not exists (
    select 1 from public.clubs where club_id = target_club_id
  ) then
    raise exception 'Team stats club is invalid';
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
  where club_id = target_club_id
    and competition_id = target_competition
    and season = target_season;

  delete from public.team_match_stats
  where club_id = target_club_id
    and competition_id = target_competition
    and season = target_season;

  insert into public.team_match_stats (
    club_id,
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
    target_club_id,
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
    club_id,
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
    target_club_id,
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
      on previous_match.club_id = current_match.club_id
      and previous_match.competition_id = current_match.competition_id
      and previous_match.season = current_match.season
      and previous_match.source_player_id = current_match.source_player_id
      and previous_match.fixture_id = current_match.fixture_id
    where current_match.club_id = target_club_id
      and current_match.competition_id = target_competition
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
      on team.club_id = changed.club_id
      and team.competition_id = changed.competition_id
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
        'club_id', target_club_id,
        'season', target_season,
        'team_matches', updates.match_updates
      )
    )
  from player_updates as updates
  where jsonb_array_length(updates.match_updates) > 0;

  insert into public.club_player_links (
    club_id,
    player_key,
    user_id,
    first_seen_at,
    last_seen_at
  )
  select
    target_club_id,
    imported.player_key,
    profile.user_id,
    now(),
    now()
  from jsonb_to_recordset(team_rows) as imported(player_key text)
  left join lateral (
    select member.user_id
    from public.member_profiles as member
    where member.player_key = imported.player_key
    order by member.display_name nulls last
    limit 1
  ) as profile on true
  on conflict (club_id, player_key) do update
  set
    last_seen_at = now(),
    user_id = coalesce(public.club_player_links.user_id, excluded.user_id);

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
    'lee',
    'main',
    target_season,
    team_rows,
    match_rows
  );
$$;

revoke all on function public.admin_replace_team_stats_for_competition(text, text, text, jsonb, jsonb)
  from public, anon, authenticated;
grant execute on function public.admin_replace_team_stats_for_competition(text, text, text, jsonb, jsonb)
  to authenticated;
revoke all on function public.admin_replace_team_stats(text, jsonb, jsonb)
  from public, anon, authenticated;
grant execute on function public.admin_replace_team_stats(text, jsonb, jsonb)
  to authenticated;

-- Points rebuild with club buckets for team competitions (from
-- migration 049, changed only in the team-stats insert): Lee team
-- matches rebuild into Lee-bucket competition_stats rows and Abshot
-- matches into Abshot-bucket rows. Combined player summaries are
-- unchanged: they sum every bucket.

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
    club_id,
    competition,
    season,
    points,
    details
  )
  select
    player.player_key,
    player.player_name,
    player.club_id,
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
    on player.club_id = match_stats.club_id
    and player.competition_id = match_stats.competition_id
    and player.season = match_stats.season
    and player.source_player_id = match_stats.source_player_id
  cross join lateral (
    select rules #> array['competitions', 'teams'] as team_rules
  ) as configured
  group by
    player.club_id,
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
  where coalesce(current.total_points, 0) > coalesce(old.total_points, 0)
     or (
       old.level is not null
       and current.level is not null
       and current.level > old.level
     )
     or exists (
       select 1
       from jsonb_array_elements(
         coalesce(events.changed_competitions, '[]'::jsonb)
       ) as event(value)
       where coalesce((event.value ->> 'points_gained')::numeric, 0) > 0
     );

  return updated_players;
end;
$$;

-- ===== 055_team_results_with_points_only.sql =====
-- Team matches report through the Community Points change (migration 055).
--
-- A team import used to produce two reports for the same match: its own
-- "Team results updated" report, and then the Community Points report from the
-- points rebuild. Team matches now report only through the points change:
--
--   * a team activity no longer creates a progress message at all, and
--   * the Community Points message for a team competition carries the match
--     that caused the points, so the overview can say which match it was.
--
-- Existing messages are left alone; this only changes new activity.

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
  competition_value text;
  season_value text;
  team_match_value jsonb;
  team_season_value text;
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

      -- Team results have no report of their own; the points change reports
      -- the match instead.
      if jsonb_typeof(event_value -> 'team_matches') = 'array'
         and jsonb_array_length(event_value -> 'team_matches') > 0 then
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

      if event_value ->> 'title_id' is not null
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
        competition_value := event_value ->> 'competition';
        team_match_value := null;
        team_season_value := null;

        -- The points record does not name the match, so carry the newest
        -- match from the team result saved just before this points rebuild.
        -- The import saves its team activity first, then recalculates points.
        if competition_value in ('teams', 'ladies_teams', 'racketball_teams') then
          select
            match_value,
            team_event.value ->> 'season'
          into team_match_value, team_season_value
          from public.stats_activity as team_activity
          cross join lateral jsonb_array_elements(
            case
              when jsonb_typeof(team_activity.changed_competitions) = 'array'
                then team_activity.changed_competitions
              else '[]'::jsonb
            end
          ) as team_event(value)
          cross join lateral jsonb_array_elements(
            case
              when jsonb_typeof(team_event.value -> 'team_matches') = 'array'
                then team_event.value -> 'team_matches'
              else '[]'::jsonb
            end
          ) as match_table(match_value)
          where team_activity.player_key = activity.player_key
            and team_event.value ->> 'competition' = competition_value
            and team_activity.created_at
              between activity.created_at - interval '30 minutes'
              and activity.created_at
            and (match_table.match_value ->> 'played_on')
              ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
          order by
            (match_table.match_value ->> 'played_on')::date desc,
            team_activity.created_at desc,
            team_activity.activity_id desc
          limit 1;

          if team_match_value is not null then
            team_match_value := jsonb_build_array(
              team_match_value
                || jsonb_build_object('season', team_season_value)
            );
          end if;
        end if;

        season_value := coalesce(
          event_value ->> 'season',
          team_season_value
        );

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
          'points',
          activity.player_key,
          competition_value,
          season_value,
          entry_points,
          entry_previous_points,
          entry_new_points,
          previous_rank_value,
          new_rank_value,
          previous_level_value,
          new_level_value,
          team_match_value,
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

-- Stats overview: pass the match carried by the points message through to the
-- page, so a team points row can name the match. Old points messages have no
-- match and return null.
create or replace function public.community_stats_overview_activity(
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
  if (select auth.uid()) is null then
    raise exception 'Sign in is required to view progress history';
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
              'new_points', message.new_points,
              'matches', message.team_matches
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

revoke all on function public.community_stats_overview_activity(integer, integer)
  from public, anon, authenticated;
grant execute on function public.community_stats_overview_activity(integer, integer)
  to authenticated;

-- ===== 056_player_feed_team_points.sql =====
-- Player Feed: team matches report through the points change (migration 056).
--
-- Migration 055 stopped team imports creating their own feed report and made
-- the Community Points message carry the match that earned the points. The
-- feed now needs that match so it can say who the player faced:
--
--   * points events carry their team match (as `team_matches`), and
--   * every event carries its `kind`, so a points report on a team
--     competition is not mistaken for the old "team results" report.
--
-- The opponent's player key is filled in where their name matches a player
-- in the directory, so the feed can link the opponent to their profile. The
-- page falls back to the player's own profile when no key is found, as the
-- Stats overview does.

create or replace function public.community_player_progress_activity(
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
declare
  resolved_player_key text;
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required to view player activity';
  end if;

  resolved_player_key := public.community_resolve_player_key(target_player_key);

  if not exists (
    select 1
    from public.competition_stats as stats
    where public.community_resolve_player_key(stats.player_key)
      = resolved_player_key
  ) and not exists (
    select 1
    from public.team_match_stats as team
    where public.community_resolve_player_key(team.player_key)
      = resolved_player_key
  ) then
    raise exception 'Player profile not found';
  end if;

  if exists (
    select 1
    from public.member_profiles as profile
    where public.community_resolve_player_key(profile.player_key)
        = resolved_player_key
      and not profile.share_competition_stats
  ) then
    raise exception 'This player profile is not available';
  end if;

  return query
  with opponent_keys as (
    select
      lower(btrim(candidate.player_name)) as name_key,
      min(candidate.player_key) as player_key
    from public.member_leaderboard as candidate
    where candidate.player_name is not null
      and candidate.player_name <> 'Anonymous player'
      and candidate.player_key is not null
    group by lower(btrim(candidate.player_name))
  ),
  grouped_activities as (
    select
      message.source_activity_id,
      min(message.created_at) as created_at
    from public.community_progress_messages as message
    where public.community_resolve_player_key(message.player_key)
      = resolved_player_key
    group by message.source_activity_id
    order by min(message.created_at) desc, message.source_activity_id desc
    limit case when include_all_history then null else 5 end
  ),
  enriched_messages as (
    select
      message.*,
      enriched.enriched_team_matches
    from public.community_progress_messages as message
    left join lateral (
      select jsonb_agg(
        match_table.match_value
          || jsonb_build_object('opponent_key', opponent.player_key)
      ) as enriched_team_matches
      from jsonb_array_elements(
        coalesce(message.team_matches, '[]'::jsonb)
      ) as match_table(match_value)
      left join opponent_keys as opponent
        on opponent.name_key
          = lower(btrim(match_table.match_value ->> 'opponent_name'))
    ) as enriched on true
  )
  select
    grouped.source_activity_id,
    'stats_update',
    case when activity.points_gained > 0 then activity.points_gained end,
    activity.previous_points,
    activity.new_points,
    coalesce(
      activity.previous_rank,
      case when activity.activity_type = 'rank_change' then activity.previous_value end
    ),
    coalesce(
      activity.new_rank,
      case when activity.activity_type = 'rank_change' then activity.new_value end
    ),
    coalesce(
      activity.previous_level,
      case when activity.activity_type = 'level_up' then activity.previous_value end
    ),
    coalesce(
      activity.new_level,
      case when activity.activity_type = 'level_up' then activity.new_value end
    ),
    coalesce(
      jsonb_agg(
        case message.kind
          when 'team' then jsonb_build_object(
            'kind', 'team',
            'competition', message.competition,
            'season', message.season,
            'team_matches', message.team_matches
          )
          when 'title' then jsonb_build_object(
            'kind', 'title',
            'competition', coalesce(message.competition, 'titles'),
            'title_id', message.title_id,
            'title', message.title,
            'rank', message.title_rank,
            'points_gained', message.title_points
          )
          when 'points' then jsonb_build_object(
            'kind', 'points',
            'competition', message.competition,
            'season', message.season,
            'previous_points', message.previous_points,
            'new_points', message.new_points,
            'points_gained', message.points_gained,
            'team_matches', message.enriched_team_matches
          )
        end
        order by message.source_event_index, message.message_id
      ) filter (
        where message.kind in ('points', 'team', 'title')
          and not (message.kind = 'points' and message.source_event_index = -2)
      ),
      '[]'::jsonb
    ),
    activity.created_at
  from grouped_activities as grouped
  join public.stats_activity as activity
    on activity.activity_id = grouped.source_activity_id
  join enriched_messages as message
    on message.source_activity_id = grouped.source_activity_id
  group by
    grouped.source_activity_id,
    grouped.created_at,
    activity.activity_type,
    activity.points_gained,
    activity.previous_points,
    activity.new_points,
    activity.previous_rank,
    activity.new_rank,
    activity.previous_level,
    activity.new_level,
    activity.previous_value,
    activity.new_value,
    activity.created_at
  order by grouped.created_at desc, grouped.source_activity_id desc;
end;
$$;

revoke all on function public.community_player_progress_activity(text, boolean)
  from public, anon, authenticated;
grant execute on function public.community_player_progress_activity(text, boolean)
  to authenticated;

-- ===== 057_backfill_team_points_matches.sql =====
-- Backfill the match onto older team points reports (migration 057).
--
-- Migration 055 made new Community Points messages for team competitions
-- carry the match that earned the points, but points messages created
-- before it have no match stored, so the player feed cannot show who the
-- player faced for those entries (the Stats overview still can, by pairing
-- the old separate team report on screen).
--
-- This copies the newest match from the team activity saved just before
-- each such points message, using the same rule as migration 055. It only
-- touches points messages that have no match yet.

with matched as (
  select
    message.message_id,
    jsonb_build_array(
      match_table.match_value
        || jsonb_build_object('season', team_event.value ->> 'season')
    ) as match_array,
    team_event.value ->> 'season' as season,
    row_number() over (
      partition by message.message_id
      order by
        (match_table.match_value ->> 'played_on')::date desc,
        team_activity.created_at desc,
        team_activity.activity_id desc,
        match_table.match_value::text desc
    ) as match_rank
  from public.community_progress_messages as message
  join public.stats_activity as team_activity
    on public.community_resolve_player_key(team_activity.player_key)
        = public.community_resolve_player_key(message.player_key)
    and team_activity.created_at
      between message.created_at - interval '30 minutes'
      and message.created_at
  cross join lateral jsonb_array_elements(
    case
      when jsonb_typeof(team_activity.changed_competitions) = 'array'
        then team_activity.changed_competitions
      else '[]'::jsonb
    end
  ) as team_event(value)
  cross join lateral jsonb_array_elements(
    case
      when jsonb_typeof(team_event.value -> 'team_matches') = 'array'
        then team_event.value -> 'team_matches'
      else '[]'::jsonb
    end
  ) as match_table(match_value)
  where message.kind = 'points'
    and message.competition in ('teams', 'ladies_teams', 'racketball_teams')
    and (
      message.team_matches is null
      or jsonb_typeof(message.team_matches) <> 'array'
      or jsonb_array_length(message.team_matches) = 0
    )
    and team_event.value ->> 'competition' = message.competition
    and (match_table.match_value ->> 'played_on')
      ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
)
update public.community_progress_messages as message
set
  team_matches = matched.match_array,
  season = coalesce(message.season, matched.season)
from matched
where matched.match_rank = 1
  and message.message_id = matched.message_id;

-- ===== 058_player_title_defaults.sql =====
-- Default titles for player profiles (migration 058).
--
-- A player profile with no linked member account has nobody to choose a
-- title, so it now shows the highest ranked title it has unlocked, or
-- Community Member when it has none. Once a profile is linked, the chosen
-- title (member_profiles.selected_title_id) is authoritative and new
-- unlocks do not change it until the member chooses again in My Account.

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
  linked_profile record;
  linked_found boolean := false;
  chosen_title text;
  chosen_rank integer;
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

  -- Linked profiles show the title the member chose; it sticks until they
  -- change it in My Account.
  for linked_profile in
    select profile.user_id, profile.role, profile.selected_title_id
    from public.member_profiles as profile
    where public.community_resolve_player_key(profile.player_key) = resolved_key
  loop
    linked_found := true;

    if linked_profile.selected_title_id is null then
      continue;
    end if;

    select catalog.title, catalog.rank
    into chosen_title, chosen_rank
    from public.community_titles as catalog
    where catalog.title_id = linked_profile.selected_title_id
      and (
        linked_profile.role = 'admin'
        or exists (
          select 1
          from public.community_title_awards as award
          where award.user_id = linked_profile.user_id
            and award.title_id = catalog.title_id
        )
      )
    limit 1;

    if chosen_title is not null then
      exit;
    end if;
  end loop;

  if chosen_title is not null then
    return query select chosen_title, chosen_rank;
    return;
  end if;

  if linked_found then
    return;
  end if;

  -- Unlinked profiles default to the highest ranked title they have
  -- unlocked (lowest rank number), falling back to Community Member.
  select catalog.title, catalog.rank
  into chosen_title, chosen_rank
  from public.community_title_awards as award
  join public.community_titles as catalog
    on catalog.title_id = award.title_id
  where award.player_key is not null
    and public.community_resolve_player_key(award.player_key) = resolved_key
  order by catalog.rank asc, catalog.title asc
  limit 1;

  if chosen_title is not null then
    return query select chosen_title, chosen_rank;
    return;
  end if;

  return query
  select catalog.title, catalog.rank
  from public.community_titles as catalog
  where lower(btrim(catalog.title)) in ('community member', 'first community member')
     or catalog.title_id = 'community-member'
  order by
    (lower(btrim(catalog.title)) in ('community member', 'first community member')) desc,
    (catalog.title_id = 'community-member') desc,
    catalog.rank asc,
    catalog.title asc
  limit 1;
end;
$$;

revoke all on function public.community_player_selected_title(text)
  from public, anon, authenticated;
grant execute on function public.community_player_selected_title(text)
  to authenticated;

-- ===== 059_competition_buckets.sql =====
-- Competition points buckets (migration 059).
--
-- Every result's points belong to exactly one bucket: a club (`lee`,
-- `abshot`) or `general` for cross-club and site points. Team competitions
-- already attribute by the club of the team played for (migration 054).
-- The other competitions take their bucket from the Competitions tab of
-- the rules spreadsheet ("Update rules spreadsheet" stores it in the
-- rules as competitions.<id>.bucket):
--
--   Wednesday Handicap  general     Junior Handicap   lee
--   SLTC                general     Racketball Night  lee
--                                 Box Leagues       lee
--                                 Generation Cup    lee
--
-- Titles and other site points are not on that tab and go to `general`:
-- the club_id default on competition_stats becomes `general`, so inserts
-- that do not name a bucket (title awards) land there.
--
-- Changing a bucket on the sheet and re-running the rules sync plus a
-- stats refresh rewrites that competition's rows into the new bucket.
-- Combined totals are unchanged (they sum every bucket).

insert into public.clubs (club_id, display_name, league_master_club_id) values
  ('general', 'General', null)
on conflict (club_id) do update
set display_name = excluded.display_name;

update public.competition_stats
set club_id = 'general'
where competition in ('peteroberts', 'sltc', 'titles');

alter table public.competition_stats
  alter column club_id set default 'general';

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

  -- Buckets come from the Competitions tab. A missing bucket falls back to
  -- the built-in defaults below; anything present must be a real bucket.
  if exists (
    select 1
    from unnest(array[
      'peteroberts',
      'juniorclubnight',
      'sltc',
      'racketballclubnight',
      'boxleagues',
      'generationcup'
    ]) as required(competition)
    where coalesce(
      nullif(rules_payload #>> array['competitions', required.competition, 'bucket'], ''),
      case required.competition
        when 'peteroberts' then 'general'
        when 'sltc' then 'general'
        else 'lee'
      end
    ) not in ('lee', 'abshot', 'general')
  ) then
    raise exception 'A competition bucket in the rules is invalid';
  end if;

  if coalesce(
    nullif(rules_payload #>> array['competitions', 'teams', 'bucket'], ''),
    'dynamic'
  ) not in ('lee', 'abshot', 'general', 'dynamic') then
    raise exception 'The Teams bucket in the rules is invalid';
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
    club_id,
    competition,
    season,
    points,
    details
  )
  select
    imported.player_key,
    imported.player_name,
    case imported.competition
      -- Rewritten by the points rebuild from the club actually played
      -- for; the placeholder is replaced there.
      when 'teams' then 'lee'
      when 'ladies_teams' then 'lee'
      when 'racketball_teams' then 'lee'
      when 'peteroberts' then coalesce(
        nullif(rules_payload #>> array['competitions', 'peteroberts', 'bucket'], ''),
        'general'
      )
      when 'juniorclubnight' then coalesce(
        nullif(rules_payload #>> array['competitions', 'juniorclubnight', 'bucket'], ''),
        'lee'
      )
      when 'sltc' then coalesce(
        nullif(rules_payload #>> array['competitions', 'sltc', 'bucket'], ''),
        'general'
      )
      when 'racketballclubnight' then coalesce(
        nullif(rules_payload #>> array['competitions', 'racketballclubnight', 'bucket'], ''),
        'lee'
      )
      when 'boxleagues' then coalesce(
        nullif(rules_payload #>> array['competitions', 'boxleagues', 'bucket'], ''),
        'lee'
      )
      when 'generationcup' then coalesce(
        nullif(rules_payload #>> array['competitions', 'generationcup', 'bucket'], ''),
        'lee'
      )
      else 'general'
    end,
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

revoke all on function public.admin_import_community_points(jsonb, jsonb)
  from public, anon, authenticated;
grant execute on function public.admin_import_community_points(jsonb, jsonb)
  to authenticated;

-- ===== 060_competition_stats_club.sql =====
-- Expose the points bucket on the competition stats view (migration 060).
--
-- member_competition_stats (migration 046) gains club_id, appended last so
-- existing columns keep their positions. The player profile uses it to show
-- the clubs a player has actually scored points for: `lee` and/or `abshot`
-- when their points in that bucket are above zero. `general` points alone
-- register no club.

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
  stats.id as result_id,
  stats.club_id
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

-- ===== 061_wednesday_handicap_eras.sql =====
-- Wednesday Handicap eras (migration 061).
--
-- The Wednesday Handicap was played at Alverstoke before 2022 and its
-- Competitions tab rows now say so: seasons starting before 2022 take the
-- `alverstoke` bucket, 2022 onwards takes the bucket on the sheet
-- (`general` today). The split is stored in the rules as
-- competitions.peteroberts.bucket_before_2022 by the rules sync.
--
-- Existing pre-2022 Wednesday Handicap rows are moved to the Alverstoke
-- bucket here; future stats refreshes rewrite them from the sheet.

insert into public.clubs (club_id, display_name, league_master_club_id) values
  ('alverstoke', 'Alverstoke', null)
on conflict (club_id) do update
set display_name = excluded.display_name;

update public.competition_stats
set club_id = 'alverstoke'
where competition = 'peteroberts'
  and season ~ '^[0-9]{4}/'
  and substring(season from 1 for 4)::integer < 2022;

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

  -- Buckets come from the Competitions tab. A missing bucket falls back to
  -- the built-in defaults below; anything present must be a real bucket.
  if exists (
    select 1
    from unnest(array[
      'peteroberts',
      'juniorclubnight',
      'sltc',
      'racketballclubnight',
      'boxleagues',
      'generationcup'
    ]) as required(competition)
    where coalesce(
      nullif(rules_payload #>> array['competitions', required.competition, 'bucket'], ''),
      case required.competition
        when 'peteroberts' then 'general'
        when 'sltc' then 'general'
        else 'lee'
      end
    ) not in ('lee', 'abshot', 'alverstoke', 'general')
  ) then
    raise exception 'A competition bucket in the rules is invalid';
  end if;

  if coalesce(
    nullif(rules_payload #>> array['competitions', 'peteroberts', 'bucket_before_2022'], ''),
    'alverstoke'
  ) not in ('lee', 'abshot', 'alverstoke', 'general') then
    raise exception 'The pre-2022 Wednesday Handicap bucket in the rules is invalid';
  end if;

  if coalesce(
    nullif(rules_payload #>> array['competitions', 'teams', 'bucket'], ''),
    'dynamic'
  ) not in ('lee', 'abshot', 'alverstoke', 'general', 'dynamic') then
    raise exception 'The Teams bucket in the rules is invalid';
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
    club_id,
    competition,
    season,
    points,
    details
  )
  select
    imported.player_key,
    imported.player_name,
    case imported.competition
      -- Rewritten by the points rebuild from the club actually played
      -- for; the placeholder is replaced there.
      when 'teams' then 'lee'
      when 'ladies_teams' then 'lee'
      when 'racketball_teams' then 'lee'
      when 'peteroberts' then
        case
          when imported.season ~ '^[0-9]{4}/'
            and substring(imported.season from 1 for 4)::integer < 2022
            then coalesce(
              nullif(rules_payload #>> array['competitions', 'peteroberts', 'bucket_before_2022'], ''),
              'alverstoke'
            )
          else coalesce(
            nullif(rules_payload #>> array['competitions', 'peteroberts', 'bucket'], ''),
            'general'
          )
        end
      when 'juniorclubnight' then coalesce(
        nullif(rules_payload #>> array['competitions', 'juniorclubnight', 'bucket'], ''),
        'lee'
      )
      when 'sltc' then coalesce(
        nullif(rules_payload #>> array['competitions', 'sltc', 'bucket'], ''),
        'general'
      )
      when 'racketballclubnight' then coalesce(
        nullif(rules_payload #>> array['competitions', 'racketballclubnight', 'bucket'], ''),
        'lee'
      )
      when 'boxleagues' then coalesce(
        nullif(rules_payload #>> array['competitions', 'boxleagues', 'bucket'], ''),
        'lee'
      )
      when 'generationcup' then coalesce(
        nullif(rules_payload #>> array['competitions', 'generationcup', 'bucket'], ''),
        'lee'
      )
      else 'general'
    end,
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

revoke all on function public.admin_import_community_points(jsonb, jsonb)
  from public, anon, authenticated;
grant execute on function public.admin_import_community_points(jsonb, jsonb)
  to authenticated;

-- ===== 062_overview_event_clubs.sql =====
-- Overview events carry their points bucket (migration 062).
--
-- Each event in community_stats_overview_activity gains a `club_id`: the
-- bucket its points belong to. Team events take it from the club named in
-- the match; points events take it from the match they carry, else from
-- the competition's bucket in the saved rules (Competitions tab), with
-- the pre-2022 Wednesday Handicap going to Alverstoke. Title events are
-- General. Events whose bucket cannot be told (old team points messages
-- with no match stored) return null.
--
-- This lets the Stats overview filter activity by club dynamically:
-- adding a club row makes it appear in the filter, and changing a bucket
-- on the Competitions tab flows through the saved rules.

create or replace function public.community_stats_overview_activity(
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
  if (select auth.uid()) is null then
    raise exception 'Sign in is required to view progress history';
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
  enriched_messages as (
    select
      message.*,
      case message.kind
        when 'title' then 'general'
        when 'team' then (
          select club.club_id
          from public.clubs as club
          where club.club_id <> 'general'
            and coalesce(message.team_matches -> 0 ->> 'team_name', '')
              ilike club.display_name || '%'
          order by length(club.display_name) desc
          limit 1
        )
        when 'points' then coalesce(
          (
            select club.club_id
            from public.clubs as club
            where club.club_id <> 'general'
              and coalesce(message.team_matches -> 0 ->> 'team_name', '')
                ilike club.display_name || '%'
            order by length(club.display_name) desc
            limit 1
          ),
          case
            when message.competition in ('teams', 'ladies_teams', 'racketball_teams') then null
            when message.competition = 'peteroberts'
              and message.season ~ '^[0-9]{4}/'
              and substring(message.season from 1 for 4)::integer < 2022
              then coalesce(
                nullif(rules_value.rules #>> array['competitions', 'peteroberts', 'bucket_before_2022'], ''),
                'alverstoke'
              )
            when message.competition = 'titles' then 'general'
            else nullif(
              rules_value.rules #>> array['competitions', message.competition, 'bucket'],
              ''
            )
          end
        )
      end as club_id
    from public.community_progress_messages as message
    left join lateral (
      select rules
      from public.community_points_rules
      where singleton = true
    ) as rules_value on true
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
              'club_id', message.club_id,
              'matches', message.team_matches
            )
            when 'title' then jsonb_build_object(
              'kind', 'title',
              'title_id', message.title_id,
              'title', message.title,
              'rank', message.title_rank,
              'points_gained', message.title_points,
              'club_id', message.club_id
            )
            when 'points' then jsonb_build_object(
              'kind', 'points',
              'competition', message.competition,
              'season', message.season,
              'points_gained', message.points_gained,
              'previous_points', message.previous_points,
              'new_points', message.new_points,
              'club_id', message.club_id,
              'matches', message.team_matches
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
    join enriched_messages as message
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

revoke all on function public.community_stats_overview_activity(integer, integer)
  from public, anon, authenticated;
grant execute on function public.community_stats_overview_activity(integer, integer)
  to authenticated;

-- ===== 063_overview_player_clubs.sql =====
-- Overview rows carry the player's clubs (migration 063).
--
-- The club filter on the Stats overview is by the player's own club tags
-- (the same tags the profile Clubs box shows): every club bucket in which
-- the player has scored points. A player tagged with two clubs appears
-- under both for all of their entries, titles included. There is no
-- General option: General is a points bucket, not a club a player belongs
-- to. Each row gains `player_clubs` (club ids with points above zero).

drop function if exists public.community_stats_overview_activity(integer, integer);

create function public.community_stats_overview_activity(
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
  player_clubs text[],
  total_count bigint
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required to view progress history';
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
  enriched_messages as (
    select
      message.*,
      case message.kind
        when 'title' then 'general'
        when 'team' then (
          select club.club_id
          from public.clubs as club
          where club.club_id <> 'general'
            and coalesce(message.team_matches -> 0 ->> 'team_name', '')
              ilike club.display_name || '%'
          order by length(club.display_name) desc
          limit 1
        )
        when 'points' then coalesce(
          (
            select club.club_id
            from public.clubs as club
            where club.club_id <> 'general'
              and coalesce(message.team_matches -> 0 ->> 'team_name', '')
                ilike club.display_name || '%'
            order by length(club.display_name) desc
            limit 1
          ),
          case
            when message.competition in ('teams', 'ladies_teams', 'racketball_teams') then null
            when message.competition = 'peteroberts'
              and message.season ~ '^[0-9]{4}/'
              and substring(message.season from 1 for 4)::integer < 2022
              then coalesce(
                nullif(rules_value.rules #>> array['competitions', 'peteroberts', 'bucket_before_2022'], ''),
                'alverstoke'
              )
            when message.competition = 'titles' then 'general'
            else nullif(
              rules_value.rules #>> array['competitions', message.competition, 'bucket'],
              ''
            )
          end
        )
      end as club_id
    from public.community_progress_messages as message
    left join lateral (
      select rules
      from public.community_points_rules
      where singleton = true
    ) as rules_value on true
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
              'club_id', message.club_id,
              'matches', message.team_matches
            )
            when 'title' then jsonb_build_object(
              'kind', 'title',
              'title_id', message.title_id,
              'title', message.title,
              'rank', message.title_rank,
              'points_gained', message.title_points,
              'club_id', message.club_id
            )
            when 'points' then jsonb_build_object(
              'kind', 'points',
              'competition', message.competition,
              'season', message.season,
              'points_gained', message.points_gained,
              'previous_points', message.previous_points,
              'new_points', message.new_points,
              'club_id', message.club_id,
              'matches', message.team_matches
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
    join enriched_messages as message
      on message.source_activity_id = activity.source_activity_id
    group by activity.source_activity_id, activity.created_at
  ),
  player_clubs as (
    select
      clubs_by_player.resolved_player_key,
      array_agg(clubs_by_player.club_id) as clubs
    from (
      select
        public.community_resolve_player_key(stats.player_key) as resolved_player_key,
        stats.club_id
      from public.competition_stats as stats
      join (
        select distinct resolved_player_key
        from grouped
      ) as present
        on public.community_resolve_player_key(stats.player_key)
          = present.resolved_player_key
      where stats.club_id <> 'general'
      group by
        public.community_resolve_player_key(stats.player_key),
        stats.club_id
      having sum(coalesce(stats.points, 0)) > 0
    ) as clubs_by_player
    group by clubs_by_player.resolved_player_key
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
    player_clubs.clubs,
    totals.progress_count
  from grouped
  cross join totals
  left join player_clubs
    on player_clubs.resolved_player_key = grouped.resolved_player_key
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

revoke all on function public.community_stats_overview_activity(integer, integer)
  from public, anon, authenticated;
grant execute on function public.community_stats_overview_activity(integer, integer)
  to authenticated;

-- ===== 064_generic_points_formula.sql =====
-- Generic weighted-fields points formula (migration 064).
--
-- Competitions whose points are a weighted sum of result fields plus the
-- season place bonus now declare that sum in the saved rules as
-- competitions.<id>.weighted_fields: { "<details field>": "<rule name>" }.
-- The rules sync fills it in for peteroberts, juniorclubnight, sltc,
-- racketballclubnight and generationcup; the maths is term-for-term the
-- old per-competition branches, which remain as fallback for saved rules
-- without descriptors. Box Leagues keeps its bespoke branch (highest-box
-- bonus lookup), as do team competitions (rebuilt separately).
--
-- A future competition with the same shape needs only a weighted_fields
-- descriptor in the rules plus a registry/bucket entry, with no new SQL.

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
  field_entry record;
begin
  if jsonb_typeof(rule_set -> 'weighted_fields') = 'object' then
    for field_entry in
      select entries.key as field_name, entries.value as rule_name
      from jsonb_each_text(rule_set -> 'weighted_fields') as entries
    loop
      result_points := result_points
        + public.community_points_json_number(details, field_entry.field_name)
          * public.community_points_json_number(rule_set, field_entry.rule_name);
    end loop;
    result_points := result_points
      + public.community_points_place_bonus(rules, competition_key, place);
  elsif competition_key = 'peteroberts' then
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

revoke all on function public.community_points_for_result(text, jsonb, jsonb)
  from public, anon, authenticated;
