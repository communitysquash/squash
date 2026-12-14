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
