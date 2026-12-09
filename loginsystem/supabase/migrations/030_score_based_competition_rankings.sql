-- Calculate tournament standings from competition-specific scores, not sheet places.
-- Community Points calculations continue to use the imported spreadsheet data unchanged.

create or replace function public.competition_ranking_score(
  competition_id text,
  result_details jsonb
)
returns numeric
language sql
immutable
set search_path = ''
as $$
  select case
    when competition_id in ('boxleagues', 'sltc')
      and result_details ->> 'points' ~ '^-?[0-9]+(\.[0-9]+)?$'
      then (result_details ->> 'points')::numeric
    when result_details ->> 'score' ~ '^-?[0-9]+(\.[0-9]+)?$'
      then (result_details ->> 'score')::numeric
    else 0
  end;
$$;

revoke all on function public.competition_ranking_score(text, jsonb)
  from public, anon, authenticated;
grant execute on function public.competition_ranking_score(text, jsonb)
  to authenticated;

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
  all_time_rankings.all_time_rank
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

drop function public.my_competition_neighborhoods();
create function public.my_competition_neighborhoods()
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
      sum(public.competition_ranking_score(stats.competition, stats.details)) as score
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
        order by score desc
      ) as season_rank
    from season_scores
  ),
  all_time_scores as (
    select
      stats.player_key,
      stats.competition,
      sum(public.competition_ranking_score(stats.competition, stats.details)) as score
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
        order by score desc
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

-- Old event snapshots used sheet places as season ranks. They cannot be
-- reconstructed from the current tables, so stop presenting those values.
update public.stats_activity as activity
set changed_competitions = (
  select coalesce(
    jsonb_agg(
      event.value || jsonb_build_object(
        'previous_rank', null,
        'new_rank', null
      )
      order by event.ordinality
    ),
    '[]'::jsonb
  )
  from jsonb_array_elements(activity.changed_competitions)
    with ordinality as event(value, ordinality)
)
where jsonb_typeof(activity.changed_competitions) = 'array';

-- Wrap the existing importer to compare score-derived season and all-time ranks.
alter function public.admin_replace_competition_data(jsonb, jsonb)
  rename to admin_replace_competition_data_before_030;

revoke all on function public.admin_replace_competition_data_before_030(jsonb, jsonb)
  from public, anon, authenticated;

create function public.admin_replace_competition_data(
  stat_rows jsonb,
  summary_rows jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  last_activity_id bigint;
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

  select coalesce(max(activity.activity_id), 0)
  into last_activity_id
  from public.stats_activity as activity;

  create temporary table score_rankings_previous_season
  on commit drop
  as
  with scores as (
    select
      stats.player_key,
      stats.competition,
      stats.season,
      sum(public.competition_ranking_score(stats.competition, stats.details)) as score
    from public.competition_stats as stats
    group by stats.player_key, stats.competition, stats.season
  )
  select
    player_key,
    competition,
    season,
    rank() over (
      partition by competition, season
      order by score desc
    )::integer as rank_position
  from scores;

  create temporary table score_rankings_previous_all_time
  on commit drop
  as
  with scores as (
    select
      stats.player_key,
      stats.competition,
      sum(public.competition_ranking_score(stats.competition, stats.details)) as score
    from public.competition_stats as stats
    group by stats.player_key, stats.competition
  )
  select
    player_key,
    competition,
    rank() over (
      partition by competition
      order by score desc
    )::integer as rank_position
  from scores;

  perform public.admin_replace_competition_data_before_030(
    stat_rows,
    summary_rows
  );

  create temporary table score_rankings_current_season
  on commit drop
  as
  with scores as (
    select
      stats.player_key,
      stats.competition,
      stats.season,
      sum(public.competition_ranking_score(stats.competition, stats.details)) as score
    from public.competition_stats as stats
    group by stats.player_key, stats.competition, stats.season
  )
  select
    player_key,
    competition,
    season,
    rank() over (
      partition by competition, season
      order by score desc
    )::integer as rank_position
  from scores;

  create temporary table score_rankings_current_all_time
  on commit drop
  as
  with scores as (
    select
      stats.player_key,
      stats.competition,
      sum(public.competition_ranking_score(stats.competition, stats.details)) as score
    from public.competition_stats as stats
    group by stats.player_key, stats.competition
  )
  select
    player_key,
    competition,
    rank() over (
      partition by competition
      order by score desc
    )::integer as rank_position
  from scores;

  update public.stats_activity as activity
  set changed_competitions = (
    select coalesce(
      jsonb_agg(
        event.value || jsonb_build_object(
          'previous_rank', previous_season.rank_position,
          'new_rank', current_season.rank_position,
          'all_time_previous_rank', previous_all_time.rank_position,
          'all_time_new_rank', current_all_time.rank_position
        )
        order by event.ordinality
      ),
      '[]'::jsonb
    )
    from jsonb_array_elements(
      coalesce(activity.changed_competitions, '[]'::jsonb)
    ) with ordinality as event(value, ordinality)
    left join pg_temp.score_rankings_previous_season as previous_season
      on previous_season.player_key = activity.player_key
      and previous_season.competition = event.value ->> 'competition'
      and previous_season.season = event.value ->> 'season'
    left join pg_temp.score_rankings_current_season as current_season
      on current_season.player_key = activity.player_key
      and current_season.competition = event.value ->> 'competition'
      and current_season.season = event.value ->> 'season'
    left join pg_temp.score_rankings_previous_all_time as previous_all_time
      on previous_all_time.player_key = activity.player_key
      and previous_all_time.competition = event.value ->> 'competition'
    left join pg_temp.score_rankings_current_all_time as current_all_time
      on current_all_time.player_key = activity.player_key
      and current_all_time.competition = event.value ->> 'competition'
    where coalesce((event.value ->> 'points_gained')::numeric, 0) > 0
  )
  where activity.activity_id > last_activity_id
    and jsonb_typeof(activity.changed_competitions) = 'array';
end;
$$;

revoke all on function public.admin_replace_competition_data(jsonb, jsonb)
  from public, anon;
grant execute on function public.admin_replace_competition_data(jsonb, jsonb)
  to authenticated;
