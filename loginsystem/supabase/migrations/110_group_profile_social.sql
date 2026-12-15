-- Group profile social features (migration 110).
--
-- community_group_shouts: a shout box on every group profile, like
-- player profile shouts. Authors need the leave_profile_shout power;
-- removal is soft and allowed for the author, group owner/admins,
-- site admins and moderators.
-- community_group_feed: one timeline for the profile Activity tab
-- (joins, topics, shouts, SLTC entries) for any signed-in viewer.
-- community_update_group_description: owner/group-admins/site admins
-- can edit the group's description (its founding story) in place.

create table public.community_group_shouts (
  shout_id bigint generated always as identity primary key,
  group_id uuid not null references public.community_groups (group_id) on delete cascade,
  author_user_id uuid not null references auth.users (id) on delete cascade,
  body text not null check (char_length(btrim(body)) between 1 and 500),
  is_removed boolean not null default false,
  created_at timestamptz not null default now()
);

create index if not exists community_group_shouts_group_idx
  on public.community_group_shouts (group_id, created_at desc, shout_id desc);

alter table public.community_group_shouts enable row level security;
revoke all on public.community_group_shouts from public, anon, authenticated;

create or replace function public.community_list_group_shouts(
  target_group_id uuid,
  limit_count integer default 50
)
returns table (
  shout_id bigint,
  author_name text,
  author_player_key text,
  author_level integer,
  body text,
  is_removed boolean,
  is_own boolean,
  can_remove boolean,
  created_at timestamptz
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
    shouts.shout_id,
    public.community_member_name(shouts.author_user_id),
    case
      when coalesce(profile.share_competition_stats, true)
        then public.community_resolve_player_key(profile.player_key)
      else null
    end,
    coalesce(summary.level, 1),
    case when shouts.is_removed then '' else shouts.body end,
    shouts.is_removed,
    shouts.author_user_id = (select auth.uid()),
    shouts.author_user_id = (select auth.uid())
      or public.is_member_admin()
      or coalesce(profile.is_moderator, false)
      or public.community_group_role(target_group_id) in ('owner', 'admin'),
    shouts.created_at
  from public.community_group_shouts as shouts
  left join public.member_profiles as profile
    on profile.user_id = shouts.author_user_id
  left join public.player_summaries as summary
    on summary.player_key = public.community_resolve_player_key(profile.player_key)
  where shouts.group_id = target_group_id
  order by shouts.created_at desc, shouts.shout_id desc
  limit greatest(1, least(coalesce(limit_count, 50), 200));
end;
$$;

create or replace function public.community_add_group_shout(
  target_group_id uuid,
  shout_body text
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  new_shout_id bigint;
begin
  if not public.community_has_linked_player() then
    raise exception 'A linked player profile is required to post on a group';
  end if;
  if not public.community_can_use('leave_profile_shout') then
    raise exception 'Shout posting unlocks at level 3';
  end if;
  if not exists (select 1 from public.community_groups where group_id = target_group_id) then
    raise exception 'Group not found';
  end if;
  if char_length(btrim(shout_body)) not between 1 and 500 then
    raise exception 'Shouts must be between 1 and 500 characters';
  end if;

  insert into public.community_group_shouts (group_id, author_user_id, body)
  values (target_group_id, (select auth.uid()), btrim(shout_body))
  returning shout_id into new_shout_id;

  return new_shout_id;
end;
$$;

create or replace function public.community_remove_group_shout(
  target_shout_id bigint
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  shout_group_id uuid;
  shout_author uuid;
begin
  select shouts.group_id, shouts.author_user_id
  into shout_group_id, shout_author
  from public.community_group_shouts as shouts
  where shouts.shout_id = target_shout_id;

  if not found then
    raise exception 'Shout not found';
  end if;

  if shout_author <> (select auth.uid())
     and not public.is_member_admin()
     and not exists (
       select 1 from public.member_profiles as profile
       where profile.user_id = (select auth.uid()) and profile.is_moderator
     )
     and public.community_group_role(shout_group_id) not in ('owner', 'admin') then
    raise exception 'Only the author, group admins, moderators and site admins can remove a shout';
  end if;

  update public.community_group_shouts as shouts
  set is_removed = true
  where shouts.shout_id = target_shout_id;
end;
$$;

create or replace function public.community_group_feed(
  target_group_id uuid,
  limit_count integer default 50
)
returns table (
  kind text,
  actor_name text,
  detail text,
  created_at timestamptz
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
  (
    select
      'joined'::text,
      coalesce(profile.display_name, public.community_member_name(members.user_id)),
      'joined the group',
      members.joined_at
    from public.community_group_members as members
    left join public.member_profiles as profile
      on profile.user_id = members.user_id
    where members.group_id = target_group_id

    union all

    select
      'topic'::text,
      public.community_member_name(topics.created_by),
      'started “' || topics.title || '”',
      topics.created_at
    from public.community_topics as topics
    where topics.group_id = target_group_id

    union all

    select
      'shout'::text,
      public.community_member_name(shouts.author_user_id),
      case
        when shouts.is_removed then 'left a shout (removed)'
        else 'shouted: ' || left(shouts.body, 120)
      end,
      shouts.created_at
    from public.community_group_shouts as shouts
    where shouts.group_id = target_group_id

    union all

    select
      'sltc'::text,
      public.community_member_name(entries.entered_by),
      'entered the group for ' || events.title,
      entries.entered_at
    from public.community_sltc_entries as entries
    join public.community_sltc_events as events
      on events.event_id = entries.event_id
    where entries.group_id = target_group_id
  )
  order by created_at desc
  limit greatest(1, least(coalesce(limit_count, 50), 200));
end;
$$;

create or replace function public.community_update_group_description(
  target_group_id uuid,
  new_description text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_member_admin()
     and public.community_group_role(target_group_id) not in ('owner', 'admin') then
    raise exception 'Group admins only can edit the group description';
  end if;
  if char_length(coalesce(new_description, '')) > 2000 then
    raise exception 'Descriptions must be at most 2000 characters';
  end if;

  update public.community_groups as groups
  set description = nullif(btrim(coalesce(new_description, '')), '')
  where groups.group_id = target_group_id;

  if not found then
    raise exception 'Group not found';
  end if;
end;
$$;

revoke all on function public.community_list_group_shouts(uuid, integer) from public, anon, authenticated;
revoke all on function public.community_add_group_shout(uuid, text) from public, anon, authenticated;
revoke all on function public.community_remove_group_shout(bigint) from public, anon, authenticated;
revoke all on function public.community_group_feed(uuid, integer) from public, anon, authenticated;
revoke all on function public.community_update_group_description(uuid, text) from public, anon, authenticated;

grant execute on function public.community_list_group_shouts(uuid, integer) to authenticated;
grant execute on function public.community_add_group_shout(uuid, text) to authenticated;
grant execute on function public.community_remove_group_shout(bigint) to authenticated;
grant execute on function public.community_group_feed(uuid, integer) to authenticated;
grant execute on function public.community_update_group_description(uuid, text) to authenticated;
