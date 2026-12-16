-- Seeded group players (migration 154; supersedes the unapplied
-- 153 direct user-add, which is deleted with this change).
--
-- Groups can be seeded with player profiles (canonical
-- player_keys) that have not been claimed by a member account
-- yet -- typically everyone who represented the group in SLTC.
-- community_group_players holds those seeds. A member whose
-- linked player profile is seeded is treated as a group member
-- (role 'member') by community_group_role, so list/profile
-- my_role, forum tabs and entered-group access all follow from
-- the one central check, and member counts include seeded
-- players not yet claimed by a direct member.
--
-- Site admins seed/unseed players from the Groups page admin
-- seeding panel (community_admin_add/remove_group_player);
-- community_list_group_seed_players feeds search and profiles.

create table public.community_group_players (
  group_id uuid not null references public.community_groups (group_id) on delete cascade,
  player_key text not null references public.community_players (player_key),
  added_by uuid not null references auth.users (id),
  added_at timestamptz not null default now(),
  primary key (group_id, player_key)
);

alter table public.community_group_players enable row level security;

revoke all on public.community_group_players from public, anon, authenticated;

create or replace function public.community_group_role(target_group_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (
      select members.role
      from public.community_group_members as members
      where members.group_id = target_group_id
        and members.user_id = (select auth.uid())
    ),
    (
      select 'member'
      from public.community_group_players as seeded
      join public.member_profiles as profile
        on profile.user_id = (select auth.uid())
      where seeded.group_id = target_group_id
        and seeded.player_key =
          public.community_resolve_player_key(profile.player_key)
      limit 1
    )
  );
$$;

create or replace function public.community_list_groups()
returns table (
  group_id uuid,
  name text,
  slug text,
  description text,
  creator_name text,
  member_count bigint,
  my_role text,
  my_request_status text,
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

  return query
  select
    groups.group_id,
    groups.name,
    groups.slug,
    groups.description,
    public.community_member_name(groups.created_by),
    (
      (select count(*) from public.community_group_members as members
        where members.group_id = groups.group_id)
      +
      (select count(*) from public.community_group_players as seeded
        where seeded.group_id = groups.group_id
          and not exists (
            select 1
            from public.community_group_members as members
            join public.member_profiles as profile
              on profile.user_id = members.user_id
            where members.group_id = seeded.group_id
              and public.community_resolve_player_key(profile.player_key) =
                seeded.player_key
          ))
    ),
    public.community_group_role(groups.group_id),
    (
      select requests.kind || ':' || requests.status
      from public.community_group_requests as requests
      where requests.group_id = groups.group_id
        and requests.user_id = (select auth.uid())
      order by requests.created_at desc
      limit 1
    ),
    groups.created_at
  from public.community_groups as groups
  order by groups.name;
end;
$$;

create or replace function public.community_get_group(target_group_id uuid)
returns table (
  group_id uuid,
  name text,
  slug text,
  description text,
  creator_name text,
  member_count bigint,
  my_role text,
  my_request_status text,
  created_at timestamptz,
  deletion_requested_at timestamptz,
  deletion_requested_by uuid,
  deletion_requested_by_name text,
  logo_path text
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
    groups.group_id,
    groups.name,
    groups.slug,
    groups.description,
    public.community_member_name(groups.created_by),
    (
      (select count(*) from public.community_group_members as members
        where members.group_id = groups.group_id)
      +
      (select count(*) from public.community_group_players as seeded
        where seeded.group_id = groups.group_id
          and not exists (
            select 1
            from public.community_group_members as members
            join public.member_profiles as profile
              on profile.user_id = members.user_id
            where members.group_id = seeded.group_id
              and public.community_resolve_player_key(profile.player_key) =
                seeded.player_key
          ))
    ),
    public.community_group_role(groups.group_id),
    (
      select requests.kind || ':' || requests.status
      from public.community_group_requests as requests
      where requests.group_id = groups.group_id
        and requests.user_id = (select auth.uid())
      order by requests.created_at desc
      limit 1
    ),
    groups.created_at,
    groups.deletion_requested_at,
    groups.deletion_requested_by,
    public.community_member_name(groups.deletion_requested_by),
    groups.logo_path
  from public.community_groups as groups
  where groups.group_id = target_group_id;
end;
$$;

create function public.community_admin_add_group_player(
  target_group_id uuid,
  target_player_key text
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  clean_name text := btrim(coalesce(target_player_key, ''));
  resolved_key text;
  added_count integer := 0;
begin
  if not public.is_member_admin() then
    raise exception 'Site admins only can seed group players';
  end if;
  if clean_name = '' then
    raise exception 'Choose a player to seed';
  end if;
  if not exists (
    select 1 from public.community_groups
    where group_id = target_group_id
  ) then
    raise exception 'Group not found';
  end if;

  resolved_key := public.community_resolve_player_key(lower(clean_name));

  insert into public.community_players (player_key, display_name, provisional)
  values (resolved_key, clean_name, true)
  on conflict (player_key) do nothing;

  insert into public.community_group_players (group_id, player_key, added_by)
  values (target_group_id, resolved_key, (select auth.uid()))
  on conflict (group_id, player_key) do nothing;
  get diagnostics added_count = row_count;

  update public.community_group_requests
  set
    status = 'accepted',
    responded_at = now(),
    responded_by = (select auth.uid())
  where group_id = target_group_id
    and status = 'pending'
    and user_id = (
      select profile.user_id
      from public.member_profiles as profile
      where public.community_resolve_player_key(profile.player_key) =
        resolved_key
      order by profile.user_id
      limit 1
    );

  return added_count > 0;
end;
$$;

create function public.community_admin_remove_group_player(
  target_group_id uuid,
  target_player_key text
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  resolved_key text;
  removed_count integer := 0;
begin
  if not public.is_member_admin() then
    raise exception 'Site admins only can seed group players';
  end if;

  resolved_key := public.community_resolve_player_key(
    lower(btrim(coalesce(target_player_key, '')))
  );

  delete from public.community_group_players
  where group_id = target_group_id
    and player_key = resolved_key;
  get diagnostics removed_count = row_count;

  return removed_count > 0;
end;
$$;

create function public.community_list_group_seed_players()
returns table (
  group_id uuid,
  player_key text,
  display_name text,
  claimed_user_id uuid,
  level integer,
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

  return query
  select
    seeded.group_id,
    seeded.player_key,
    coalesce(players.display_name, seeded.player_key),
    claimed.user_id,
    coalesce(summary.level, 1),
    exists (
      select 1
      from public.community_presence as presence
      where presence.last_seen_at >= now() - interval '15 minutes'
        and (
          presence.user_id = claimed.user_id
          or presence.player_key = seeded.player_key
        )
    ),
    coalesce(claimed.share_competition_stats, true)
  from public.community_group_players as seeded
  left join public.community_players as players
    on players.player_key = seeded.player_key
  left join lateral (
    select profile.user_id, profile.share_competition_stats
    from public.member_profiles as profile
    where public.community_resolve_player_key(profile.player_key) =
      seeded.player_key
    order by profile.user_id
    limit 1
  ) as claimed on true
  left join public.player_summaries as summary
    on public.community_resolve_player_key(summary.player_key) =
      seeded.player_key
  order by seeded.group_id, lower(coalesce(players.display_name, seeded.player_key));
end;
$$;

revoke all on function public.community_list_groups() from public, anon, authenticated;
revoke all on function public.community_get_group(uuid) from public, anon, authenticated;
revoke all on function public.community_admin_add_group_player(uuid, text) from public, anon, authenticated;
revoke all on function public.community_admin_remove_group_player(uuid, text) from public, anon, authenticated;
revoke all on function public.community_list_group_seed_players() from public, anon, authenticated;

grant execute on function public.community_list_groups() to authenticated;
grant execute on function public.community_get_group(uuid) to authenticated;
grant execute on function public.community_admin_add_group_player(uuid, text) to authenticated;
grant execute on function public.community_admin_remove_group_player(uuid, text) to authenticated;
grant execute on function public.community_list_group_seed_players() to authenticated;
