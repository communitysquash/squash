-- Admin-entered historic SLTC events and ad-hoc teams (migration 118).
--
-- Site admins can create events (including historic nights that
-- predate site entries) and ad-hoc team entries with no group or
-- signed-up players behind them, then record match scores with
-- typed player/opponent names. Entries gain a nullable group_id
-- plus team_name for display; the squad-size check relaxes to allow
-- empty squads on ad-hoc entries. Standings and entry listings
-- coalesce group names with ad-hoc team names.

alter table public.community_sltc_entries
  alter column group_id drop not null,
  add column if not exists team_name text;

alter table public.community_sltc_entries
  drop constraint if exists community_sltc_entries_squad_user_ids_check;

alter table public.community_sltc_entries
  add constraint community_sltc_entries_squad_user_ids_check
  check (cardinality(squad_user_ids) between 0 and 5);

create or replace function public.community_create_sltc_event(
  event_title text,
  event_starts_at timestamptz,
  event_season text default null,
  event_notes text default ''
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  new_event_id uuid;
begin
  if not public.is_member_admin() then
    raise exception 'Site admins only can create SLTC events';
  end if;
  if char_length(btrim(coalesce(event_title, ''))) = 0 then
    raise exception 'Event title is required';
  end if;
  if event_starts_at is null then
    raise exception 'Event start time is required';
  end if;

  insert into public.community_sltc_events (title, event_date, starts_at, entry_deadline, notes, season, scores_close_at)
  values (
    btrim(event_title),
    (event_starts_at at time zone 'Europe/London')::date,
    event_starts_at,
    event_starts_at,
    coalesce(event_notes, ''),
    nullif(btrim(coalesce(event_season, '')), ''),
    ((event_starts_at at time zone 'Europe/London')::date + interval '1 day' - interval '1 second')
      at time zone 'Europe/London'
  )
  returning event_id into new_event_id;

  return new_event_id;
end;
$$;

create or replace function public.community_admin_create_sltc_entry(
  target_event_id uuid,
  entry_team_name text default null,
  entry_group_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  new_entry_id uuid;
  resolved_team_name text := nullif(btrim(coalesce(entry_team_name, '')), '');
begin
  if not public.is_member_admin() then
    raise exception 'Site admins only can create SLTC entries';
  end if;
  if entry_group_id is not null then
    select groups.name into resolved_team_name
    from public.community_groups as groups
    where groups.group_id = entry_group_id;
    if resolved_team_name is null then
      raise exception 'Group not found';
    end if;
  elsif resolved_team_name is null then
    raise exception 'Give the team a name, or pick a group';
  end if;
  if not exists (
    select 1 from public.community_sltc_events as events
    where events.event_id = target_event_id
  ) then
    raise exception 'SLTC event not found';
  end if;

  insert into public.community_sltc_entries (event_id, group_id, team_name, entered_by, squad_user_ids)
  values (
    target_event_id,
    entry_group_id,
    case when entry_group_id is null then resolved_team_name end,
    (select auth.uid()),
    '{}'::uuid[]
  )
  returning entry_id into new_entry_id;

  return new_entry_id;
end;
$$;

drop function if exists public.community_list_sltc_entries(uuid);
create function public.community_list_sltc_entries(target_event_id uuid)
returns table (
  entry_id uuid,
  group_id uuid,
  group_name text,
  entered_by_name text,
  squad_names text[],
  entered_at timestamptz,
  updated_at timestamptz,
  placement integer,
  points numeric
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.community_has_linked_player() then
    raise exception 'A linked player profile is required to view entries';
  end if;

  return query
  select
    entries.entry_id,
    entries.group_id,
    coalesce(groups.name, entries.team_name),
    public.community_member_name(entries.entered_by),
    (
      select array_agg(
        coalesce(profile.display_name, public.community_member_name(squad_member.user_id))
        order by squad_member.joined_at
      )
      from public.community_group_members as squad_member
      left join public.member_profiles as profile
        on profile.user_id = squad_member.user_id
      where squad_member.group_id = entries.group_id
        and squad_member.user_id = any (entries.squad_user_ids)
    ),
    entries.entered_at,
    entries.updated_at,
    (
      select 1 + count(*)
      from public.community_sltc_entries as other_entries
      where other_entries.event_id = entries.event_id
        and other_entries.entry_id <> entries.entry_id
        and coalesce(
          (select sum(other_scores.points) from public.community_sltc_match_scores as other_scores where other_scores.entry_id = other_entries.entry_id),
          0
        ) > coalesce(
          (select sum(my_scores.points) from public.community_sltc_match_scores as my_scores where my_scores.entry_id = entries.entry_id),
          0
        )
    ) * (case when exists (select 1 from public.community_sltc_match_scores as any_scores where any_scores.entry_id = entries.entry_id) then 1 else 0 end),
    (select sum(entry_scores.points) from public.community_sltc_match_scores as entry_scores where entry_scores.entry_id = entries.entry_id)
  from public.community_sltc_entries as entries
  left join public.community_groups as groups
    on groups.group_id = entries.group_id
  where entries.event_id = target_event_id
    and (
      public.is_member_admin()
      or public.community_is_group_admin(entries.group_id)
    )
  order by coalesce(groups.name, entries.team_name);
end;
$$;

create or replace function public.community_sltc_team_standings()
returns table (
  season text,
  placement integer,
  team_name text,
  group_id uuid,
  points numeric,
  squad_names text[],
  squad_points jsonb
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required';
  end if;

  return query
  (
    select
      results.season,
      results.placement,
      results.team_name,
      results.group_id,
      results.points,
      results.squad_names,
      results.squad_points
    from public.community_sltc_team_results as results

    union all

    select
      agg.season,
      rank() over (partition by agg.season order by agg.points desc)::integer,
      agg.team_name,
      agg.group_id,
      agg.points,
      agg.squad_names,
      agg.squad_points
    from (
      select
        events.season,
        entries.group_id,
        coalesce(groups.name, entries.team_name) as team_name,
        coalesce(sum(scores.points), 0) as points,
        (
          select array_agg(distinct player_agg.player_name order by player_agg.player_name)
          from (
            select coalesce(player_profile.display_name, player_scores.player_name) as player_name
            from public.community_sltc_match_scores as player_scores
            left join public.member_profiles as player_profile
              on player_profile.user_id = player_scores.player_user_id
            where player_scores.entry_id in (
              select season_entries.entry_id
              from public.community_sltc_entries as season_entries
              join public.community_sltc_events as season_events
                on season_events.event_id = season_entries.event_id
              where season_entries.group_id is not distinct from entries.group_id
                and (season_entries.group_id is not null or season_entries.team_name = entries.team_name)
                and season_events.season = events.season
            )
          ) as player_agg
        ) as squad_names,
        (
          select jsonb_agg(
            jsonb_build_object('name', player_agg.player_name, 'points', player_agg.pts, 'played', player_agg.played)
            order by player_agg.pts desc, player_agg.player_name
          )
          from (
            select
              coalesce(player_profile.display_name, player_scores.player_name) as player_name,
              sum(player_scores.points) as pts,
              count(*) as played
            from public.community_sltc_match_scores as player_scores
            left join public.member_profiles as player_profile
              on player_profile.user_id = player_scores.player_user_id
            where player_scores.entry_id in (
              select season_entries.entry_id
              from public.community_sltc_entries as season_entries
              join public.community_sltc_events as season_events
                on season_events.event_id = season_entries.event_id
              where season_entries.group_id is not distinct from entries.group_id
                and (season_entries.group_id is not null or season_entries.team_name = entries.team_name)
                and season_events.season = events.season
            )
            group by coalesce(player_profile.display_name, player_scores.player_name)
          ) as player_agg
        ) as squad_points
      from public.community_sltc_entries as entries
      join public.community_sltc_events as events
        on events.event_id = entries.event_id
      left join public.community_groups as groups
        on groups.group_id = entries.group_id
      left join public.community_sltc_match_scores as scores
        on scores.entry_id = entries.entry_id
      where events.season is not null
      group by events.season, entries.group_id, coalesce(groups.name, entries.team_name)
      having count(scores.match_score_id) > 0
    ) as agg
  )
  order by season desc, placement asc nulls last, points desc, team_name;
end;
$$;

revoke all on function public.community_create_sltc_event(text, timestamptz, text, text) from public, anon, authenticated;
revoke all on function public.community_admin_create_sltc_entry(uuid, text, uuid) from public, anon, authenticated;
revoke all on function public.community_list_sltc_entries(uuid) from public, anon, authenticated;
revoke all on function public.community_sltc_team_standings() from public, anon, authenticated;

grant execute on function public.community_create_sltc_event(text, timestamptz, text, text) to authenticated;
grant execute on function public.community_admin_create_sltc_entry(uuid, text, uuid) to authenticated;
grant execute on function public.community_list_sltc_entries(uuid) to authenticated;
grant execute on function public.community_sltc_team_standings() to authenticated;
