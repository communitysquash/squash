-- Claimed seeded players become full members (migration 168).
--
-- Seeded profiles (154) are identical to regular members
-- once claimed: the membership is a normal direct row, as if
-- invite + join had been clicked. This migration:
--   1. backfills direct member rows for every seeded profile
--      already claimed by an account (existing stronger
--      direct roles e.g. owner are preserved),
--   2. adds a trigger on member_profiles so that when a
--      profile gets linked/claimed, direct rows are created
--      for all seeded groups of that profile, and
--   3. adds a trigger on community_group_players so that a
--      profile seeded after it was claimed gets its direct
--      row immediately.
-- Unclaimed seeded profiles stay as seeded rows awaiting a
-- claim; on claim they convert the same way. Member counts
-- already de-duplicate seeded-claimed against direct rows.

insert into public.community_group_members (group_id, user_id, role, invited_by)
select
  seeded.group_id,
  profile.user_id,
  'member',
  seeded.added_by
from public.community_group_players as seeded
join public.member_profiles as profile
  on public.community_resolve_player_key(profile.player_key) =
    seeded.player_key
on conflict (group_id, user_id) do nothing;

create function public.community_sync_seeded_group_membership()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_table_name = 'member_profiles' then
    if new.player_key is null then
      return new;
    end if;
    insert into public.community_group_members (group_id, user_id, role, invited_by)
    select
      seeded.group_id,
      new.user_id,
      'member',
      seeded.added_by
    from public.community_group_players as seeded
    where seeded.player_key =
      public.community_resolve_player_key(new.player_key)
    on conflict (group_id, user_id) do nothing;
    return new;
  end if;

  if tg_table_name = 'community_group_players' then
    insert into public.community_group_members (group_id, user_id, role, invited_by)
    select
      new.group_id,
      profile.user_id,
      'member',
      new.added_by
    from public.member_profiles as profile
    where public.community_resolve_player_key(profile.player_key) =
      new.player_key
    on conflict (group_id, user_id) do nothing;
    return new;
  end if;

  return new;
end;
$$;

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

revoke all on function public.community_sync_seeded_group_membership()
  from public, anon, authenticated;
