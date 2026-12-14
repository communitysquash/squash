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
