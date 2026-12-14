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
