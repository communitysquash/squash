-- Delete a feed message (migration 162).
--
-- Admin tool backend for removing individual player feed
-- items (stats_activity rows and their progress messages)
-- from the Admin panel. This only removes display records:
-- points summaries, levels, titles and awards are untouched.
-- Feed announcements are display history, so unwanted items
-- are removed manually here rather than by rewriting them.

create function public.community_admin_delete_feed_activity(
  target_activity_id bigint
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  deleted_count integer := 0;
begin
  if not public.is_member_admin() then
    raise exception 'Site admins only can delete feed messages';
  end if;

  delete from public.community_progress_messages
  where source_activity_id = target_activity_id;

  delete from public.stats_activity
  where activity_id = target_activity_id;
  get diagnostics deleted_count = row_count;

  return deleted_count > 0;
end;
$$;

revoke all on function public.community_admin_delete_feed_activity(bigint)
  from public, anon, authenticated;

grant execute on function public.community_admin_delete_feed_activity(bigint)
  to authenticated;
