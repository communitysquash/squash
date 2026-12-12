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
