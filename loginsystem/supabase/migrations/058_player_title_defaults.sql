-- Default titles for player profiles (migration 058).
--
-- A player profile with no linked member account has nobody to choose a
-- title, so it now shows the highest ranked title it has unlocked, or
-- Community Member when it has none. Once a profile is linked, the chosen
-- title (member_profiles.selected_title_id) is authoritative and new
-- unlocks do not change it until the member chooses again in My Account.

create or replace function public.community_player_selected_title(
  target_player_key text
)
returns table (title text, rank integer)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  resolved_key text := public.community_resolve_player_key(target_player_key);
  linked_profile record;
  linked_found boolean := false;
  chosen_title text;
  chosen_rank integer;
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required to view player titles';
  end if;

  if exists (
    select 1
    from public.member_profiles as profile
    where public.community_resolve_player_key(profile.player_key) = resolved_key
      and not profile.share_competition_stats
      and profile.user_id <> (select auth.uid())
  ) and not public.is_member_admin() then
    raise exception 'This player profile is not available';
  end if;

  -- Linked profiles show the title the member chose; it sticks until they
  -- change it in My Account.
  for linked_profile in
    select profile.user_id, profile.role, profile.selected_title_id
    from public.member_profiles as profile
    where public.community_resolve_player_key(profile.player_key) = resolved_key
  loop
    linked_found := true;

    if linked_profile.selected_title_id is null then
      continue;
    end if;

    select catalog.title, catalog.rank
    into chosen_title, chosen_rank
    from public.community_titles as catalog
    where catalog.title_id = linked_profile.selected_title_id
      and (
        linked_profile.role = 'admin'
        or exists (
          select 1
          from public.community_title_awards as award
          where award.user_id = linked_profile.user_id
            and award.title_id = catalog.title_id
        )
      )
    limit 1;

    if chosen_title is not null then
      exit;
    end if;
  end loop;

  if chosen_title is not null then
    return query select chosen_title, chosen_rank;
    return;
  end if;

  if linked_found then
    return;
  end if;

  -- Unlinked profiles default to the highest ranked title they have
  -- unlocked (lowest rank number), falling back to Community Member.
  select catalog.title, catalog.rank
  into chosen_title, chosen_rank
  from public.community_title_awards as award
  join public.community_titles as catalog
    on catalog.title_id = award.title_id
  where award.player_key is not null
    and public.community_resolve_player_key(award.player_key) = resolved_key
  order by catalog.rank asc, catalog.title asc
  limit 1;

  if chosen_title is not null then
    return query select chosen_title, chosen_rank;
    return;
  end if;

  return query
  select catalog.title, catalog.rank
  from public.community_titles as catalog
  where lower(btrim(catalog.title)) in ('community member', 'first community member')
     or catalog.title_id = 'community-member'
  order by
    (lower(btrim(catalog.title)) in ('community member', 'first community member')) desc,
    (catalog.title_id = 'community-member') desc,
    catalog.rank asc,
    catalog.title asc
  limit 1;
end;
$$;

revoke all on function public.community_player_selected_title(text)
  from public, anon, authenticated;
grant execute on function public.community_player_selected_title(text)
  to authenticated;
