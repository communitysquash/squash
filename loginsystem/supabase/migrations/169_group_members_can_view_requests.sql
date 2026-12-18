-- Group members can view requests; admins manage roles (migration 169).
--
-- community_list_group_requests (068) was group-admins
-- only. The Membership tab is now its own tab that all
-- group members can view; responding to requests and
-- inviting remain group-admin-only in their existing
-- functions. This is the 068 definition with the view
-- permission widened to any effective group member
-- (including seeded claimed members via 154/168).
create or replace function public.community_list_group_requests(target_group_id uuid)
returns table (
  request_id uuid,
  user_id uuid,
  display_name text,
  player_key text,
  kind text,
  requested_by_name text,
  created_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_member_admin()
     and public.community_group_role(target_group_id) is null then
    raise exception 'Group members only can see requests for this group';
  end if;

  return query
  select
    requests.request_id,
    requests.user_id,
    coalesce(profile.display_name, public.community_member_name(requests.user_id)),
    profile.player_key,
    requests.kind,
    public.community_member_name(requests.requested_by),
    requests.created_at
  from public.community_group_requests as requests
  left join public.member_profiles as profile
    on profile.user_id = requests.user_id
  where requests.group_id = target_group_id
    and requests.status = 'pending'
  order by requests.created_at;
end;
$$;

revoke all on function public.community_list_group_requests(uuid) from public, anon, authenticated;

grant execute on function public.community_list_group_requests(uuid) to authenticated;

-- Role management moves to the Membership tab: group admins
-- (owner/admin role, or site admin) can set a member's role
-- to admin, captain or member (captain was previously
-- rejected by the 068 definition despite the UI offering
-- it). The owner/founder row itself cannot be changed here
-- (founder changes go through transfer/set-owner). Seeded
-- claimed members get a direct row with the chosen role.

create or replace function public.community_set_group_member_role(
  target_group_id uuid,
  target_user_id uuid,
  target_role text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_member_admin()
     and public.community_group_role(target_group_id) not in ('owner', 'admin') then
    raise exception 'Group admins only can change member roles';
  end if;
  if target_role not in ('admin', 'captain', 'member') then
    raise exception 'Group role must be admin, captain or member';
  end if;
  if target_user_id = (select auth.uid())
     and not public.is_member_admin() then
    raise exception 'You cannot change your own role';
  end if;
  if exists (
    select 1 from public.community_group_members
    where group_id = target_group_id
      and user_id = target_user_id
      and role = 'owner'
  ) then
    raise exception 'The group owner role cannot be changed';
  end if;
  if not exists (
    select 1
    from public.member_profiles
    where user_id = target_user_id and player_key is not null
  ) then
    raise exception 'That member does not have a linked player profile';
  end if;
  if not exists (
    select 1
    from public.community_group_members as members
    where members.group_id = target_group_id
      and members.user_id = target_user_id
  ) and not exists (
    select 1
    from public.community_group_players as seeded
    join public.member_profiles as profile
      on profile.user_id = target_user_id
    where seeded.group_id = target_group_id
      and seeded.player_key =
        public.community_resolve_player_key(profile.player_key)
  ) then
    raise exception 'That user is not a member of this group';
  end if;

  insert into public.community_group_members (group_id, user_id, role, invited_by)
  values (target_group_id, target_user_id, target_role, (select auth.uid()))
  on conflict (group_id, user_id) do update
    set role = excluded.role;

  update public.community_group_players as seeded
  set role = target_role
  from public.member_profiles as profile
  where profile.user_id = target_user_id
    and seeded.group_id = target_group_id
    and seeded.player_key =
      public.community_resolve_player_key(profile.player_key);
end;
$$;

revoke all on function public.community_set_group_member_role(uuid, uuid, text)
  from public, anon, authenticated;

grant execute on function public.community_set_group_member_role(uuid, uuid, text)
  to authenticated;

-- Seeded profiles are full members in every way (migration 169 additions).
-- Roles can be held by seeded profiles (claimed or not); squad
-- entry can include seeded profiles who have no account yet.

alter table public.community_group_players
  add column if not exists role text not null default 'member'
    check (role in ('member', 'captain', 'admin'));

alter table public.community_sltc_entries
  add column if not exists squad_player_keys text[] not null default '{}';

create or replace function public.community_group_role(target_group_id uuid)
returns text
language sql stable security definer set search_path = ''
as $$
  select coalesce(
    (select members.role from public.community_group_members as members
      where members.group_id = target_group_id and members.user_id = (select auth.uid())),
    (select seeded.role from public.community_group_players as seeded
      join public.member_profiles as profile on profile.user_id = (select auth.uid())
      where seeded.group_id = target_group_id
        and seeded.player_key = public.community_resolve_player_key(profile.player_key)
      limit 1)
  );
$$;

create or replace function public.community_sync_seeded_group_membership()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  if tg_table_name = 'member_profiles' then
    if new.player_key is null then return new; end if;
    insert into public.community_group_members (group_id, user_id, role, invited_by)
    select seeded.group_id, new.user_id, seeded.role, seeded.added_by
    from public.community_group_players as seeded
    where seeded.player_key = public.community_resolve_player_key(new.player_key)
    on conflict (group_id, user_id) do nothing;
    return new;
  end if;
  if tg_table_name = 'community_group_players' then
    insert into public.community_group_members (group_id, user_id, role, invited_by)
    select new.group_id, profile.user_id, new.role, new.added_by
    from public.member_profiles as profile
    where public.community_resolve_player_key(profile.player_key) = new.player_key
    on conflict (group_id, user_id) do nothing;
    return new;
  end if;
  return new;
end;
$$;

create function public.community_admin_set_group_player_role(
  target_group_id uuid, target_player_key text, target_role text
)
returns void language plpgsql security definer set search_path = ''
as $$
declare resolved_key text := public.community_resolve_player_key(lower(btrim(coalesce(target_player_key, ''))));
begin
  if not public.is_member_admin() and public.community_group_role(target_group_id) not in ('owner', 'admin') then
    raise exception 'Group admins only can set seeded player roles';
  end if;
  if target_role not in ('admin', 'captain', 'member') then
    raise exception 'Group role must be admin, captain or member';
  end if;
  if not exists (select 1 from public.community_group_players where group_id = target_group_id and player_key = resolved_key) then
    raise exception 'That player is not seeded in this group';
  end if;
  update public.community_group_players set role = target_role
  where group_id = target_group_id and player_key = resolved_key;
  update public.community_group_members as members set role = target_role
  from public.member_profiles as profile
  where members.group_id = target_group_id and profile.user_id = members.user_id
    and public.community_resolve_player_key(profile.player_key) = resolved_key
    and members.role <> 'owner';
end;
$$;

revoke all on function public.community_admin_set_group_player_role(uuid, text, text) from public, anon, authenticated;
grant execute on function public.community_admin_set_group_player_role(uuid, text, text) to authenticated;
revoke all on function public.community_sync_seeded_group_membership() from public, anon, authenticated;

drop trigger if exists community_sync_seeded_on_profile_link
  on public.member_profiles;
create trigger community_sync_seeded_on_profile_link
  after insert or update of player_key on public.member_profiles
  for each row
  execute function public.community_sync_seeded_group_membership();

drop trigger if exists community_sync_seeded_on_seed
  on public.community_group_players;
create trigger community_sync_seeded_on_seed
  after insert on public.community_group_players
  for each row
  execute function public.community_sync_seeded_group_membership();
create or replace function public.community_enter_sltc_profiles(
  target_event_id uuid,
  target_group_id uuid,
  squad_user_ids uuid[],
  squad_player_keys text[] default '{}'
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  event_record record;
  new_entry_id uuid;
  resolved_squad_keys text[];
  total_squad_count integer;
begin
  if not (public.is_member_admin() or public.community_group_role(target_group_id) in ('owner', 'admin', 'captain')) then
    raise exception 'Group admins and captains only can enter a group into an event';
  end if;

  select * into event_record
  from public.community_sltc_events
  where event_id = target_event_id;
  if not found then
    raise exception 'Event not found';
  end if;
  if now() > event_record.entry_deadline then
    raise exception 'Entry for this event has closed';
  end if;
  if squad_player_keys is null then
    squad_player_keys := '{}';
  end if;
  select coalesce(array_agg(distinct public.community_resolve_player_key(lower(btrim(k))) order by 1), '{}')
    into resolved_squad_keys
    from unnest(squad_player_keys) as k(key)
    where btrim(k.key) <> '';
  if exists (
    select 1 from unnest(resolved_squad_keys) as k(key)
    where not exists (
      select 1 from public.community_group_players as seeded
      where seeded.group_id = target_group_id and seeded.player_key = k.key
    )
  ) then
    raise exception 'Squad profiles must be seeded players of this group';
  end if;
  select count(*) into total_squad_count from (
    select public.community_resolve_player_key(profile.player_key) as person_key
    from public.member_profiles as profile
    where profile.user_id = any (coalesce(squad_user_ids, '{}'::uuid[]))
    union
    select k.key from unnest(resolved_squad_keys) as k(key)
  ) as persons;
  if total_squad_count not between 1 and 5 then
    raise exception 'Squads must have between 1 and 5 players';
  end if;
  if cardinality(squad_user_ids)
    <> (select count(distinct squad_id) from unnest(squad_user_ids) as squad_id) then
    raise exception 'Squads cannot list the same player twice';
  end if;
  if exists (
    select 1
    from unnest(squad_user_ids) as squad_id
    where not exists (
      select 1 from public.community_group_members as members
      where (members.group_id = target_group_id
        and members.user_id = squad_id)
         or exists (
           select 1
           from public.community_group_players as seeded
           join public.member_profiles as profile
             on profile.user_id = squad_id
           where seeded.group_id = target_group_id
             and seeded.player_key =
               public.community_resolve_player_key(profile.player_key)
         )
    )
  ) then
    raise exception 'Every squad player must be a member of the group';
  end if;

  insert into public.community_sltc_entries (
    event_id,
    group_id,
    entered_by,
    squad_user_ids,
    squad_player_keys,
    entered_at,
    updated_at
  ) values (
    target_event_id,
    target_group_id,
    (select auth.uid()),
    squad_user_ids,
    resolved_squad_keys,
    now(),
    now()
  )
  on conflict (event_id, group_id) do update
  set
    entered_by = excluded.entered_by,
    squad_user_ids = excluded.squad_user_ids,
    squad_player_keys = excluded.squad_player_keys,
    updated_at = now()
  returning entry_id into new_entry_id;

  return new_entry_id;
end;
$$;

revoke all on function public.community_enter_sltc_profiles(uuid, uuid, uuid[], text[]) from public, anon, authenticated;

grant execute on function public.community_enter_sltc_profiles(uuid, uuid, uuid[], text[]) to authenticated;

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
    coalesce(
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
      '{}'::text[]
    ) || coalesce(
      (
        select array_agg(
          coalesce(players.display_name, seeded.key)
          order by seeded.keypos
        )
        from unnest(entries.squad_player_keys)
          with ordinality as seeded(key, keypos)
        left join public.community_players as players
          on players.player_key = seeded.key
      ),
      '{}'::text[]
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

revoke all on function public.community_list_sltc_entries(uuid) from public, anon, authenticated;

grant execute on function public.community_list_sltc_entries(uuid) to authenticated;
