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
