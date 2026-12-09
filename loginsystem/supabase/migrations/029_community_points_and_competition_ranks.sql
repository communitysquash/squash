-- Name the combined total Community Points and record competition rank gains.
-- The existing import function is retained behind a wrapper so its established
-- validation and permanent progress history remain unchanged.

alter function public.admin_replace_competition_data(jsonb, jsonb)
  rename to admin_replace_competition_data_before_029;

revoke all on function public.admin_replace_competition_data_before_029(jsonb, jsonb)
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

  create temporary table community_points_previous_all_time_ranks
  on commit drop
  as
  select
    totals.player_key,
    totals.competition,
    (rank() over (
      partition by totals.competition
      order by totals.competition_points desc
    ))::integer as competition_rank
  from (
    select
      stats.player_key,
      stats.competition,
      coalesce(
        sum(
          case
            when stats.competition in ('boxleagues', 'sltc')
              and stats.details ->> 'points' ~ '^-?[0-9]+(\.[0-9]+)?$'
              then (stats.details ->> 'points')::numeric
            when stats.details ->> 'score' ~ '^-?[0-9]+(\.[0-9]+)?$'
              then (stats.details ->> 'score')::numeric
            else 0
          end
        ),
        0
      ) as competition_points
    from public.competition_stats as stats
    group by stats.player_key, stats.competition
  ) as totals;

  perform public.admin_replace_competition_data_before_029(
    stat_rows,
    summary_rows
  );

  create temporary table community_points_current_all_time_ranks
  on commit drop
  as
  select
    totals.player_key,
    totals.competition,
    (rank() over (
      partition by totals.competition
      order by totals.competition_points desc
    ))::integer as competition_rank
  from (
    select
      stats.player_key,
      stats.competition,
      coalesce(
        sum(
          case
            when stats.competition in ('boxleagues', 'sltc')
              and stats.details ->> 'points' ~ '^-?[0-9]+(\.[0-9]+)?$'
              then (stats.details ->> 'points')::numeric
            when stats.details ->> 'score' ~ '^-?[0-9]+(\.[0-9]+)?$'
              then (stats.details ->> 'score')::numeric
            else 0
          end
        ),
        0
      ) as competition_points
    from public.competition_stats as stats
    group by stats.player_key, stats.competition
  ) as totals;

  update public.stats_activity as activity
  set changed_competitions = (
    select coalesce(
      jsonb_agg(
        event.value || jsonb_build_object(
          'all_time_previous_rank', previous_rank.competition_rank,
          'all_time_new_rank', current_rank.competition_rank
        )
        order by event.ordinality
      ),
      '[]'::jsonb
    )
    from jsonb_array_elements(
      coalesce(activity.changed_competitions, '[]'::jsonb)
    ) with ordinality as event(value, ordinality)
    left join pg_temp.community_points_previous_all_time_ranks as previous_rank
      on previous_rank.player_key = activity.player_key
      and previous_rank.competition = event.value ->> 'competition'
    left join pg_temp.community_points_current_all_time_ranks as current_rank
      on current_rank.player_key = activity.player_key
      and current_rank.competition = event.value ->> 'competition'
  )
  where activity.activity_id > last_activity_id
    and jsonb_typeof(activity.changed_competitions) = 'array';
end;
$$;

revoke all on function public.admin_replace_competition_data(jsonb, jsonb)
  from public, anon;
grant execute on function public.admin_replace_competition_data(jsonb, jsonb)
  to authenticated;
