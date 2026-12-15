-- SLTC team results (migration 112, revised before first application
-- to a captain-entered, match-by-match model).
--
-- History: community_sltc_team_results holds per-season team results
-- seeded from the SLTC spreadsheet (Season 1 placements and squads,
-- Season 2 per-player points, Season 3 current standings with games
-- played). group_id links by exact name match where a group exists;
-- lookups also match by name.
-- Future events: squads are entered before the night (existing
-- entries). On the night, a team captain (a group role the owner
-- appoints, alongside owner/admin) or other group admins record
-- match scores on the group page: their player, the opponent they
-- played (from entered squads, or a typed ad-hoc name for late or
-- unregistered players), and the points their player won. Entry is
-- open from the event start until scores close (end of the event
-- day, Europe/London) unless a site admin locks/unlocks earlier.
-- Team points and placements are derived from the match scores.
-- community_group_sltc_history unions entry rows (with derived
-- placement/points) with historical team results for the profile.

alter table public.community_sltc_events
  add column if not exists season text,
  add column if not exists scores_close_at timestamptz,
  add column if not exists scores_closed boolean not null default false;

update public.community_sltc_events as events
set
  season = coalesce(events.season, 'Season 3'),
  scores_close_at = coalesce(
    events.scores_close_at,
    ((events.starts_at at time zone 'Europe/London')::date + interval '1 day' - interval '1 second')
      at time zone 'Europe/London'
  );

create table if not exists public.community_sltc_match_scores (
  match_score_id bigint generated always as identity primary key,
  event_id uuid not null references public.community_sltc_events (event_id) on delete cascade,
  entry_id uuid not null references public.community_sltc_entries (entry_id) on delete cascade,
  player_user_id uuid references auth.users (id) on delete cascade,
  player_name text not null check (char_length(btrim(player_name)) between 1 and 120),
  opponent_user_id uuid references auth.users (id) on delete set null,
  opponent_name text not null check (char_length(btrim(opponent_name)) between 1 and 120),
  opponent_entry_id uuid references public.community_sltc_entries (entry_id) on delete set null,
  points numeric not null check (points between -100 and 100),
  entered_by uuid not null references auth.users (id) on delete cascade,
  created_at timestamptz not null default now()
);

create index if not exists community_sltc_match_scores_event_idx
  on public.community_sltc_match_scores (event_id, created_at, match_score_id);
create index if not exists community_sltc_match_scores_entry_idx
  on public.community_sltc_match_scores (entry_id, created_at, match_score_id);

alter table public.community_sltc_match_scores enable row level security;
revoke all on public.community_sltc_match_scores from public, anon, authenticated;

create table if not exists public.community_sltc_team_results (
  result_id bigint generated always as identity primary key,
  season text not null,
  team_name text not null,
  group_id uuid references public.community_groups (group_id) on delete set null,
  placement integer check (placement is null or placement >= 1),
  points numeric not null default 0,
  squad_names text[] not null default '{}',
  squad_points jsonb,
  created_at timestamptz not null default now(),
  constraint community_sltc_team_results_season_team_unique unique (season, team_name)
);

create index if not exists community_sltc_team_results_group_idx
  on public.community_sltc_team_results (group_id, season);

alter table public.community_sltc_team_results enable row level security;
revoke all on public.community_sltc_team_results from public, anon, authenticated;

insert into public.community_sltc_team_results (season, team_name, group_id, placement, points, squad_names, squad_points)
values
  ('Season 1', 'Abshooters', (select group_id from public.community_groups where lower(btrim(name)) = lower('Abshooters') limit 1), 1, 87, array['Leo Sharp','Mark Sharp','Dave Fairbrother','Phoebe Griffiths','Scott Griffiths','Paul Martin'], null),
  ('Season 1', 'Misshits', (select group_id from public.community_groups where lower(btrim(name)) = lower('Misshits') limit 1), 2, 74, array['Oscar Fry','Harry Porto','Mark Homeyard','Sam Homeyard','Ted Ironside','Paul Barnard','Seb Cairns-Allen','Lats','Paul Lacey'], null),
  ('Season 1', 'Dobbinators', (select group_id from public.community_groups where lower(btrim(name)) = lower('Dobbinators') limit 1), 3, 50, array['Phoebe Dobbin','Rhys Glide','Liam Dobbin','James Dobbin','Andy Cummings','Vince Dobbin'], null),
  ('Season 1', 'Racket Rebels', (select group_id from public.community_groups where lower(btrim(name)) = lower('Racket Rebels') limit 1), 4, 42, array['Ryan Baker','Luke Page','Ely','Greg Czura','Kiaran','Oscar'], null),
  ('Season 1', 'Balls to the Wall', (select group_id from public.community_groups where lower(btrim(name)) = lower('Balls to the Wall') limit 1), 5, 40, array['Sam White','George Prentice','Dara Murray','Kris Kolandjian','Drew Burley','Sam Williams','Dave Robjohns'], null),
  ('Season 1', 'Across the Generations', (select group_id from public.community_groups where lower(btrim(name)) = lower('Across the Generations') limit 1), 6, 38, array['Alwyn Lewis','Mike Catteral','Michele Farris','Michael Evans','David Christian','Hattie Broadbridge','Ethel Brokenshire','Alex Kershaw','Shaun Keal'], null),
  ('Season 1', 'Court Crusaders', (select group_id from public.community_groups where lower(btrim(name)) = lower('Court Crusaders') limit 1), 7, 21, array['William Clift','Will Miller','Rupert Ford','Geoff Balko','Phoebe Dobbin','Baxter Madden','Isla Glide'], null),
  ('Season 1', 'Team Fish', (select group_id from public.community_groups where lower(btrim(name)) = lower('Team Fish') limit 1), 8, 17, array['Matthew Hartley','Dominic Buckly','Jake Barnard','Mo Mehrkar-McCubbin','Arthur Burt'], null),
  ('Season 1', 'Royal Navy', (select group_id from public.community_groups where lower(btrim(name)) = lower('Royal Navy') limit 1), 9, 17, array['Harriet Delbridge','Matt Parkhouse','Emily McCLean','Sally Ellicott','Jessica Ellicott','Eric Van Onselen','Harry Porto'], null),
  ('Season 1', '16 RA', (select group_id from public.community_groups where lower(btrim(name)) = lower('16 RA') limit 1), 10, 15, array['Marcus Smith','Nick Cade','Jon Ramsey','Richard Kaye','Denish Rai','Robbie Hicks'], null),
  ('Season 2', 'Racket Rebels', (select group_id from public.community_groups where lower(btrim(name)) = lower('Racket Rebels') limit 1), 1, 89, array['Dan Green','Luke Page','Daniel Page','Martin Scheel','Mike Jordan','Greg Czura','Alex Kershaw','Richard Lowton','Ewan Maclean','Ciaran O''Brien','Ewan Wykeham-Martin'], jsonb_build_array(jsonb_build_object('name','Dan Green','points',21),jsonb_build_object('name','Luke Page','points',18),jsonb_build_object('name','Daniel Page','points',12),jsonb_build_object('name','Martin Scheel','points',6),jsonb_build_object('name','Mike Jordan','points',6),jsonb_build_object('name','Greg Czura','points',6),jsonb_build_object('name','Alex Kershaw','points',6),jsonb_build_object('name','Richard Lowton','points',6),jsonb_build_object('name','Ewan Maclean','points',4),jsonb_build_object('name','Ciaran O''Brien','points',2),jsonb_build_object('name','Ewan Wykeham-Martin','points',2))),
  ('Season 2', 'Abshooters', (select group_id from public.community_groups where lower(btrim(name)) = lower('Abshooters') limit 1), 2, 77, array['Mark Sharp','Oscar Fry','Jon Malynn','Leo Sharp','Sean Herbert','Jason Vigiers','Jon Nation','Phoebe Griffiths','David Christian'], jsonb_build_array(jsonb_build_object('name','Mark Sharp','points',17),jsonb_build_object('name','Oscar Fry','points',15),jsonb_build_object('name','Jon Malynn','points',13),jsonb_build_object('name','Leo Sharp','points',9),jsonb_build_object('name','Sean Herbert','points',9),jsonb_build_object('name','Jason Vigiers','points',6),jsonb_build_object('name','Jon Nation','points',4),jsonb_build_object('name','Phoebe Griffiths','points',2),jsonb_build_object('name','David Christian','points',2))),
  ('Season 2', 'Racket Raiders', (select group_id from public.community_groups where lower(btrim(name)) = lower('Racket Raiders') limit 1), 3, 50, array['Sheldon Docker','William Clift','Jessica Ellicott','Nico Phillips','Seb Cairns-Allen','Rob Docker','Alwyn Lewis','Lats','Will Miller','Georgina Miller'], jsonb_build_array(jsonb_build_object('name','Sheldon Docker','points',17),jsonb_build_object('name','William Clift','points',8),jsonb_build_object('name','Jessica Ellicott','points',6),jsonb_build_object('name','Nico Phillips','points',6),jsonb_build_object('name','Seb Cairns-Allen','points',4),jsonb_build_object('name','Rob Docker','points',4),jsonb_build_object('name','Alwyn Lewis','points',4),jsonb_build_object('name','Lats','points',1),jsonb_build_object('name','Will Miller','points',0),jsonb_build_object('name','Georgina Miller','points',0))),
  ('Season 2', 'Squashy Balls', (select group_id from public.community_groups where lower(btrim(name)) = lower('Squashy Balls') limit 1), 4, 48, array['Dan Ngo','Eric Van Onselen','Alwyn Lewis','Will Pallister','Dominic Buckley','Ola Adigun','Ben Smith','Michael Evans','Martin Scheel','Richard Gwilliam','Jon Lott'], jsonb_build_array(jsonb_build_object('name','Dan Ngo','points',14),jsonb_build_object('name','Eric Van Onselen','points',5),jsonb_build_object('name','Alwyn Lewis','points',5),jsonb_build_object('name','Will Pallister','points',5),jsonb_build_object('name','Dominic Buckley','points',4),jsonb_build_object('name','Ola Adigun','points',3),jsonb_build_object('name','Ben Smith','points',3),jsonb_build_object('name','Michael Evans','points',3),jsonb_build_object('name','Martin Scheel','points',3),jsonb_build_object('name','Richard Gwilliam','points',2),jsonb_build_object('name','Jon Lott','points',1))),
  ('Season 2', 'Misshits', (select group_id from public.community_groups where lower(btrim(name)) = lower('Misshits') limit 1), 5, 47, array['Mark Homeyard','Keith Barron','Ewan Maclean','Sam Homeyard','Tomo','George Yeates','Lai Man','Ewan Wykeham-Martin','Paul Holdway','Josh Man'], jsonb_build_array(jsonb_build_object('name','Mark Homeyard','points',7),jsonb_build_object('name','Keith Barron','points',6),jsonb_build_object('name','Ewan Maclean','points',6),jsonb_build_object('name','Sam Homeyard','points',5),jsonb_build_object('name','Tomo','points',4),jsonb_build_object('name','George Yeates','points',4),jsonb_build_object('name','Lai Man','points',4),jsonb_build_object('name','Ewan Wykeham-Martin','points',4),jsonb_build_object('name','Paul Holdway','points',4),jsonb_build_object('name','Josh Man','points',3))),
  ('Season 2', 'Dads and Lads', (select group_id from public.community_groups where lower(btrim(name)) = lower('Dads and Lads') limit 1), 6, 35, array['George Yeates','Jon Ramsey','Will Ramsey','Owen Yeates','Sam Porter','Ben Gilbert','Marcus Smith'], jsonb_build_array(jsonb_build_object('name','George Yeates','points',11),jsonb_build_object('name','Jon Ramsey','points',7),jsonb_build_object('name','Will Ramsey','points',4),jsonb_build_object('name','Owen Yeates','points',4),jsonb_build_object('name','Sam Porter','points',4),jsonb_build_object('name','Ben Gilbert','points',3),jsonb_build_object('name','Marcus Smith','points',2))),
  ('Season 2', 'Dobbinators', (select group_id from public.community_groups where lower(btrim(name)) = lower('Dobbinators') limit 1), 7, 32, array['Ollie Bonnieface','Will Pallister','Matt Handy','Andy Cummings','Harry Porto','Phoebe Dobbin','Ross Goodwin','Liam Dobbin'], jsonb_build_array(jsonb_build_object('name','Ollie Bonnieface','points',7),jsonb_build_object('name','Will Pallister','points',6),jsonb_build_object('name','Matt Handy','points',5),jsonb_build_object('name','Andy Cummings','points',5),jsonb_build_object('name','Harry Porto','points',4),jsonb_build_object('name','Phoebe Dobbin','points',4),jsonb_build_object('name','Ross Goodwin','points',1),jsonb_build_object('name','Liam Dobbin','points',0))),
  ('Season 2', 'Wednesday Bar Boozers', (select group_id from public.community_groups where lower(btrim(name)) = lower('Wednesday Bar Boozers') limit 1), 8, 18, array['Ted Ironside-Smith','George French','Ruth Haggerty','Eric Van','Simon Langdale'], jsonb_build_array(jsonb_build_object('name','Ted Ironside-Smith','points',6),jsonb_build_object('name','George French','points',6),jsonb_build_object('name','Ruth Haggerty','points',3),jsonb_build_object('name','Eric Van','points',3),jsonb_build_object('name','Simon Langdale','points',0))),
  ('Season 2', 'Glendales', (select group_id from public.community_groups where lower(btrim(name)) = lower('Glendales') limit 1), 9, 11, array['Greg Czura','Ely Donnachie','Jamie Dickerson','Ciaran O''Brien'], jsonb_build_array(jsonb_build_object('name','Greg Czura','points',4),jsonb_build_object('name','Ely Donnachie','points',3),jsonb_build_object('name','Jamie Dickerson','points',2),jsonb_build_object('name','Ciaran O''Brien','points',2))),
  ('Season 2', 'Randoms', (select group_id from public.community_groups where lower(btrim(name)) = lower('Randoms') limit 1), 10, 8, array['Mike Catterall','David Christian'], jsonb_build_array(jsonb_build_object('name','Mike Catterall','points',8),jsonb_build_object('name','David Christian','points',0))),
  ('Season 3', 'Independants', (select group_id from public.community_groups where lower(btrim(name)) = lower('Independants') limit 1), 1, 25, array['Rob Docker','Baxter Madden','Sheldon Docker','Alwyn Lewis','Rupert Ford'], jsonb_build_array(jsonb_build_object('name','Rob Docker','points',7,'played',4),jsonb_build_object('name','Baxter Madden','points',7,'played',4),jsonb_build_object('name','Sheldon Docker','points',6,'played',4),jsonb_build_object('name','Alwyn Lewis','points',3,'played',3),jsonb_build_object('name','Rupert Ford','points',2,'played',3))),
  ('Season 3', 'Racket Rebels', (select group_id from public.community_groups where lower(btrim(name)) = lower('Racket Rebels') limit 1), 2, 23, array['Dan Green','Alex Kershaw','Ewan Wykeham-Martin','Josh White','Richard Lowton'], jsonb_build_array(jsonb_build_object('name','Dan Green','points',6,'played',4),jsonb_build_object('name','Alex Kershaw','points',6,'played',3),jsonb_build_object('name','Ewan Wykeham-Martin','points',5,'played',4),jsonb_build_object('name','Josh White','points',5,'played',4),jsonb_build_object('name','Richard Lowton','points',1,'played',3))),
  ('Season 3', 'Tin Men', (select group_id from public.community_groups where lower(btrim(name)) = lower('Tin Men') limit 1), 3, 20, array['Craig Dexter','Mark Homeyard','Sam Porter','Jon Ramsey','Will Ramsey'], jsonb_build_array(jsonb_build_object('name','Craig Dexter','points',6,'played',3),jsonb_build_object('name','Mark Homeyard','points',5,'played',4),jsonb_build_object('name','Sam Porter','points',5,'played',4),jsonb_build_object('name','Jon Ramsey','points',4,'played',4),jsonb_build_object('name','Will Ramsey','points',0,'played',3))),
  ('Season 3', 'Squashy Balls', (select group_id from public.community_groups where lower(btrim(name)) = lower('Squashy Balls') limit 1), 4, 18, array['Jon Lott','Martin Scheel','Simon Langdale','Dan Ngo'], jsonb_build_array(jsonb_build_object('name','Jon Lott','points',7,'played',4),jsonb_build_object('name','Martin Scheel','points',5,'played',3),jsonb_build_object('name','Simon Langdale','points',4,'played',4),jsonb_build_object('name','Dan Ngo','points',2,'played',3))),
  ('Season 3', 'Dobbinators', (select group_id from public.community_groups where lower(btrim(name)) = lower('Dobbinators') limit 1), 5, 2, array['Oliver Boniface'], jsonb_build_array(jsonb_build_object('name','Oliver Boniface','points',2,'played',2)))
on conflict (season, team_name) do nothing;

create or replace function public.community_can_enter_sltc_scores(
  target_event_id uuid,
  target_group_id uuid
)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  event_row record;
begin
  if public.is_member_admin() then
    return true;
  end if;
  if public.community_group_role(target_group_id) not in ('owner', 'admin', 'captain') then
    return false;
  end if;

  select * into event_row
  from public.community_sltc_events as events
  where events.event_id = target_event_id;

  if not found or event_row.scores_closed then
    return false;
  end if;

  return now() >= event_row.starts_at
     and now() <= event_row.scores_close_at;
end;
$$;

create or replace function public.community_add_sltc_match_score(
  target_event_id uuid,
  target_entry_id uuid,
  player_user_id uuid,
  player_name text,
  opponent_user_id uuid,
  opponent_name text,
  opponent_entry_id uuid,
  score_points numeric
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  entry_row record;
  new_score_id bigint;
begin
  select * into entry_row
  from public.community_sltc_entries as entries
  where entries.entry_id = target_entry_id
    and entries.event_id = target_event_id;

  if not found then
    raise exception 'SLTC entry not found for this event';
  end if;

  if not public.community_can_enter_sltc_scores(target_event_id, entry_row.group_id) then
    raise exception 'Score entry is only open to the team captain, group admins and site admins during the event';
  end if;

  if player_user_id is not null and not (player_user_id = any (entry_row.squad_user_ids)) then
    raise exception 'That player is not in the entered squad (use the ad-hoc name option for a late player)';
  end if;
  if player_user_id is null and char_length(btrim(coalesce(player_name, ''))) = 0 then
    raise exception 'Choose a squad player or type a name for a late player';
  end if;
  if opponent_entry_id is not null and not exists (
    select 1
    from public.community_sltc_entries as opponent_entries
    where opponent_entries.entry_id = opponent_entry_id
      and opponent_entries.event_id = target_event_id
  ) then
    raise exception 'Opponent entry not found for this event';
  end if;
  if opponent_user_id is not null and opponent_entry_id is not null and not exists (
    select 1
    from public.community_sltc_entries as opponent_entries
    where opponent_entries.entry_id = opponent_entry_id
      and opponent_user_id = any (opponent_entries.squad_user_ids)
  ) then
    raise exception 'That opponent is not in the entered squad (use the ad-hoc name option for a late player)';
  end if;
  if opponent_user_id is null and char_length(btrim(coalesce(opponent_name, ''))) = 0 then
    raise exception 'Choose an opponent or type a name for a late opponent';
  end if;
  if score_points is null or score_points < -100 or score_points > 100 then
    raise exception 'Points per game must be between -100 and 100';
  end if;

  insert into public.community_sltc_match_scores (
    event_id, entry_id, player_user_id, player_name,
    opponent_user_id, opponent_name, opponent_entry_id,
    points, entered_by
  ) values (
    target_event_id,
    target_entry_id,
    player_user_id,
    coalesce(
      nullif(btrim(coalesce(player_name, '')), ''),
      public.community_member_name(player_user_id),
      'Player'
    ),
    opponent_user_id,
    coalesce(
      nullif(btrim(coalesce(opponent_name, '')), ''),
      public.community_member_name(opponent_user_id),
      'Opponent'
    ),
    opponent_entry_id,
    score_points,
    (select auth.uid())
  )
  returning match_score_id into new_score_id;

  return new_score_id;
end;
$$;

create or replace function public.community_remove_sltc_match_score(
  target_match_score_id bigint
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  score_row record;
begin
  select * into score_row
  from public.community_sltc_match_scores as scores
  where scores.match_score_id = target_match_score_id;

  if not found then
    raise exception 'Match score not found';
  end if;

  if not public.community_can_enter_sltc_scores(
    score_row.event_id,
    (select entries.group_id from public.community_sltc_entries as entries where entries.entry_id = score_row.entry_id)
  ) then
    raise exception 'Score entry is closed for this event';
  end if;

  delete from public.community_sltc_match_scores as scores
  where scores.match_score_id = target_match_score_id;
end;
$$;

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
    groups.name,
    scores.player_user_id,
    scores.player_name,
    scores.opponent_user_id,
    scores.opponent_name,
    scores.opponent_entry_id,
    scores.points,
    public.community_member_name(scores.entered_by),
    public.is_member_admin()
      or entries.group_id = any (viewer_group_ids)
      or scores.entered_by = (select auth.uid()),
    scores.created_at
  from public.community_sltc_match_scores as scores
  join public.community_sltc_entries as entries
    on entries.entry_id = scores.entry_id
  join public.community_groups as groups
    on groups.group_id = entries.group_id
  where scores.event_id = target_event_id
  order by scores.created_at, scores.match_score_id;
end;
$$;

create or replace function public.community_sltc_event_players(
  target_event_id uuid
)
returns table (
  entry_id uuid,
  group_id uuid,
  group_name text,
  user_id uuid,
  display_name text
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
    entries.entry_id,
    entries.group_id,
    groups.name,
    squad_member.user_id,
    coalesce(profile.display_name, public.community_member_name(squad_member.user_id))
  from public.community_sltc_entries as entries
  join public.community_groups as groups
    on groups.group_id = entries.group_id
  join public.community_group_members as squad_member
    on squad_member.group_id = entries.group_id
   and squad_member.user_id = any (entries.squad_user_ids)
  left join public.member_profiles as profile
    on profile.user_id = squad_member.user_id
  where entries.event_id = target_event_id
  order by groups.name, squad_member.joined_at, squad_member.user_id;
end;
$$;

create or replace function public.community_set_sltc_scores_closed(
  target_event_id uuid,
  closed boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_member_admin() then
    raise exception 'Site admins only can lock SLTC score entry';
  end if;

  update public.community_sltc_events as events
  set scores_closed = closed
  where events.event_id = target_event_id;

  if not found then
    raise exception 'SLTC event not found';
  end if;
end;
$$;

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
  order by events.starts_at desc;
end;
$$;

drop function if exists public.community_group_sltc_history(uuid);
create function public.community_group_sltc_history(
  target_group_id uuid
)
returns table (
  event_id uuid,
  entry_id uuid,
  title text,
  starts_at timestamptz,
  entry_deadline timestamptz,
  entered boolean,
  squad_names text[],
  entered_by_name text,
  entered_at timestamptz,
  placement integer,
  points numeric
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  target_group_name text;
begin
  if not public.community_has_linked_player() then
    raise exception 'A linked player profile is required to view groups';
  end if;

  select groups.name into target_group_name
  from public.community_groups as groups
  where groups.group_id = target_group_id;

  if target_group_name is null then
    raise exception 'Group not found';
  end if;

  return query
  (
    select
      events.event_id,
      entries.entry_id,
      events.title,
      events.starts_at,
      events.entry_deadline,
      entries.entry_id is not null,
      (
        select array_agg(
          coalesce(squad_profile.display_name, public.community_member_name(squad_member.user_id))
          order by squad_member.joined_at
        )
        from public.community_group_members as squad_member
        left join public.member_profiles as squad_profile
          on squad_profile.user_id = squad_member.user_id
        where squad_member.group_id = entries.group_id
          and squad_member.user_id = any (entries.squad_user_ids)
      ),
      public.community_member_name(entries.entered_by),
      entries.entered_at,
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
    from public.community_sltc_events as events
    left join public.community_sltc_entries as entries
      on entries.event_id = events.event_id
     and entries.group_id = target_group_id

    union all

    select
      null::uuid,
      null::uuid,
      results.season,
      null::timestamptz,
      null::timestamptz,
      true,
      results.squad_names,
      null::text,
      null::timestamptz,
      results.placement,
      results.points
    from public.community_sltc_team_results as results
    where results.group_id = target_group_id
       or lower(btrim(results.team_name)) = lower(btrim(target_group_name))
  )
  order by starts_at desc nulls last, title desc;
end;
$$;

create or replace function public.community_sltc_team_standings()
returns table (
  season text,
  placement integer,
  team_name text,
  group_id uuid,
  points numeric,
  squad_names text[],
  squad_points jsonb
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required';
  end if;

  return query
  (
    select
      results.season,
      results.placement,
      results.team_name,
      results.group_id,
      results.points,
      results.squad_names,
      results.squad_points
    from public.community_sltc_team_results as results

    union all

    select
      agg.season,
      rank() over (partition by agg.season order by agg.points desc)::integer,
      agg.team_name,
      agg.group_id,
      agg.points,
      agg.squad_names,
      agg.squad_points
    from (
      select
        events.season,
        entries.group_id,
        groups.name as team_name,
        coalesce(sum(scores.points), 0) as points,
        (
          select array_agg(distinct player_agg.player_name order by player_agg.player_name)
          from (
            select coalesce(player_profile.display_name, player_scores.player_name) as player_name
            from public.community_sltc_match_scores as player_scores
            left join public.member_profiles as player_profile
              on player_profile.user_id = player_scores.player_user_id
            where player_scores.entry_id in (
              select season_entries.entry_id
              from public.community_sltc_entries as season_entries
              join public.community_sltc_events as season_events
                on season_events.event_id = season_entries.event_id
              where season_entries.group_id = entries.group_id
                and season_events.season = events.season
            )
          ) as player_agg
        ) as squad_names,
        (
          select jsonb_agg(
            jsonb_build_object('name', player_agg.player_name, 'points', player_agg.pts, 'played', player_agg.played)
            order by player_agg.pts desc, player_agg.player_name
          )
          from (
            select
              coalesce(player_profile.display_name, player_scores.player_name) as player_name,
              sum(player_scores.points) as pts,
              count(*) as played
            from public.community_sltc_match_scores as player_scores
            left join public.member_profiles as player_profile
              on player_profile.user_id = player_scores.player_user_id
            where player_scores.entry_id in (
              select season_entries.entry_id
              from public.community_sltc_entries as season_entries
              join public.community_sltc_events as season_events
                on season_events.event_id = season_entries.event_id
              where season_entries.group_id = entries.group_id
                and season_events.season = events.season
            )
            group by coalesce(player_profile.display_name, player_scores.player_name)
          ) as player_agg
        ) as squad_points
      from public.community_sltc_entries as entries
      join public.community_sltc_events as events
        on events.event_id = entries.event_id
      join public.community_groups as groups
        on groups.group_id = entries.group_id
      left join public.community_sltc_match_scores as scores
        on scores.entry_id = entries.entry_id
      where events.season is not null
      group by events.season, entries.group_id, groups.name
      having count(scores.match_score_id) > 0
    ) as agg
  )
  order by season desc, placement asc nulls last, points desc, team_name;
end;
$$;

revoke all on function public.community_list_sltc_events() from public, anon, authenticated;
revoke all on function public.community_can_enter_sltc_scores(uuid, uuid) from public, anon, authenticated;
revoke all on function public.community_add_sltc_match_score(uuid, uuid, uuid, text, uuid, text, uuid, numeric) from public, anon, authenticated;
revoke all on function public.community_remove_sltc_match_score(bigint) from public, anon, authenticated;
revoke all on function public.community_list_sltc_match_scores(uuid) from public, anon, authenticated;
revoke all on function public.community_sltc_event_players(uuid) from public, anon, authenticated;
revoke all on function public.community_set_sltc_scores_closed(uuid, boolean) from public, anon, authenticated;
revoke all on function public.community_group_sltc_history(uuid) from public, anon, authenticated;
revoke all on function public.community_sltc_team_standings() from public, anon, authenticated;

grant execute on function public.community_list_sltc_events() to authenticated;
grant execute on function public.community_can_enter_sltc_scores(uuid, uuid) to authenticated;
grant execute on function public.community_add_sltc_match_score(uuid, uuid, uuid, text, uuid, text, uuid, numeric) to authenticated;
grant execute on function public.community_remove_sltc_match_score(bigint) to authenticated;
grant execute on function public.community_list_sltc_match_scores(uuid) to authenticated;
grant execute on function public.community_sltc_event_players(uuid) to authenticated;
grant execute on function public.community_set_sltc_scores_closed(uuid, boolean) to authenticated;
grant execute on function public.community_group_sltc_history(uuid) to authenticated;
grant execute on function public.community_sltc_team_standings() to authenticated;
