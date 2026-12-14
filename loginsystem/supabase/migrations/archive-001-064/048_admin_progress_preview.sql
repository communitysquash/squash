-- Admin preview progress messages (migration 048).
--
-- This adds a separate messages store used only by the admin preview of the
-- Stats overview. The old stats_activity history and every live feed are left
-- as they are.
--
-- Rules:
--   * A message is saved only for player-caused progress: points gained in a
--     competition, a team result, a title unlock, or a level-up.
--   * A rank change on its own saves NO message. Rank values are kept on a
--     message only as background detail when the player did earn something.
--   * Each message stores the values as they were when it was created. Old
--     messages are not rewritten when rules or titles later change.
--   * Messages are listed newest first by the preview functions.
--
-- How messages are created: a trigger copies eligible progress out of each
-- new or updated stats_activity row into this store. stats_activity is still
-- written by the old rebuilds (including its rank-only rows); those rows
-- simply produce no message here. If the old row is updated again in the same
-- refresh (for example when title details are added), its messages are
-- rebuilt from the updated row before anyone can see them.

drop view if exists public.community_progress_updates;
drop function if exists public.admin_preview_progress_totals();
drop function if exists public.admin_preview_progress_activity(integer, integer);

create table if not exists public.community_progress_messages (
  message_id bigint generated always as identity primary key,
  source_activity_id bigint not null,
  source_event_index integer not null,
  kind text not null
    check (kind in ('points', 'team', 'title', 'level_up')),
  player_key text not null,
  competition text,
  season text,
  points_gained numeric,
  previous_points numeric,
  new_points numeric,
  previous_rank integer,
  new_rank integer,
  previous_level integer,
  new_level integer,
  title_id text,
  title text,
  title_rank integer,
  title_points numeric,
  team_matches jsonb,
  created_at timestamptz not null,
  constraint community_progress_messages_source_event_unique
    unique (source_activity_id, source_event_index, kind)
);

create index if not exists community_progress_messages_time_idx
  on public.community_progress_messages (created_at desc, message_id desc);
create index if not exists community_progress_messages_activity_idx
  on public.community_progress_messages (source_activity_id);
create index if not exists community_progress_messages_player_idx
  on public.community_progress_messages (player_key, created_at desc, message_id desc);

alter table public.community_progress_messages enable row level security;
revoke all on public.community_progress_messages from public, anon, authenticated;

create or replace function public.community_progress_sync_activity(
  target_activity_id bigint
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  activity record;
  previous_rank_value integer;
  new_rank_value integer;
  previous_level_value integer;
  new_level_value integer;
  event_value jsonb;
  event_index bigint;
  entry_points numeric;
  entry_previous_points numeric;
  entry_new_points numeric;
  inserted_count integer := 0;
  inserted_event boolean := false;
  activity_found boolean;
begin
  select *
  into activity
  from public.stats_activity
  where activity_id = target_activity_id;
  activity_found := found;

  delete from public.community_progress_messages
  where source_activity_id = target_activity_id;

  if not activity_found then
    return 0;
  end if;

  previous_rank_value := coalesce(
    activity.previous_rank,
    case when activity.activity_type = 'rank_change' then activity.previous_value end
  );
  new_rank_value := coalesce(
    activity.new_rank,
    case when activity.activity_type = 'rank_change' then activity.new_value end
  );
  previous_level_value := coalesce(
    activity.previous_level,
    case when activity.activity_type = 'level_up' then activity.previous_value end
  );
  new_level_value := coalesce(
    activity.new_level,
    case when activity.activity_type = 'level_up' then activity.new_value end
  );

  if jsonb_typeof(activity.changed_competitions) = 'array' then
    for event_value, event_index in
      select event.value, event.ordinality
      from jsonb_array_elements(activity.changed_competitions)
        with ordinality as event(value, ordinality)
    loop
      if jsonb_typeof(event_value) is distinct from 'object' then
        continue;
      end if;

      entry_points := case
        when (event_value ->> 'points_gained') ~ '^-?[0-9]+(\.[0-9]+)?$'
          then (event_value ->> 'points_gained')::numeric
      end;
      entry_previous_points := case
        when (event_value ->> 'previous_points') ~ '^-?[0-9]+(\.[0-9]+)?$'
          then (event_value ->> 'previous_points')::numeric
      end;
      entry_new_points := case
        when (event_value ->> 'new_points') ~ '^-?[0-9]+(\.[0-9]+)?$'
          then (event_value ->> 'new_points')::numeric
      end;

      if jsonb_typeof(event_value -> 'team_matches') = 'array'
         and jsonb_array_length(event_value -> 'team_matches') > 0 then
        insert into public.community_progress_messages (
          source_activity_id,
          source_event_index,
          kind,
          player_key,
          competition,
          season,
          points_gained,
          previous_points,
          new_points,
          previous_rank,
          new_rank,
          previous_level,
          new_level,
          team_matches,
          created_at
        ) values (
          activity.activity_id,
          event_index::integer,
          'team',
          activity.player_key,
          event_value ->> 'competition',
          event_value ->> 'season',
          entry_points,
          entry_previous_points,
          entry_new_points,
          previous_rank_value,
          new_rank_value,
          previous_level_value,
          new_level_value,
          event_value -> 'team_matches',
          activity.created_at
        );
        inserted_count := inserted_count + 1;
        inserted_event := true;
      elsif event_value ->> 'title_id' is not null
         or event_value ->> 'title' is not null then
        insert into public.community_progress_messages (
          source_activity_id,
          source_event_index,
          kind,
          player_key,
          competition,
          season,
          points_gained,
          previous_points,
          new_points,
          previous_rank,
          new_rank,
          previous_level,
          new_level,
          title_id,
          title,
          title_rank,
          title_points,
          created_at
        ) values (
          activity.activity_id,
          event_index::integer,
          'title',
          activity.player_key,
          event_value ->> 'competition',
          event_value ->> 'season',
          entry_points,
          entry_previous_points,
          entry_new_points,
          previous_rank_value,
          new_rank_value,
          previous_level_value,
          new_level_value,
          event_value ->> 'title_id',
          event_value ->> 'title',
          case
            when (event_value ->> 'rank') ~ '^-?[0-9]+$'
              then (event_value ->> 'rank')::integer
          end,
          entry_points,
          activity.created_at
        );
        inserted_count := inserted_count + 1;
        inserted_event := true;
      elsif entry_points is not null and entry_points > 0 then
        insert into public.community_progress_messages (
          source_activity_id,
          source_event_index,
          kind,
          player_key,
          competition,
          season,
          points_gained,
          previous_points,
          new_points,
          previous_rank,
          new_rank,
          previous_level,
          new_level,
          created_at
        ) values (
          activity.activity_id,
          event_index::integer,
          'points',
          activity.player_key,
          event_value ->> 'competition',
          event_value ->> 'season',
          entry_points,
          entry_previous_points,
          entry_new_points,
          previous_rank_value,
          new_rank_value,
          previous_level_value,
          new_level_value,
          activity.created_at
        );
        inserted_count := inserted_count + 1;
        inserted_event := true;
      end if;
    end loop;
  end if;

  if previous_level_value is not null
     and new_level_value is not null
     and new_level_value > previous_level_value then
    insert into public.community_progress_messages (
      source_activity_id,
      source_event_index,
      kind,
      player_key,
      points_gained,
      previous_points,
      new_points,
      previous_rank,
      new_rank,
      previous_level,
      new_level,
      created_at
    ) values (
      activity.activity_id,
      -1,
      'level_up',
      activity.player_key,
      case
        when coalesce(activity.points_gained, 0) > 0 then activity.points_gained
      end,
      activity.previous_points,
      activity.new_points,
      previous_rank_value,
      new_rank_value,
      previous_level_value,
      new_level_value,
      activity.created_at
    );
    inserted_count := inserted_count + 1;
    inserted_event := true;
  end if;

  if not inserted_event and coalesce(activity.points_gained, 0) > 0 then
    insert into public.community_progress_messages (
      source_activity_id,
      source_event_index,
      kind,
      player_key,
      points_gained,
      previous_points,
      new_points,
      previous_rank,
      new_rank,
      previous_level,
      new_level,
      created_at
    ) values (
      activity.activity_id,
      -2,
      'points',
      activity.player_key,
      activity.points_gained,
      activity.previous_points,
      activity.new_points,
      previous_rank_value,
      new_rank_value,
      previous_level_value,
      new_level_value,
      activity.created_at
    );
    inserted_count := inserted_count + 1;
  end if;

  return inserted_count;
end;
$$;

revoke all on function public.community_progress_sync_activity(bigint)
  from public, anon, authenticated;

create or replace function public.community_progress_messages_from_activity()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.community_progress_sync_activity(new.activity_id);
  return new;
end;
$$;

revoke all on function public.community_progress_messages_from_activity()
  from public, anon, authenticated;

drop trigger if exists community_progress_messages_from_activity
  on public.stats_activity;
create trigger community_progress_messages_from_activity
  after insert or update on public.stats_activity
  for each row execute function public.community_progress_messages_from_activity();

-- Fill the store from the history that already exists. Rank-only rows
-- produce no message and are skipped.
do $$
declare
  activity_id_value bigint;
begin
  for activity_id_value in
    select activity_id
    from public.stats_activity
    order by activity_id
  loop
    perform public.community_progress_sync_activity(activity_id_value);
  end loop;
end;
$$;

create function public.admin_preview_progress_activity(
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
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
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
              'matches', message.team_matches
            )
            when 'title' then jsonb_build_object(
              'kind', 'title',
              'title_id', message.title_id,
              'title', message.title,
              'rank', message.title_rank,
              'points_gained', message.title_points
            )
            when 'points' then jsonb_build_object(
              'kind', 'points',
              'competition', message.competition,
              'season', message.season,
              'points_gained', message.points_gained,
              'previous_points', message.previous_points,
              'new_points', message.new_points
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
    join public.community_progress_messages as message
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

create function public.admin_preview_progress_totals()
returns table (
  stored_activity_rows bigint,
  progress_rows bigint,
  message_rows bigint,
  hidden_rows bigint
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;

  return query
  with stored as (
    select count(*) as stored_count from public.stats_activity
  ),
  progress as (
    select count(distinct source_activity_id) as progress_count
    from public.community_progress_messages
  ),
  messages as (
    select count(*) as message_count
    from public.community_progress_messages
  )
  select
    stored.stored_count,
    progress.progress_count,
    messages.message_count,
    stored.stored_count - progress.progress_count
  from stored, progress, messages;
end;
$$;

revoke all on function public.admin_preview_progress_activity(integer, integer)
  from public, anon, authenticated;
grant execute on function public.admin_preview_progress_activity(integer, integer)
  to authenticated;

revoke all on function public.admin_preview_progress_totals()
  from public, anon, authenticated;
grant execute on function public.admin_preview_progress_totals()
  to authenticated;
