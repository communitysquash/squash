-- Points graph series (migration 108).
--
-- community_points_graph_series returns timestamped points events
-- from the messages store for the caller's own resolved player key
-- plus any requested player keys the caller may see (their profile
-- shares competition stats, or the caller is an admin). Title events
-- report competition 'titles'. competition_ids null/empty means all
-- competitions. The Points page cumulates these client-side into
-- comparison lines. is_viewer marks the caller's own rows.

create or replace function public.community_points_graph_series(
  target_player_keys text[] default '{}',
  competition_ids text[] default null
)
returns table (
  player_key text,
  is_viewer boolean,
  competition text,
  points_gained numeric,
  created_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  viewer_key text := (
    select public.community_resolve_player_key(profile.player_key)
    from public.member_profiles as profile
    where profile.user_id = (select auth.uid())
      and profile.player_key is not null
  );
  viewer_is_admin boolean := public.is_member_admin();
begin
  if viewer_key is null then
    raise exception 'A linked player profile is required to view points graphs';
  end if;

  return query
  with targets as (
    select distinct public.community_resolve_player_key(requested.key) as resolved_key
    from unnest(coalesce(target_player_keys, '{}'::text[])) as requested(key)
    where requested.key is not null and requested.key <> ''
  ),
  allowed_keys as (
    select viewer_key as resolved_key
    union
    select targets.resolved_key
    from targets
    where viewer_is_admin
       or exists (
         select 1
         from public.member_profiles as profile
         where public.community_resolve_player_key(profile.player_key) = targets.resolved_key
           and coalesce(profile.share_competition_stats, true)
       )
  )
  select
    public.community_resolve_player_key(message.player_key),
    public.community_resolve_player_key(message.player_key) = viewer_key,
    coalesce(message.competition, 'titles'),
    message.points_gained,
    message.created_at
  from public.community_progress_messages as message
  where message.kind in ('points', 'title')
    and message.points_gained is not null
    and message.points_gained <> 0
    and public.community_resolve_player_key(message.player_key) in (
      select allowed.resolved_key from allowed_keys as allowed
    )
    and (
      competition_ids is null
      or cardinality(competition_ids) = 0
      or coalesce(message.competition, 'titles') = any (competition_ids)
    )
  order by message.created_at, message.message_id;
end;
$$;

revoke all on function public.community_points_graph_series(text[], text[]) from public, anon, authenticated;
grant execute on function public.community_points_graph_series(text[], text[]) to authenticated;
