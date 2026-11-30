-- Record leaderboard movements and level-ups when competition data is refreshed.

create table if not exists public.stats_activity (
  activity_id bigint generated always as identity primary key,
  player_key text not null,
  activity_type text not null
    check (activity_type in ('level_up', 'rank_change')),
  previous_value integer not null,
  new_value integer not null,
  created_at timestamptz not null default now()
);

create index if not exists stats_activity_recent_idx
  on public.stats_activity (created_at desc, activity_id desc);

alter table public.stats_activity enable row level security;
revoke all on public.stats_activity from public, anon, authenticated;

create or replace function public.admin_replace_competition_data(
  stat_rows jsonb,
  summary_rows jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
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

  create temporary table previous_player_summaries
  on commit drop
  as
  select player_key, level, rank
  from public.player_summaries;

  delete from public.competition_stats
  where id is not null;
  delete from public.player_summaries
  where player_key is not null;

  insert into public.competition_stats (
    player_key,
    player_name,
    competition,
    season,
    points,
    details
  )
  select
    imported.player_key,
    imported.player_name,
    imported.competition,
    imported.season,
    imported.points,
    coalesce(imported.details, '{}'::jsonb)
  from jsonb_to_recordset(stat_rows) as imported(
    player_key text,
    player_name text,
    competition text,
    season text,
    points numeric,
    details jsonb
  );

  insert into public.player_summaries (
    player_key,
    level,
    total_points,
    rank
  )
  select
    imported.player_key,
    imported.level,
    imported.total_points,
    imported.rank
  from jsonb_to_recordset(summary_rows) as imported(
    player_key text,
    level integer,
    total_points numeric,
    rank integer
  );

  insert into public.stats_activity (
    player_key, activity_type, previous_value, new_value
  )
  select
    previous.player_key,
    'level_up',
    previous.level,
    current.level
  from pg_temp.previous_player_summaries as previous
  join public.player_summaries as current
    on current.player_key = previous.player_key
  where current.level > previous.level;

  insert into public.stats_activity (
    player_key, activity_type, previous_value, new_value
  )
  select
    previous.player_key,
    'rank_change',
    previous.rank,
    current.rank
  from pg_temp.previous_player_summaries as previous
  join public.player_summaries as current
    on current.player_key = previous.player_key
  where previous.rank is not null
    and current.rank is not null
    and current.rank <> previous.rank;
end;
$$;

revoke all on function public.admin_replace_competition_data(jsonb, jsonb)
  from public, anon;
grant execute on function public.admin_replace_competition_data(jsonb, jsonb)
  to authenticated;

create or replace function public.community_recent_stats_activity(
  limit_count integer default 12
)
returns table (
  activity_id bigint,
  activity_type text,
  player_name text,
  player_key text,
  previous_value integer,
  new_value integer,
  created_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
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
      when coalesce(member.share_competition_stats, true)
        then activity.player_key
      else null
    end,
    activity.previous_value,
    activity.new_value,
    activity.created_at
  from public.stats_activity as activity
  left join public.member_profiles as member
    on member.player_key = activity.player_key
  where (select auth.uid()) is not null
  order by activity.created_at desc, activity.activity_id desc
  limit greatest(1, least(coalesce(limit_count, 12), 50));
$$;

revoke all on function public.community_recent_stats_activity(integer)
  from public, anon, authenticated;
grant execute on function public.community_recent_stats_activity(integer)
  to authenticated;
