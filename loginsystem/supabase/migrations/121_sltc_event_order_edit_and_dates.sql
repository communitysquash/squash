-- SLTC event order, historic event editing and Season 3 dates
-- (migration 121).
--
-- * community_list_sltc_events now returns soonest first
--   (starts_at ascending) so entry/results interfaces list the
--   next event at the top.
-- * community_update_sltc_event lets a site admin edit any event's
--   title, start, season and notes (historic nights included).
--   The entry deadline follows the start time, as on creation,
--   and the scores window closes at the end of the event day.
-- * The two remaining Season 3 fixture dates are seeded if absent:
--   25 Sep 2026 (played) and 21 May 2027.
-- * community_list_sltc_match_scores now only reports can_remove
--   inside an open scoring window for non-admins (site admins
--   always), so editing tools for old results are not offered to
--   captains/group admins after the window has closed.

drop function if exists public.community_list_sltc_events();
create function public.community_list_sltc_events()
returns table (
  event_id uuid,
  title text,
  event_date date,
  starts_at timestamptz,
  entry_deadline timestamptz,
  notes text,
  entry_count bigint,
  season text,
  scores_close_at timestamptz,
  scores_closed boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.community_has_linked_player() then
    raise exception 'A linked player profile is required to view events';
  end if;

  return query
  select
    events.event_id,
    events.title,
    events.event_date,
    events.starts_at,
    events.entry_deadline,
    events.notes,
    (select count(*) from public.community_sltc_entries as entries
      where entries.event_id = events.event_id),
    events.season,
    events.scores_close_at,
    events.scores_closed
  from public.community_sltc_events as events
  order by events.starts_at asc;
end;
$$;

create or replace function public.community_update_sltc_event(
  target_event_id uuid,
  event_title text,
  event_starts_at timestamptz,
  event_season text default null,
  event_notes text default ''
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_member_admin() then
    raise exception 'Site admins only can edit SLTC events';
  end if;
  if char_length(btrim(coalesce(event_title, ''))) = 0 then
    raise exception 'Event title is required';
  end if;
  if event_starts_at is null then
    raise exception 'Event start time is required';
  end if;
  if not exists (
    select 1 from public.community_sltc_events as events
    where events.event_id = target_event_id
  ) then
    raise exception 'SLTC event not found';
  end if;

  update public.community_sltc_events as events
  set
    title = btrim(event_title),
    starts_at = event_starts_at,
    event_date = (event_starts_at at time zone 'Europe/London')::date,
    entry_deadline = event_starts_at,
    season = nullif(btrim(coalesce(event_season, '')), ''),
    notes = coalesce(event_notes, ''),
    scores_close_at = ((event_starts_at at time zone 'Europe/London')::date + interval '1 day' - interval '1 second')
      at time zone 'Europe/London'
  where events.event_id = target_event_id;
end;
$$;

insert into public.community_sltc_events (title, event_date, starts_at, entry_deadline, notes, season, scores_close_at)
select
  'Squash Levels Team Challenge',
  (fixture.starts_at at time zone 'Europe/London')::date,
  fixture.starts_at,
  fixture.starts_at,
  'Fridays 18:20-21:00. £5 for members / £8.75 for non-members, payable at the venue.',
  'Season 3',
  ((fixture.starts_at at time zone 'Europe/London')::date + interval '1 day' - interval '1 second')
    at time zone 'Europe/London'
from (
  values
    ((timestamp '2026-09-25 18:20:00' at time zone 'Europe/London')),
    ((timestamp '2027-05-21 18:20:00' at time zone 'Europe/London'))
) as fixture(starts_at)
where not exists (
  select 1
  from public.community_sltc_events as events
  where events.starts_at = fixture.starts_at
    and events.season = 'Season 3'
);

create or replace function public.community_list_sltc_match_scores(
  target_event_id uuid
)
returns table (
  match_score_id bigint,
  entry_id uuid,
  group_id uuid,
  group_name text,
  player_user_id uuid,
  player_name text,
  opponent_user_id uuid,
  opponent_name text,
  opponent_entry_id uuid,
  points numeric,
  entered_by_name text,
  can_remove boolean,
  created_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  viewer_group_ids uuid[] := array(
    select members.group_id
    from public.community_group_members as members
    where members.user_id = (select auth.uid())
      and members.role in ('owner', 'admin', 'captain')
  );
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required';
  end if;

  return query
  select
    scores.match_score_id,
    scores.entry_id,
    entries.group_id,
    coalesce(groups.name, entries.team_name),
    scores.player_user_id,
    scores.player_name,
    scores.opponent_user_id,
    scores.opponent_name,
    scores.opponent_entry_id,
    scores.points,
    public.community_member_name(scores.entered_by),
    public.is_member_admin()
      or (
        (entries.group_id = any (viewer_group_ids)
          or scores.entered_by = (select auth.uid()))
        and not events.scores_closed
        and now() >= events.starts_at
        and (events.scores_close_at is null or now() <= events.scores_close_at)
      ),
    scores.created_at
  from public.community_sltc_match_scores as scores
  join public.community_sltc_entries as entries
    on entries.entry_id = scores.entry_id
  join public.community_sltc_events as events
    on events.event_id = scores.event_id
  left join public.community_groups as groups
    on groups.group_id = entries.group_id
  where scores.event_id = target_event_id
  order by scores.created_at, scores.match_score_id;
end;
$$;

revoke all on function public.community_list_sltc_events() from public, anon, authenticated;
revoke all on function public.community_update_sltc_event(uuid, text, timestamptz, text, text) from public, anon, authenticated;
revoke all on function public.community_list_sltc_match_scores(uuid) from public, anon, authenticated;

grant execute on function public.community_list_sltc_events() to authenticated;
grant execute on function public.community_update_sltc_event(uuid, text, timestamptz, text, text) to authenticated;
grant execute on function public.community_list_sltc_match_scores(uuid) to authenticated;
