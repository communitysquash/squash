-- Restore title points from permanent awards (migration 159).
--
-- community_title_awards is the permanent record of title
-- unlocks (player, title, points at award time). The matching
-- competition_stats 'titles' rows are a derived copy used by
-- points summaries. The spreadsheet import deleted those
-- derived rows (fixed by 158 preserving them going forward),
-- and neither the rules sync nor the automatic-awards function
-- regenerates rows for awards that already exist -- so lost
-- title points had no way back. This admin-only function
-- regenerates any missing 'titles' rows from the awards table
-- (matched by award_id in details) and rebuilds Community
-- Points. It inserts no awards and no unlock messages, so
-- title unlocks never duplicate; the rebuild may record the
-- restored points/levels as new points activity, as with any
-- points change. Safe to run repeatedly (idempotent).

create function public.community_restore_title_points()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  configured_rules jsonb;
  old_summaries jsonb;
  old_competition_totals jsonb;
  restored_count integer := 0;
begin
  if not public.is_member_admin() then
    raise exception 'Site admins only can restore title points';
  end if;

  select rules
  into configured_rules
  from public.community_points_rules
  where singleton = true;
  if configured_rules is null then
    raise exception 'Community Points rules have not been loaded';
  end if;

  select coalesce(jsonb_agg(to_jsonb(summary)), '[]'::jsonb)
  into old_summaries
  from public.player_summaries as summary;
  select coalesce(jsonb_agg(to_jsonb(totals)), '[]'::jsonb)
  into old_competition_totals
  from (
    select player_key, competition, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key, competition
  ) as totals;

  insert into public.competition_stats (
    player_key,
    player_name,
    competition,
    season,
    points,
    details
  )
  select
    award.player_key,
    coalesce(
      (
        select min(stats.player_name)
        from public.competition_stats as stats
        where stats.competition <> 'titles'
          and public.community_resolve_player_key(stats.player_key) =
            public.community_resolve_player_key(award.player_key)
      ),
      (
        select min(stats.player_name)
        from public.team_match_stats as stats
        where public.community_resolve_player_key(stats.player_key) =
          public.community_resolve_player_key(award.player_key)
      ),
      players.display_name,
      award.player_key
    ),
    'titles',
    'Lifetime',
    award.awarded_points,
    jsonb_build_object(
      'source', 'community_title_award',
      'title_id', award.title_id,
      'award_id', award.award_id
    )
  from public.community_title_awards as award
  left join public.community_players as players
    on players.player_key =
      public.community_resolve_player_key(award.player_key)
  where not exists (
    select 1
    from public.competition_stats as stats
    where stats.competition = 'titles'
      and stats.details ->> 'award_id' = award.award_id::text
  );
  get diagnostics restored_count = row_count;

  if restored_count > 0 then
    perform public.community_points_rebuild(
      configured_rules,
      old_summaries,
      old_competition_totals
    );
  end if;

  return restored_count;
end;
$$;

revoke all on function public.community_restore_title_points()
  from public, anon, authenticated;

grant execute on function public.community_restore_title_points()
  to authenticated;
