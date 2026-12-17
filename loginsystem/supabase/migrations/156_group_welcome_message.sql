-- Group welcome message (migration 156).
--
-- community_groups gains welcome_message, shown at the top of
-- the inside-group Overview and on the public profile below
-- the description. The group owner (or a site admin) sets it
-- from the group's Admin tab via
-- community_set_group_welcome_message. community_get_group
-- returns welcome_message (recreated here with the new column).

alter table public.community_groups
  add column if not exists welcome_message text not null default ''
    check (char_length(welcome_message) <= 1000);

drop function if exists public.community_get_group(uuid);

create function public.community_get_group(target_group_id uuid)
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
  logo_path text,
  welcome_message text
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
    groups.logo_path,
    groups.welcome_message
  from public.community_groups as groups
  where groups.group_id = target_group_id;
end;
$$;

create function public.community_set_group_welcome_message(
  target_group_id uuid,
  new_welcome_message text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  clean_message text := btrim(coalesce(new_welcome_message, ''));
begin
  if public.community_group_role(target_group_id) <> 'owner'
     and not public.is_member_admin() then
    raise exception 'Only the group owner can set the welcome message';
  end if;
  if char_length(clean_message) > 1000 then
    raise exception 'Welcome messages must be at most 1000 characters';
  end if;

  update public.community_groups as groups
  set welcome_message = clean_message
  where groups.group_id = target_group_id;

  if not found then
    raise exception 'Group not found';
  end if;
end;
$$;

revoke all on function public.community_get_group(uuid) from public, anon, authenticated;
revoke all on function public.community_set_group_welcome_message(uuid, text) from public, anon, authenticated;

grant execute on function public.community_get_group(uuid) to authenticated;
grant execute on function public.community_set_group_welcome_message(uuid, text) to authenticated;
