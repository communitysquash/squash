-- Linkable author names in the forums (migration 101).
--
-- community_get_topic gains author_player_key, and the two topic-list
-- functions gain author_player_key (thread starter) and
-- latest_author_player_key. Each is the author's player key when their
-- profile shares competition stats, else null, so the forum can link
-- names to player profiles (post author cards, "Started by", and
-- "latest activity by") without exposing hidden profiles. Bodies copy
-- the latest definitions (baseline get_topic; 068 list functions) with
-- only these columns added.

drop function if exists public.community_get_topic(uuid);
create function public.community_get_topic(target_topic_id uuid)
returns table (
  topic_title text,
  post_id uuid,
  author_user_id uuid,
  author_name text,
  author_player_key text,
  profile_title text,
  level integer,
  post_count bigint,
  created_at timestamptz,
  edited_at timestamptz,
  body text,
  is_removed boolean,
  is_own_post boolean,
  is_moderator boolean,
  is_locked boolean,
  is_sticky boolean,
  approved_avatar_path text
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.community_has_linked_player() then
    raise exception 'A linked player profile is required to enter the forum';
  end if;
  if not exists (
    select 1 from public.community_topics as topic
    where topic.topic_id = target_topic_id
  ) then
    raise exception 'Forum topic not found';
  end if;

  return query
  select
    topic.title,
    posts.post_id,
    posts.author_user_id,
    public.community_member_name(posts.author_user_id),
    case
      when coalesce(profile.share_competition_stats, true)
        then profile.player_key
      else null
    end,
    case
      when profile.role = 'admin' then 'Administrator'
      when profile.is_moderator then 'Moderator'
      else 'Community member'
    end,
    coalesce(summary.level, 1),
    (
      select count(*)
      from public.community_posts as author_posts
      where author_posts.author_user_id = posts.author_user_id
        and not author_posts.is_removed
    ),
    posts.created_at,
    posts.edited_at,
    case when posts.is_removed then '' else posts.body end,
    posts.is_removed,
    posts.author_user_id = (select auth.uid()),
    profile.role = 'admin' or profile.is_moderator,
    topic.is_locked,
    topic.is_sticky,
    avatar.object_path
  from public.community_topics as topic
  join public.community_posts as posts on posts.topic_id = topic.topic_id
  join public.member_profiles as profile on profile.user_id = posts.author_user_id
  left join public.player_summaries as summary on summary.player_key = profile.player_key
  left join lateral (
    select approved.object_path
    from public.community_avatars as approved
    where approved.user_id = posts.author_user_id and approved.status = 'approved'
    order by approved.reviewed_at desc nulls last
    limit 1
  ) as avatar on true
  where topic.topic_id = target_topic_id
  order by posts.created_at, posts.post_id;
end;
$$;

drop function if exists public.community_list_topics();
create function public.community_list_topics()
returns table (
  topic_id uuid,
  title text,
  author_name text,
  created_at timestamptz,
  post_count bigint,
  latest_post_at timestamptz,
  latest_author_name text,
  is_locked boolean,
  is_sticky boolean,
  author_player_key text,
  latest_author_player_key text
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.community_has_linked_player() then
    raise exception 'A linked player profile is required to enter the forum';
  end if;

  return query
  select
    topic.topic_id,
    topic.title,
    public.community_member_name(topic.created_by),
    topic.created_at,
    (
      select count(*)
      from public.community_posts as posts
      where posts.topic_id = topic.topic_id
        and not posts.is_removed
    ),
    latest.created_at,
    public.community_member_name(latest.author_user_id),
    topic.is_locked,
    topic.is_sticky,
    (
      select case
        when coalesce(starter_profile.share_competition_stats, true)
          then starter_profile.player_key
        else null
      end
      from public.member_profiles as starter_profile
      where starter_profile.user_id = topic.created_by
    ),
    (
      select case
        when coalesce(latest_profile.share_competition_stats, true)
          then latest_profile.player_key
        else null
      end
      from public.member_profiles as latest_profile
      where latest_profile.user_id = latest.author_user_id
    )
  from public.community_topics as topic
  join lateral (
    select posts.created_at, posts.author_user_id
    from public.community_posts as posts
    where posts.topic_id = topic.topic_id
      and not posts.is_removed
    order by posts.created_at desc, posts.post_id desc
    limit 1
  ) as latest on true
  where topic.group_id is null
  order by topic.is_sticky desc, topic.updated_at desc, topic.topic_id;
end;
$$;

drop function if exists public.community_list_group_topics(uuid);
create function public.community_list_group_topics(target_group_id uuid)
returns table (
  topic_id uuid,
  title text,
  author_name text,
  created_at timestamptz,
  post_count bigint,
  latest_post_at timestamptz,
  latest_author_name text,
  is_locked boolean,
  is_sticky boolean,
  author_player_key text,
  latest_author_player_key text
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if public.community_group_role(target_group_id) is null
    and not public.is_member_admin() then
    raise exception 'Group members only can view this forum';
  end if;

  return query
  select
    topic.topic_id,
    topic.title,
    public.community_member_name(topic.created_by),
    topic.created_at,
    (
      select count(*)
      from public.community_posts as posts
      where posts.topic_id = topic.topic_id
        and not posts.is_removed
    ),
    latest.created_at,
    public.community_member_name(latest.author_user_id),
    topic.is_locked,
    topic.is_sticky,
    (
      select case
        when coalesce(starter_profile.share_competition_stats, true)
          then starter_profile.player_key
        else null
      end
      from public.member_profiles as starter_profile
      where starter_profile.user_id = topic.created_by
    ),
    (
      select case
        when coalesce(latest_profile.share_competition_stats, true)
          then latest_profile.player_key
        else null
      end
      from public.member_profiles as latest_profile
      where latest_profile.user_id = latest.author_user_id
    )
  from public.community_topics as topic
  join lateral (
    select posts.created_at, posts.author_user_id
    from public.community_posts as posts
    where posts.topic_id = topic.topic_id
      and not posts.is_removed
    order by posts.created_at desc, posts.post_id desc
    limit 1
  ) as latest on true
  where topic.group_id = target_group_id
  order by topic.is_sticky desc, topic.updated_at desc, topic.topic_id;
end;
$$;

revoke all on function public.community_get_topic(uuid) from public, anon, authenticated;
revoke all on function public.community_list_topics() from public, anon, authenticated;
revoke all on function public.community_list_group_topics(uuid) from public, anon, authenticated;

grant execute on function public.community_get_topic(uuid) to authenticated;
grant execute on function public.community_list_topics() to authenticated;
grant execute on function public.community_list_group_topics(uuid) to authenticated;
