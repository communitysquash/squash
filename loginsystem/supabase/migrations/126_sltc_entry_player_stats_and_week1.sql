-- Per-entry player totals for SLTC nights without match-by-match
-- detail (migration 126).
--
-- Season 3 Week 1 (24 July 2026, spreadsheet Season 3 tab) is
-- held as per-player played/points aggregates per team -- there
-- are no opponent pairings to reconstruct as games. This
-- migration adds the missing home for that shape of data:
--
--   * community_sltc_entry_player_stats: one row per player per
--     team entry (points, games played), written by site admins
--     from the scorecards page, or seeded below for Week 1.
--   * community_sltc_scorecards() merges these totals into each
--     team's player list and points whenever the entry has no
--     recorded games (recorded games remain the better record
--     and win per player where both exist).
--   * community_sltc_team_standings() interprets the same way:
--     an entry contributes its games sum, or its player-totals
--     sum when it has no games, to the season standings.
--   * Week 1 teams and player totals are seeded for the
--     24 July 2026 Season 3 event (guarded, re-runnable). Tin
--     Men links to its group; the other teams are ad-hoc
--     entries, as no such groups exist. entered_by is Paul's
--     admin account (migration run by hand in the SQL Editor,
--     where auth.uid() is null), falling back to the earliest
--     site admin.
--
-- Match-by-match entry (112/118/124) is unchanged, except that
-- recorded games gain an explicit outcome for future events:
-- community_sltc_match_scores.player_won (true = the entry's
-- player won the match, false = lost, null = not recorded,
-- which covers every older game and the Week 1 aggregates --
-- played = matches played that night, points = games won, with
-- no per-match win/loss information held). The add/update
-- score functions are recreated with an optional
-- player_won parameter; existing callers that omit it keep
-- recording null.

create table if not exists public.community_sltc_entry_player_stats (
  entry_stat_id bigint generated always as identity primary key,
  entry_id uuid not null references public.community_sltc_entries (entry_id) on delete cascade,
  player_name text not null check (char_length(btrim(player_name)) between 1 and 120),
  points numeric not null check (points between -1000 and 1000),
  played integer check (played is null or played between 0 and 10000),
  entered_by uuid not null references auth.users (id) on delete cascade,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create unique index if not exists community_sltc_entry_player_stats_unique
  on public.community_sltc_entry_player_stats (entry_id, (lower(btrim(player_name))));

alter table public.community_sltc_entry_player_stats enable row level security;
revoke all on public.community_sltc_entry_player_stats from public, anon, authenticated;

create or replace function public.community_admin_set_sltc_entry_player_stat(
  target_entry_id uuid,
  player_display_name text,
  player_points numeric,
  player_played integer default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  clean_name text := btrim(coalesce(player_display_name, ''));
begin
  if not public.is_member_admin() then
    raise exception 'Site admins only can save SLTC player totals';
  end if;
  if not exists (
    select 1 from public.community_sltc_entries as entries
    where entries.entry_id = target_entry_id
  ) then
    raise exception 'SLTC entry not found';
  end if;
  if char_length(clean_name) not between 1 and 120 then
    raise exception 'Player name is required';
  end if;
  if player_points is null or player_points < -1000 or player_points > 1000 then
    raise exception 'Player points must be between -1000 and 1000';
  end if;
  if player_played is not null and (player_played < 0 or player_played > 10000) then
    raise exception 'Games played must be between 0 and 10000';
  end if;

  insert into public.community_sltc_entry_player_stats (
    entry_id, player_name, points, played, entered_by, updated_at
  ) values (
    target_entry_id, clean_name, player_points, player_played,
    (select auth.uid()), now()
  )
  on conflict (entry_id, (lower(btrim(player_name)))) do update
  set
    player_name = excluded.player_name,
    points = excluded.points,
    played = excluded.played,
    entered_by = excluded.entered_by,
    updated_at = now();
end;
$$;

alter table public.community_sltc_match_scores
  add column if not exists player_won boolean;

drop function if exists public.community_list_sltc_match_scores(uuid);
create function public.community_list_sltc_match_scores(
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
  player_won boolean,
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
    scores.player_won,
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

drop function if exists public.community_add_sltc_match_score(uuid, uuid, uuid, text, uuid, text, uuid, numeric);
create function public.community_add_sltc_match_score(
  target_event_id uuid,
  target_entry_id uuid,
  player_user_id uuid,
  player_name text,
  opponent_user_id uuid,
  opponent_name text,
  opponent_entry_id uuid,
  score_points numeric,
  new_player_won boolean default null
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
    points, player_won, entered_by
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
    new_player_won,
    (select auth.uid())
  )
  returning match_score_id into new_score_id;

  return new_score_id;
end;
$$;

drop function if exists public.community_update_sltc_match_score(bigint, text, text, numeric);
create function public.community_update_sltc_match_score(
  target_match_score_id bigint,
  new_player_name text,
  new_opponent_name text,
  new_score_points numeric,
  new_player_won boolean default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_member_admin() then
    raise exception 'Site admins only can edit SLTC match scores';
  end if;
  if char_length(btrim(coalesce(new_player_name, ''))) not between 1 and 120 then
    raise exception 'Player name is required';
  end if;
  if char_length(btrim(coalesce(new_opponent_name, ''))) not between 1 and 120 then
    raise exception 'Opponent name is required';
  end if;
  if new_score_points is null or new_score_points < -100 or new_score_points > 100 then
    raise exception 'Points per game must be between -100 and 100';
  end if;

  update public.community_sltc_match_scores as scores
  set
    player_name = btrim(new_player_name),
    opponent_name = btrim(new_opponent_name),
    points = new_score_points,
    player_won = new_player_won
  where scores.match_score_id = target_match_score_id;

  if not found then
    raise exception 'Match score not found';
  end if;
end;
$$;

create or replace function public.community_sltc_scorecards()
returns table (
  event_id uuid,
  title text,
  starts_at timestamptz,
  season text,
  teams jsonb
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
    events.starts_at,
    events.season,
    coalesce(
      (
        select jsonb_agg(
          team_obj
          order by
            case when team_obj->>'placement' is null then 1 else 0 end,
            (team_obj->>'placement')::integer,
            team_obj->>'team_name'
        )
        from (
          select jsonb_build_object(
            'entry_id', entry_totals.entry_id,
            'group_id', entry_totals.group_id,
            'team_name', entry_totals.team_name,
            'placement', entry_totals.placement,
            'points', entry_totals.points,
            'players', coalesce(
              (
                select jsonb_agg(
                  jsonb_build_object(
                    'name', merged.name,
                    'points', merged.points,
                    'played', merged.played
                  )
                  order by merged.points desc nulls last, merged.name asc
                )
                from (
                  select
                    names.name,
                    coalesce(games.points, stats.points) as points,
                    coalesce(games.played, stats.played) as played
                  from (
                    select
                      max(all_names.name) as name,
                      (array_agg(all_names.user_id))[1] as user_id
                    from (
                      select
                        coalesce(profile.display_name, public.community_member_name(squad_member.user_id)) as name,
                        squad_member.user_id
                      from public.community_group_members as squad_member
                      left join public.member_profiles as profile
                        on profile.user_id = squad_member.user_id
                      where squad_member.group_id = entry_totals.group_id
                        and squad_member.user_id = any (entry_totals.squad_user_ids)

                      union all

                      select
                        score.player_name,
                        score.player_user_id
                      from public.community_sltc_match_scores as score
                      where score.entry_id = entry_totals.entry_id

                      union all

                      select
                        stat.player_name,
                        null::uuid
                      from public.community_sltc_entry_player_stats as stat
                      where stat.entry_id = entry_totals.entry_id
                    ) as all_names
                    group by lower(btrim(all_names.name))
                  ) as names
                  left join lateral (
                    select sum(score.points) as points, count(*) as played
                    from public.community_sltc_match_scores as score
                    where score.entry_id = entry_totals.entry_id
                      and (
                        (names.user_id is not null and score.player_user_id = names.user_id)
                        or (names.user_id is null and lower(btrim(score.player_name)) = lower(btrim(names.name)))
                      )
                  ) as games on true
                  left join lateral (
                    select stat.points, stat.played
                    from public.community_sltc_entry_player_stats as stat
                    where stat.entry_id = entry_totals.entry_id
                      and lower(btrim(stat.player_name)) = lower(btrim(names.name))
                    order by stat.updated_at desc
                    limit 1
                  ) as stats on true
                ) as merged
              ),
              '[]'::jsonb
            ),
            'games', coalesce(
              (
                select jsonb_agg(
                  jsonb_build_object(
                    'match_score_id', score.match_score_id,
                    'player', score.player_name,
                    'opponent', score.opponent_name,
                    'opponent_team', coalesce(opponent_group.name, opponent_entry.team_name),
                    'points', score.points,
                    'player_won', score.player_won
                  )
                  order by score.created_at, score.match_score_id
                )
                from public.community_sltc_match_scores as score
                left join public.community_sltc_entries as opponent_entry
                  on opponent_entry.entry_id = score.opponent_entry_id
                left join public.community_groups as opponent_group
                  on opponent_group.group_id = opponent_entry.group_id
                where score.entry_id = entry_totals.entry_id
              ),
              '[]'::jsonb
            )
          ) as team_obj
          from (
            select
              entries.entry_id,
              entries.group_id,
              entries.squad_user_ids,
              coalesce(groups.name, entries.team_name) as team_name,
              coalesce(
                (select sum(score.points)
                  from public.community_sltc_match_scores as score
                  where score.entry_id = entries.entry_id),
                (select sum(stat.points)
                  from public.community_sltc_entry_player_stats as stat
                  where stat.entry_id = entries.entry_id)
              ) as points,
              case
                when exists (
                  select 1 from public.community_sltc_match_scores as score
                  where score.entry_id = entries.entry_id
                ) or exists (
                  select 1 from public.community_sltc_entry_player_stats as stat
                  where stat.entry_id = entries.entry_id
                )
                then rank() over (
                  order by coalesce(
                    (select sum(score.points)
                      from public.community_sltc_match_scores as score
                      where score.entry_id = entries.entry_id),
                    (select sum(stat.points)
                      from public.community_sltc_entry_player_stats as stat
                      where stat.entry_id = entries.entry_id)
                  ) desc
                )::integer
              end as placement
            from public.community_sltc_entries as entries
            left join public.community_groups as groups
              on groups.group_id = entries.group_id
            where entries.event_id = events.event_id
          ) as entry_totals
        ) as team_rows
      ),
      '[]'::jsonb
    )
  from public.community_sltc_events as events
  order by events.starts_at asc;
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
  with entry_rows as (
    select
      entries.entry_id,
      events.season,
      entries.group_id,
      coalesce(groups.name, entries.team_name) as team_name,
      coalesce(
        (select sum(score.points)
          from public.community_sltc_match_scores as score
          where score.entry_id = entries.entry_id),
        (select sum(stat.points)
          from public.community_sltc_entry_player_stats as stat
          where stat.entry_id = entries.entry_id),
        0
      ) as entry_points,
      (
        exists (
          select 1 from public.community_sltc_match_scores as score
          where score.entry_id = entries.entry_id
        )
        or exists (
          select 1 from public.community_sltc_entry_player_stats as stat
          where stat.entry_id = entries.entry_id
        )
      ) as has_data
    from public.community_sltc_entries as entries
    join public.community_sltc_events as events
      on events.event_id = entries.event_id
    left join public.community_groups as groups
      on groups.group_id = entries.group_id
    where events.season is not null
  ),
  entry_agg as (
    select
      agg.season,
      agg.group_id,
      agg.team_name,
      agg.points,
      (
        select array_agg(distinct player_agg.player_name order by player_agg.player_name)
        from (
          select coalesce(player_profile.display_name, source.player_name) as player_name
          from (
            select score.player_user_id, score.player_name, score.points, 1 as played
            from public.community_sltc_match_scores as score
            where score.entry_id in (
              select season_entries.entry_id
              from public.community_sltc_entries as season_entries
              join public.community_sltc_events as season_events
                on season_events.event_id = season_entries.event_id
              where season_entries.group_id is not distinct from agg.group_id
                and (season_entries.group_id is not null or season_entries.team_name = agg.team_name)
                and season_events.season = agg.season
            )

            union all

            select null::uuid, stat.player_name, stat.points, stat.played
            from public.community_sltc_entry_player_stats as stat
            where stat.entry_id in (
              select season_entries.entry_id
              from public.community_sltc_entries as season_entries
              join public.community_sltc_events as season_events
                on season_events.event_id = season_entries.event_id
              where season_entries.group_id is not distinct from agg.group_id
                and (season_entries.group_id is not null or season_entries.team_name = agg.team_name)
                and season_events.season = agg.season
            )
            and not exists (
              select 1
              from public.community_sltc_match_scores as score
              where score.entry_id = stat.entry_id
            )
          ) as source
          left join public.member_profiles as player_profile
            on player_profile.user_id = source.player_user_id
        ) as player_agg
      ) as squad_names,
      (
        select jsonb_agg(
          jsonb_build_object('name', player_agg.player_name, 'points', player_agg.pts, 'played', player_agg.played)
          order by player_agg.pts desc, player_agg.player_name
        )
        from (
          select
            coalesce(player_profile.display_name, source.player_name) as player_name,
            sum(source.points) as pts,
            sum(source.played) as played
          from (
            select score.player_user_id, score.player_name, score.points, 1 as played
            from public.community_sltc_match_scores as score
            where score.entry_id in (
              select season_entries.entry_id
              from public.community_sltc_entries as season_entries
              join public.community_sltc_events as season_events
                on season_events.event_id = season_entries.event_id
              where season_entries.group_id is not distinct from agg.group_id
                and (season_entries.group_id is not null or season_entries.team_name = agg.team_name)
                and season_events.season = agg.season
            )

            union all

            select null::uuid, stat.player_name, stat.points, stat.played
            from public.community_sltc_entry_player_stats as stat
            where stat.entry_id in (
              select season_entries.entry_id
              from public.community_sltc_entries as season_entries
              join public.community_sltc_events as season_events
                on season_events.event_id = season_entries.event_id
              where season_entries.group_id is not distinct from agg.group_id
                and (season_entries.group_id is not null or season_entries.team_name = agg.team_name)
                and season_events.season = agg.season
            )
            and not exists (
              select 1
              from public.community_sltc_match_scores as score
              where score.entry_id = stat.entry_id
            )
          ) as source
          left join public.member_profiles as player_profile
            on player_profile.user_id = source.player_user_id
          group by coalesce(player_profile.display_name, source.player_name)
        ) as player_agg
      ) as squad_points
    from (
      select
        entry_rows.season,
        entry_rows.group_id,
        entry_rows.team_name,
        sum(entry_rows.entry_points) as points
      from entry_rows
      group by entry_rows.season, entry_rows.group_id, entry_rows.team_name
      having bool_or(entry_rows.has_data)
    ) as agg
  ),
  seeded as (
    select
      results.season,
      results.placement,
      results.team_name,
      results.group_id,
      results.points,
      results.squad_names,
      results.squad_points
    from public.community_sltc_team_results as results
    where not exists (
      select 1
      from entry_agg as agg
      where agg.season = results.season
        and (
          (agg.group_id is not null and results.group_id = agg.group_id)
          or lower(btrim(agg.team_name)) = lower(btrim(results.team_name))
        )
    )
  ),
  combined as (
    select
      seeded.season,
      seeded.placement,
      seeded.team_name,
      seeded.group_id,
      seeded.points,
      seeded.squad_names,
      seeded.squad_points
    from seeded

    union all

    select
      agg.season,
      null::integer,
      agg.team_name,
      agg.group_id,
      agg.points,
      agg.squad_names,
      agg.squad_points
    from entry_agg as agg
  )
  select
    combined.season,
    row_number() over (
      partition by combined.season
      order by combined.points desc, combined.placement asc nulls last, combined.team_name asc
    )::integer,
    combined.team_name,
    combined.group_id,
    combined.points,
    combined.squad_names,
    combined.squad_points
  from combined
  order by combined.season desc, combined.points desc, combined.placement asc nulls last, combined.team_name asc;
end;
$$;

-- Seed Season 3 Week 1 (24 July 2026) from the SLTC spreadsheet
-- Season 3 tab: teams and per-player played/points aggregates.
do $$
declare
  week1_event_id uuid;
  admin_user_id uuid;
  team_row record;
  new_entry_id uuid;
begin
  select events.event_id into week1_event_id
  from public.community_sltc_events as events
  where events.season = 'Season 3'
    and events.starts_at = (timestamp '2026-07-24 18:20:00' at time zone 'Europe/London')
  limit 1;

  if week1_event_id is null then
    raise exception 'Season 3 Week 1 event (2026-07-24) not found -- run migration 125 first';
  end if;

  select coalesce(
    (select profiles.user_id from public.member_profiles as profiles
      where profiles.user_id = 'd971d292-36b9-4413-9269-52c0683b0391'::uuid),
    (select profiles.user_id from public.member_profiles as profiles
      where profiles.role = 'admin' order by profiles.created_at asc limit 1)
  ) into admin_user_id;

  if admin_user_id is null then
    raise exception 'No site admin account found to own the seeded entries';
  end if;

  for team_row in
    select * from (values
      ('Independants', null::text),
      ('Racket Rebels', null::text),
      ('Tin Men', 'Tin Men'),
      ('Squashy Balls', null::text),
      ('Dobbinators', null::text)
    ) as teams(team_name, group_name)
  loop
    select entries.entry_id into new_entry_id
    from public.community_sltc_entries as entries
    where entries.event_id = week1_event_id
      and (
        (team_row.group_name is not null and entries.group_id = (
          select groups.group_id from public.community_groups as groups
          where lower(btrim(groups.name)) = lower(btrim(team_row.group_name))
          limit 1
        ))
        or (team_row.group_name is null and entries.group_id is null and entries.team_name = team_row.team_name)
      )
    limit 1;

    if new_entry_id is null then
      insert into public.community_sltc_entries (event_id, group_id, team_name, entered_by, squad_user_ids)
      values (
        week1_event_id,
        (select groups.group_id from public.community_groups as groups
          where team_row.group_name is not null
            and lower(btrim(groups.name)) = lower(btrim(team_row.group_name))
          limit 1),
        case when team_row.group_name is null then team_row.team_name end,
        admin_user_id,
        '{}'::uuid[]
      )
      returning entry_id into new_entry_id;
    end if;

    insert into public.community_sltc_entry_player_stats (entry_id, player_name, points, played, entered_by, updated_at)
    select new_entry_id, player.player_name, player.points, player.played, admin_user_id, now()
    from (values
      ('Independants', 'Rob Docker', 7::numeric, 4),
      ('Independants', 'Baxter Madden', 7::numeric, 4),
      ('Independants', 'Sheldon Docker', 6::numeric, 4),
      ('Independants', 'Alwyn Lewis', 3::numeric, 3),
      ('Independants', 'Rupert Ford', 2::numeric, 3),
      ('Racket Rebels', 'Dan Green', 6::numeric, 4),
      ('Racket Rebels', 'Alex Kershaw', 6::numeric, 3),
      ('Racket Rebels', 'Ewan Wykeham-Martin', 5::numeric, 4),
      ('Racket Rebels', 'Josh White', 5::numeric, 4),
      ('Racket Rebels', 'Richard Lowton', 1::numeric, 3),
      ('Tin Men', 'Craig Dexter', 6::numeric, 3),
      ('Tin Men', 'Mark Homeyard', 5::numeric, 4),
      ('Tin Men', 'Sam Porter', 5::numeric, 4),
      ('Tin Men', 'Jon Ramsey', 4::numeric, 4),
      ('Tin Men', 'Will Ramsey', 0::numeric, 3),
      ('Squashy Balls', 'Jon Lott', 7::numeric, 4),
      ('Squashy Balls', 'Martin Scheel', 5::numeric, 3),
      ('Squashy Balls', 'Simon Langdale', 4::numeric, 4),
      ('Squashy Balls', 'Dan Ngo', 2::numeric, 3),
      ('Dobbinators', 'Oliver Boniface', 2::numeric, 2)
    ) as player(team_name, player_name, points, played)
    where player.team_name = team_row.team_name
    on conflict (entry_id, (lower(btrim(player_name)))) do update
    set
      points = excluded.points,
      played = excluded.played,
      updated_at = now();
  end loop;
end;
$$;

revoke all on function public.community_sltc_scorecards() from public, anon, authenticated;
revoke all on function public.community_sltc_team_standings() from public, anon, authenticated;
revoke all on function public.community_admin_set_sltc_entry_player_stat(uuid, text, numeric, integer) from public, anon, authenticated;
revoke all on function public.community_list_sltc_match_scores(uuid) from public, anon, authenticated;
revoke all on function public.community_add_sltc_match_score(uuid, uuid, uuid, text, uuid, text, uuid, numeric, boolean) from public, anon, authenticated;
revoke all on function public.community_update_sltc_match_score(bigint, text, text, numeric, boolean) from public, anon, authenticated;

grant execute on function public.community_sltc_scorecards() to authenticated;
grant execute on function public.community_sltc_team_standings() to authenticated;
grant execute on function public.community_admin_set_sltc_entry_player_stat(uuid, text, numeric, integer) to authenticated;
grant execute on function public.community_list_sltc_match_scores(uuid) to authenticated;
grant execute on function public.community_add_sltc_match_score(uuid, uuid, uuid, text, uuid, text, uuid, numeric, boolean) to authenticated;
grant execute on function public.community_update_sltc_match_score(bigint, text, text, numeric, boolean) to authenticated;
