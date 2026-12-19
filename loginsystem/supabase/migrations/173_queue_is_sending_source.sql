-- Queue is the sending source (migration 173).
--
-- The SquashLevels feed now sends only pending queue rows
-- (171): a result can only go out once, from the exact
-- payload Paul checked in the queue. The Edge Function
-- marks each returned fixture exported after building the
-- response (service-role call below), so later pulls never
-- resend it -- unless the match is corrected afterwards,
-- which re-pends the same fixture row (same FixtureID,
-- fresh payload) for one more send. The pause switch (171)
-- still blocks the feed entirely while on. The days
-- parameter is retained for compatibility but no longer
-- filters: pending rows are always returned, newest queue
-- state first by match date.

create or replace function public.community_sltc_results_feed(
  days_count integer default 3
)
returns table (
  fixture_id bigint,
  match_date date,
  match_time time,
  player1_name text,
  player1_id text,
  player1_privacy boolean,
  player2_name text,
  player2_id text,
  player2_privacy boolean,
  results text,
  matchtype text,
  feed_updated_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from public.community_sltc_export_state
    where singleton and paused
  ) then
    return;
  end if;

  return query
  select
    queue.fixture_id,
    queue.match_date,
    queue.match_time,
    queue.player1_name,
    queue.player1_id,
    queue.player1_privacy,
    queue.player2_name,
    queue.player2_id,
    queue.player2_privacy,
    queue.results,
    queue.matchtype,
    queue.queued_at
  from public.community_sltc_export_queue as queue
  where queue.status = 'pending'
  order by queue.match_date, queue.fixture_id;
end;
$$;

revoke all on function public.community_sltc_results_feed(integer)
  from public, anon, authenticated;

grant execute on function public.community_sltc_results_feed(integer)
  to service_role;

create or replace function public.community_admin_mark_sltc_exported(
  fixture_ids bigint[]
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  marked_count integer := 0;
begin
  if not public.is_member_admin()
     and coalesce(auth.jwt() ->> 'role', '') <> 'service_role' then
    raise exception 'Site admins only can mark results exported';
  end if;

  update public.community_sltc_export_queue
  set status = 'exported', exported_at = now()
  where fixture_id = any (coalesce(fixture_ids, '{}'::bigint[]))
    and status = 'pending';
  get diagnostics marked_count = row_count;

  return marked_count;
end;
$$;

revoke all on function public.community_admin_mark_sltc_exported(bigint[])
  from public, anon, authenticated;

grant execute on function public.community_admin_mark_sltc_exported(bigint[])
  to authenticated;
