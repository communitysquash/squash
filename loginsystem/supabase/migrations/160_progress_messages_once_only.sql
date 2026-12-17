-- Level-up and title unlock messages happen once (migration 160).
--
-- community_progress_messages rows of kind 'level_up' and
-- 'title' are announcements: reaching a level or unlocking a
-- title should be announced once per player, ever. Points
-- going down and back up (e.g. a spreadsheet re-import, then a
-- restore) previously regenerated the same announcement.
--
-- This migration removes later duplicates (keeping the
-- earliest) and adds a BEFORE INSERT trigger that silently
-- skips any level_up message for a (player, new_level) or
-- title message for a (player, title_id) already announced.
-- Re-syncing an existing activity still works: the sync
-- deletes that activity's messages before reinserting them,
-- so its own announcements are not blocked.

delete from public.community_progress_messages as later
using public.community_progress_messages as earlier
where earlier.player_key = later.player_key
  and earlier.kind = later.kind
  and earlier.message_id < later.message_id
  and (
    (
      later.kind = 'level_up'
      and later.new_level is not null
      and earlier.new_level = later.new_level
    )
    or (
      later.kind = 'title'
      and later.title_id is not null
      and earlier.title_id = later.title_id
    )
  );

create function public.community_progress_message_once_only()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.kind = 'level_up'
     and new.new_level is not null
     and exists (
       select 1
       from public.community_progress_messages as existing
       where existing.player_key = new.player_key
         and existing.kind = 'level_up'
         and existing.new_level = new.new_level
     ) then
    return null;
  end if;

  if new.kind = 'title'
     and new.title_id is not null
     and exists (
       select 1
       from public.community_progress_messages as existing
       where existing.player_key = new.player_key
         and existing.kind = 'title'
         and existing.title_id = new.title_id
     ) then
    return null;
  end if;

  return new;
end;
$$;

drop trigger if exists community_progress_messages_once_only
  on public.community_progress_messages;

create trigger community_progress_messages_once_only
  before insert on public.community_progress_messages
  for each row
  execute function public.community_progress_message_once_only();

revoke all on function public.community_progress_message_once_only()
  from public, anon, authenticated;
