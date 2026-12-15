-- Friendly names for helper/team/title competitions in stats views (migration 084).
--
-- The 046 views map known competition ids to display names but let
-- 'helper', 'titles' and the team competitions fall through to their raw
-- ids ("helper", "teams", ...), which the profile Competitions section
-- and profiles list then show verbatim. This is the 046 definition of
-- both views (member_competition_stats also keeps the club_id column
-- appended by migration 060) with the missing labels added.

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
    when 'teams' then 'Main teams'
    when 'ladies_teams' then 'Ladies teams'
    when 'racketball_teams' then 'Racketball teams'
    when 'titles' then 'Titles'
    when 'helper' then 'Helping out'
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
    when 'teams' then 'Main teams'
    when 'ladies_teams' then 'Ladies teams'
    when 'racketball_teams' then 'Racketball teams'
    when 'titles' then 'Titles'
    when 'helper' then 'Helping out'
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
