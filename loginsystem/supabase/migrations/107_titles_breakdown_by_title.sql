-- Per-title rows in the Points breakdown (migration 107).
--
-- The Titles competition collapsed into a single "Lifetime" season
-- row in community_points_summary, hiding which titles gave what.
-- Title rows in competition_stats carry details.title_id (one row per
-- award at full awarded points). For the titles competition the
-- breakdown's season list is now built per title (title name +
-- points, highest first), falling back to the season grouping when a
-- member has no identifiable title rows. Everything else copies the
-- 083 definition unchanged.

drop function if exists public.community_points_summary();
create function public.community_points_summary()
returns table (
  player_linked boolean,
  member_level integer,
  total_points numeric,
  member_rank integer,
  next_level_total_points numeric,
  points_to_next_level numeric,
  competition_breakdown jsonb,
  unlocked_powers jsonb,
  is_admin boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  with account_summary as (
    select
      profile.player_key,
      profile.player_key is not null as player_linked,
      coalesce(summary.level, 1)::integer as member_level,
      coalesce(summary.total_points, 0)::numeric as total_points,
      summary.rank as member_rank,
      profile.role = 'admin' as is_admin,
      (
        coalesce(summary.level, 1)::numeric * 100
        + 10 * (coalesce(summary.level, 1) - 1) * coalesce(summary.level, 1) / 2
      )::numeric as next_level_total_points
    from public.member_profiles as profile
    left join public.player_summaries as summary
      on summary.player_key = profile.player_key
    where profile.user_id = (select auth.uid())
  )
  select
    account.player_linked,
    account.member_level,
    account.total_points,
    account.member_rank,
    account.next_level_total_points,
    case
      when account.player_linked
        then greatest(0, account.next_level_total_points - account.total_points)
      else 0
    end,
    coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'competition_id', grouped.competition_id,
          'competition', grouped.competition_name,
          'total_points', grouped.total_points,
          'seasons',
          case
            when grouped.competition_id = 'titles' then coalesce(
              (
                select jsonb_agg(
                  jsonb_build_object(
                    'season', title_rows.title_name,
                    'points', title_rows.title_points
                  )
                  order by title_rows.title_points desc, title_rows.title_name
                )
                from (
                  select
                    coalesce(
                      (
                        select catalog.title
                        from public.community_titles as catalog
                        where catalog.title_id = stats.details ->> 'title_id'
                      ),
                      'Title'
                    ) as title_name,
                    sum(coalesce(stats.points, 0)) as title_points
                  from public.competition_stats as stats
                  where stats.player_key = account.player_key
                    and stats.competition = 'titles'
                  group by 1
                ) as title_rows
              ),
              grouped.seasons
            )
            else grouped.seasons
          end
        )
        order by grouped.competition_name
      )
      from (
        select
          season_totals.competition_id,
          case season_totals.competition_id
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
            else season_totals.competition_id
          end as competition_name,
          sum(season_totals.season_points) as total_points,
          jsonb_agg(
            jsonb_build_object(
              'season', season_totals.season,
              'points', season_totals.season_points
            )
            order by season_totals.season desc
          ) as seasons
        from (
          select
            stats.competition as competition_id,
            stats.season,
            sum(coalesce(stats.points, 0)) as season_points
          from public.competition_stats as stats
          where account.player_linked
            and stats.player_key = account.player_key
          group by stats.competition, stats.season
        ) as season_totals
        group by season_totals.competition_id
      ) as grouped
    ), '[]'::jsonb),
    coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'ability_id', rules.ability_id,
          'description', rules.description,
          'minimum_level', rules.minimum_level
        )
        order by rules.minimum_level, rules.ability_id
      )
      from public.community_progression_rules as rules
      where rules.is_live
        and (
          account.is_admin
          or (
            account.player_linked
            and rules.minimum_level <= account.member_level
          )
        )
    ), '[]'::jsonb),
    account.is_admin
  from account_summary as account;
$$;

revoke all on function public.community_points_summary()
  from public, anon, authenticated;
grant execute on function public.community_points_summary()
  to authenticated;
