-- Unified SLTC results interface support (migration 120).
--
-- Admin-entered historic events (118) can hold ad-hoc team entries
-- with no group behind them (group_id null, team_name set). Three
-- readers still inner-joined community_groups, so ad-hoc entries
-- and their scores vanished from the results interface:
--   * community_list_sltc_match_scores dropped ad-hoc scores.
--   * community_sltc_event_players dropped ad-hoc entries entirely
--     (and entries with no signed-up squad), which left the
--     dropdown form with nothing to show for historic events.
--   * community_group_sltc_history only matched entries by group_id,
--     so a name-matched ad-hoc historic entry did not appear on the
--     matching group's profile.
-- This migration left-joins groups in the first two, returns one
-- placeholder row (user_id null) per entry with no squad players so
-- interfaces can still render a typed-name form for it, and lets
-- the history match ad-hoc entries by team name.

create or replace function public.community_list_sltc_match_scores(
  target_event_id uuid
)
returns table (
  match_score_id bigint,
  entry_id uuid,
  group_id uuid,
  group_name text,
  player_user_id uuid,
  player_name text,
  opponent_user_id uuid,
  opponent_name text,
  opponent_entry_id uuid,
  points numeric,
  entered_by_name text,
  can_remove boolean,
  created_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  viewer_group_ids uuid[] := array(
    select members.group_id
    from public.community_group_members as members
    where members.user_id = (select auth.uid())
      and members.role in ('owner', 'admin', 'captain')
  );
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required';
  end if;

  return query
  select
    scores.match_score_id,
    scores.entry_id,
    entries.group_id,
    coalesce(groups.name, entries.team_name),
    scores.player_user_id,
    scores.player_name,
    scores.opponent_user_id,
    scores.opponent_name,
    scores.opponent_entry_id,
    scores.points,
    public.community_member_name(scores.entered_by),
    public.is_member_admin()
      or entries.group_id = any (viewer_group_ids)
      or scores.entered_by = (select auth.uid()),
    scores.created_at
  from public.community_sltc_match_scores as scores
  join public.community_sltc_entries as entries
    on entries.entry_id = scores.entry_id
  left join public.community_groups as groups
    on groups.group_id = entries.group_id
  where scores.event_id = target_event_id
  order by scores.created_at, scores.match_score_id;
end;
$$;

create or replace function public.community_sltc_event_players(
  target_event_id uuid
)
returns table (
  entry_id uuid,
  group_id uuid,
  group_name text,
  user_id uuid,
  display_name text
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.community_has_linked_player() then
    raise exception 'A linked player profile is required to view groups';
  end if;

  return query
  select
    entries.entry_id,
    entries.group_id,
    coalesce(groups.name, entries.team_name),
    squad_member.user_id,
    coalesce(profile.display_name, public.community_member_name(squad_member.user_id))
  from public.community_sltc_entries as entries
  left join public.community_groups as groups
    on groups.group_id = entries.group_id
  left join public.community_group_members as squad_member
    on squad_member.group_id = entries.group_id
   and squad_member.user_id = any (entries.squad_user_ids)
  left join public.member_profiles as profile
    on profile.user_id = squad_member.user_id
  where entries.event_id = target_event_id
  order by coalesce(groups.name, entries.team_name), squad_member.joined_at nulls last, squad_member.user_id;
end;
$$;

drop function if exists public.community_group_sltc_history(uuid);
create function public.community_group_sltc_history(
  target_group_id uuid
)
returns table (
  event_id uuid,
  entry_id uuid,
  title text,
  starts_at timestamptz,
  entry_deadline timestamptz,
  entered boolean,
  squad_names text[],
  entered_by_name text,
  entered_at timestamptz,
  placement integer,
  points numeric
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  target_group_name text;
begin
  if not public.community_has_linked_player() then
    raise exception 'A linked player profile is required to view groups';
  end if;

  select groups.name into target_group_name
  from public.community_groups as groups
  where groups.group_id = target_group_id;

  if target_group_name is null then
    raise exception 'Group not found';
  end if;

  return query
  (
    select
      events.event_id,
      entries.entry_id,
      events.title,
      events.starts_at,
      events.entry_deadline,
      entries.entry_id is not null,
      (
        select array_agg(
          coalesce(squad_profile.display_name, public.community_member_name(squad_member.user_id))
          order by squad_member.joined_at
        )
        from public.community_group_members as squad_member
        left join public.member_profiles as squad_profile
          on squad_profile.user_id = squad_member.user_id
        where squad_member.group_id = entries.group_id
          and squad_member.user_id = any (entries.squad_user_ids)
      ),
      public.community_member_name(entries.entered_by),
      entries.entered_at,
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
    from public.community_sltc_events as events
    left join public.community_sltc_entries as entries
      on entries.event_id = events.event_id
     and (
       entries.group_id = target_group_id
       or (
         entries.group_id is null
         and lower(btrim(entries.team_name)) = lower(btrim(target_group_name))
       )
     )

    union all

    select
      null::uuid,
      null::uuid,
      results.season,
      null::timestamptz,
      null::timestamptz,
      true,
      results.squad_names,
      null::text,
      null::timestamptz,
      results.placement,
      results.points
    from public.community_sltc_team_results as results
    where results.group_id = target_group_id
       or lower(btrim(results.team_name)) = lower(btrim(target_group_name))
  )
  order by starts_at desc nulls last, title desc;
end;
$$;

revoke all on function public.community_list_sltc_match_scores(uuid) from public, anon, authenticated;
revoke all on function public.community_sltc_event_players(uuid) from public, anon, authenticated;
revoke all on function public.community_group_sltc_history(uuid) from public, anon, authenticated;

grant execute on function public.community_list_sltc_match_scores(uuid) to authenticated;
grant execute on function public.community_sltc_event_players(uuid) to authenticated;
grant execute on function public.community_group_sltc_history(uuid) to authenticated;
