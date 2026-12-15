-- Group SLTC history interprets player totals (migration 128).
--
-- community_group_sltc_history() derived each entry's placement
-- and points from match scores only, so an entry held as
-- per-player totals (126, e.g. Season 3 Week 1 on 24 July 2026)
-- showed no points/placement on the group's profile even though
-- the scorecard and season standings interpret it. This is the
-- 120 definition with the entry branch aligned:
--   * points = games sum, or player-totals sum when no games;
--   * placement is derived when games or totals exist;
--   * squad names include totals player names for entries
--     without games (squad members otherwise, as before).
-- Seeded season rows and all other behaviour are unchanged.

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
        select array_agg(names.player_name order by names.sort_at nulls last, names.player_name)
        from (
          select
            coalesce(squad_profile.display_name, public.community_member_name(squad_member.user_id)) as player_name,
            squad_member.joined_at as sort_at
          from public.community_group_members as squad_member
          left join public.member_profiles as squad_profile
            on squad_profile.user_id = squad_member.user_id
          where squad_member.group_id = entries.group_id
            and squad_member.user_id = any (entries.squad_user_ids)

          union all

          select stat.player_name, null::timestamptz
          from public.community_sltc_entry_player_stats as stat
          where stat.entry_id = entries.entry_id
            and not exists (
              select 1
              from public.community_sltc_match_scores as score
              where score.entry_id = stat.entry_id
            )
        ) as names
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
            (select sum(other_stats.points) from public.community_sltc_entry_player_stats as other_stats where other_stats.entry_id = other_entries.entry_id),
            0
          ) > coalesce(
            (select sum(my_scores.points) from public.community_sltc_match_scores as my_scores where my_scores.entry_id = entries.entry_id),
            (select sum(my_stats.points) from public.community_sltc_entry_player_stats as my_stats where my_stats.entry_id = entries.entry_id),
            0
          )
      ) * (case when exists (
            select 1
            from public.community_sltc_match_scores as any_scores
            where any_scores.entry_id = entries.entry_id
          ) or exists (
            select 1
            from public.community_sltc_entry_player_stats as any_stats
            where any_stats.entry_id = entries.entry_id
          ) then 1 else 0 end),
      coalesce(
        (select sum(entry_scores.points) from public.community_sltc_match_scores as entry_scores where entry_scores.entry_id = entries.entry_id),
        (select sum(entry_stats.points) from public.community_sltc_entry_player_stats as entry_stats where entry_stats.entry_id = entries.entry_id)
      )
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

revoke all on function public.community_group_sltc_history(uuid) from public, anon, authenticated;
grant execute on function public.community_group_sltc_history(uuid) to authenticated;
