-- Latest topic id in group profile stats (migration 113).
--
-- community_group_profile_stats (109) gains latest_topic_id so the
-- group profile's Forum activity panel can link the latest
-- discussion straight to its thread in Community.

drop function if exists public.community_group_profile_stats(uuid);
create function public.community_group_profile_stats(
  target_group_id uuid
)
returns table (
  topic_count bigint,
  post_count bigint,
  latest_topic_title text,
  latest_post_at timestamptz,
  latest_topic_id uuid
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
    ),
    (
      select topics.topic_id
      from public.community_topics as topics
      where topics.group_id = target_group_id
      order by topics.updated_at desc
      limit 1
    );
end;
$$;

revoke all on function public.community_group_profile_stats(uuid) from public, anon, authenticated;
grant execute on function public.community_group_profile_stats(uuid) to authenticated;
