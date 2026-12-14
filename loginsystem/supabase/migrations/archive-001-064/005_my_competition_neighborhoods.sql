-- Let members view their own results and the nearby ranked results only.
-- Run after 004_show_names_unless_opted_out.sql.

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
  is_your_result boolean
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
  ranked_results as (
    select
      stats.id,
      stats.player_key,
      stats.competition,
      stats.season,
      stats.points,
      stats.details,
      nullif(stats.details ->> 'place', '') as place,
      case
        when coalesce(member.share_competition_stats, true)
          then stats.player_name
        else 'Anonymous player'
      end as visible_player_name,
      row_number() over (
        partition by stats.competition, stats.season
        order by
          case
            when (stats.details ->> 'place') ~ '^[0-9]+([.][0-9]+)?$'
              then (stats.details ->> 'place')::numeric
            else null
          end asc nulls last,
          stats.points desc nulls last,
          stats.id
      ) as rank_position
    from public.competition_stats as stats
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
    ranked_results.place,
    ranked_results.visible_player_name,
    ranked_results.points,
    ranked_results.details,
    ranked_results.player_key = my_profile.player_key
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
    ranked_results.rank_position;
$$;

revoke all on function public.my_competition_neighborhoods()
  from public, anon;
grant execute on function public.my_competition_neighborhoods()
  to authenticated;
