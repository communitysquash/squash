-- Group profile page data (migration 109).
--
-- community_list_group_members gains rank, total points, online
-- presence and the member's share-stats flag so group profiles can
-- show members like player profiles do (profile links only when the
-- member shares stats). community_group_sltc_history lists every
-- SLTC event with this group's entry (squad names) for any signed-in
-- viewer. community_group_profile_stats aggregates forum activity.
-- No placement/result data exists yet -- events are upcoming -- so
-- history shows entries, not results.

drop function if exists public.community_list_group_members(uuid);
create function public.community_list_group_members(target_group_id uuid)
returns table (
  user_id uuid,
  display_name text,
  player_key text,
  role text,
  level integer,
  joined_at timestamptz,
  rank integer,
  total_points numeric,
  is_online boolean,
  share_stats boolean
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
  if not exists (select 1 from public.community_groups where group_id = target_group_id) then
    raise exception 'Group not found';
  end if;

  return query
  select
    members.user_id,
    coalesce(profile.display_name, public.community_member_name(members.user_id)),
    profile.player_key,
    members.role,
    coalesce(summary.level, 1),
    members.joined_at,
    summary.rank,
    coalesce(summary.total_points, 0),
    exists (
      select 1
      from public.community_presence as presence
      where presence.last_seen_at >= now() - interval '15 minutes'
        and (
          presence.user_id = members.user_id
          or (
            profile.player_key is not null
            and presence.player_key = public.community_resolve_player_key(profile.player_key)
          )
        )
    ),
    coalesce(profile.share_competition_stats, true)
  from public.community_group_members as members
  left join public.member_profiles as profile
    on profile.user_id = members.user_id
  left join public.player_summaries as summary
    on summary.player_key = public.community_resolve_player_key(profile.player_key)
  where members.group_id = target_group_id
  order by
    case members.role when 'owner' then 0 when 'admin' then 1 else 2 end,
    profile.display_name;
end;
$$;

create or replace function public.community_group_sltc_history(
  target_group_id uuid
)
returns table (
  event_id uuid,
  title text,
  starts_at timestamptz,
  entry_deadline timestamptz,
  entered boolean,
  squad_names text[],
  entered_by_name text,
  entered_at timestamptz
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
  if not exists (select 1 from public.community_groups where group_id = target_group_id) then
    raise exception 'Group not found';
  end if;

  return query
  select
    events.event_id,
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
    entries.entered_at
  from public.community_sltc_events as events
  left join public.community_sltc_entries as entries
    on entries.event_id = events.event_id
   and entries.group_id = target_group_id
  order by events.starts_at desc, events.event_id;
end;
$$;

create or replace function public.community_group_profile_stats(
  target_group_id uuid
)
returns table (
  topic_count bigint,
  post_count bigint,
  latest_topic_title text,
  latest_post_at timestamptz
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
  if not exists (select 1 from public.community_groups where group_id = target_group_id) then
    raise exception 'Group not found';
  end if;

  return query
  select
    (select count(*) from public.community_topics as topics
      where topics.group_id = target_group_id),
    (
      select count(*)
      from public.community_posts as posts
      join public.community_topics as topics
        on topics.topic_id = posts.topic_id
      where topics.group_id = target_group_id
        and not posts.is_removed
    ),
    (
      select topics.title
      from public.community_topics as topics
      where topics.group_id = target_group_id
      order by topics.updated_at desc
      limit 1
    ),
    (
      select topics.updated_at
      from public.community_topics as topics
      where topics.group_id = target_group_id
      order by topics.updated_at desc
      limit 1
    );
end;
$$;

revoke all on function public.community_list_group_members(uuid) from public, anon, authenticated;
revoke all on function public.community_group_sltc_history(uuid) from public, anon, authenticated;
revoke all on function public.community_group_profile_stats(uuid) from public, anon, authenticated;

grant execute on function public.community_list_group_members(uuid) to authenticated;
grant execute on function public.community_group_sltc_history(uuid) to authenticated;
grant execute on function public.community_group_profile_stats(uuid) to authenticated;
