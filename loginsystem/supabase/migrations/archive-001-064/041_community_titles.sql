-- Titles are a separate award ledger. Their stored CP is projected into the
-- regular competition-points rebuild without mixing title awards into imports.

create table public.community_titles (
  title_id text primary key,
  rank integer not null check (rank >= 0),
  title text not null unique,
  community_points numeric not null check (community_points >= 0)
);

insert into public.community_titles (title_id, rank, title, community_points)
values
  ('admin', 1, 'Admin', 1000),
  ('moderator', 4, 'Moderator', 500),
  ('squash-chairman', 2, 'Squash Chairman', 750),
  ('committee-member', 3, 'Committee Member', 500),
  ('team-captain', 3, 'Team Captain', 500),
  ('first-team-player', 8, '1st Team Player', 250),
  ('second-team-player', 9, '2nd Team Player', 200),
  ('third-team-player', 10, '3rd Team Player', 150),
  ('fourth-team-player', 11, '4th Team Player', 100),
  ('fifth-team-player', 12, '5th Team Player', 75),
  ('sixth-team-player', 13, '6th Team Player', 50),
  ('ladies-team-player', 14, 'Ladies Team Player', 100),
  ('racketball-team-player', 15, 'Racketball Team Player', 100),
  ('beta-tester', 3, 'Beta Tester', 500),
  ('founder', 2, 'Founder', 750),
  ('box-league-1-winner', 4, 'Box League 1 Winner', 200),
  ('junior-handicap-winner', 3, 'Junior Handicap Winner', 300),
  ('wednesday-handicap-winner', 3, 'Wednesday Handicap Winner', 500),
  ('generation-cup-winner', 3, 'Generation Cup Winner', 250),
  ('club-champion-mens', 2, 'Club Champion - Mens', 1000),
  ('club-champion-ladies', 4, 'Club Champion - Ladies', 1000),
  ('club-champion-racketball', 4, 'Club Champion - Racketball', 1000),
  ('club-champion-juniors', 4, 'Club Champion - Juniors', 500),
  ('club-champion-doubles', 4, 'Club Champion - Doubles', 500),
  ('club-champion-vets', 4, 'Club Champion - Vets', 500),
  ('club-champion-racketball-doubles', 4, 'Club Champion - Racketball Doubles', 500),
  ('club-champion-racketball-vets', 4, 'Club Champion - Racketball Vets', 500),
  ('junior-handicap-runner-up', 6, 'Junior Handicap Runner Up', 150),
  ('generation-cup-runner-up', 6, 'Generation Cup Runner Up', 125),
  ('wednesday-handicap-runner-up', 6, 'Wednesday Handicap Runner Up', 250)
on conflict (title_id) do update
  set rank = excluded.rank,
      title = excluded.title,
      community_points = excluded.community_points;

create table public.community_title_awards (
  award_id bigint generated always as identity primary key,
  player_key text not null,
  title_id text not null references public.community_titles(title_id),
  awarded_points numeric not null check (awarded_points >= 0),
  awarded_by uuid references auth.users(id) on delete set null,
  award_reason text,
  created_at timestamptz not null default now(),
  unique (player_key, title_id)
);

create index community_title_awards_player_key_idx
  on public.community_title_awards (player_key);

alter table public.community_titles enable row level security;
alter table public.community_title_awards enable row level security;
revoke all on public.community_titles, public.community_title_awards
  from public, anon, authenticated;

alter table public.member_profiles
  add column selected_title_id text references public.community_titles(title_id);

create or replace function public.admin_import_community_points(
  stat_rows jsonb,
  rules_payload jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  old_summaries jsonb;
  old_competition_totals jsonb;
  result_count integer;
  player_count integer;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;
  if jsonb_typeof(stat_rows) is distinct from 'array'
    or jsonb_array_length(stat_rows) < 1
    or jsonb_array_length(stat_rows) > 50000 then
    raise exception 'Competition data must contain between 1 and 50000 results';
  end if;
  if jsonb_typeof(rules_payload) is distinct from 'object'
    or rules_payload ->> 'rounding' is distinct from 'floor'
    or jsonb_typeof(rules_payload -> 'competitions') is distinct from 'object' then
    raise exception 'Community Points rules are invalid';
  end if;
  if exists (
    select 1
    from unnest(array[
      'peteroberts',
      'juniorclubnight',
      'sltc',
      'teams',
      'racketballclubnight',
      'boxleagues',
      'generationcup'
    ]) as required(competition)
    where jsonb_typeof(rules_payload #> array['competitions', required.competition]) is distinct from 'object'
  ) then
    raise exception 'Community Points rules are incomplete';
  end if;

  select coalesce(jsonb_agg(to_jsonb(summary)), '[]'::jsonb)
  into old_summaries
  from public.player_summaries as summary;
  select coalesce(jsonb_agg(to_jsonb(totals)), '[]'::jsonb)
  into old_competition_totals
  from (
    select player_key, competition, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key, competition
  ) as totals;

  insert into public.community_points_rules (singleton, rules, updated_at)
  values (true, rules_payload, now())
  on conflict (singleton) do update
    set rules = excluded.rules,
        updated_at = excluded.updated_at;

  delete from public.competition_stats
  where competition not in ('teams', 'ladies_teams', 'racketball_teams')
    and not (
      competition = 'titles'
      and details ->> 'source' = 'community_title_award'
    );

  insert into public.competition_stats (
    player_key,
    player_name,
    competition,
    season,
    points,
    details
  )
  select
    imported.player_key,
    imported.player_name,
    imported.competition,
    imported.season,
    public.community_points_for_result(
      imported.competition,
      coalesce(imported.details, '{}'::jsonb),
      rules_payload
    ),
    coalesce(imported.details, '{}'::jsonb)
  from jsonb_to_recordset(stat_rows) as imported(
    player_key text,
    player_name text,
    competition text,
    season text,
    details jsonb
  );
  get diagnostics result_count = row_count;

  perform public.community_points_rebuild(
    rules_payload,
    old_summaries,
    old_competition_totals
  );
  select count(*) into player_count from public.player_summaries;
  return jsonb_build_object(
    'result_count', result_count,
    'player_count', player_count
  );
end;
$$;

create function public.admin_sync_community_rules(
  rules_payload jsonb,
  title_rows jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  old_summaries jsonb;
  old_competition_totals jsonb;
  player_count integer;
  title_count integer;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;
  if jsonb_typeof(rules_payload) is distinct from 'object'
    or rules_payload ->> 'rounding' is distinct from 'floor'
    or jsonb_typeof(rules_payload -> 'competitions') is distinct from 'object' then
    raise exception 'Community Points rules are invalid';
  end if;
  if exists (
    select 1
    from unnest(array[
      'peteroberts',
      'juniorclubnight',
      'sltc',
      'teams',
      'racketballclubnight',
      'boxleagues',
      'generationcup'
    ]) as required(competition)
    where jsonb_typeof(rules_payload #> array['competitions', required.competition]) is distinct from 'object'
  ) then
    raise exception 'Community Points rules are incomplete';
  end if;
  if jsonb_typeof(title_rows) is distinct from 'array' then
    raise exception 'The title catalogue must be supplied as an array';
  end if;
  if jsonb_array_length(title_rows) < 1
    or jsonb_array_length(title_rows) > 1000 then
    raise exception 'The title catalogue must contain between 1 and 1000 titles';
  end if;
  if exists (
    select 1
    from jsonb_to_recordset(title_rows) as title_row(
      title_id text,
      rank integer,
      title text,
      community_points numeric
    )
    where title_row.title_id is null
      or title_row.title is null
      or btrim(title_row.title) = ''
      or title_row.rank is null
      or title_row.rank < 0
      or title_row.community_points is null
      or title_row.community_points < 0
      or title_row.title_id <> btrim(
        regexp_replace(lower(btrim(title_row.title)), '[^a-z0-9]+', '-', 'g'),
        '-'
      )
  ) then
    raise exception 'The title catalogue contains an invalid title, ID, rank, or CP value';
  end if;
  if exists (
    select 1
    from jsonb_to_recordset(title_rows) as title_row(
      title_id text,
      rank integer,
      title text,
      community_points numeric
    )
    group by title_row.title_id
    having count(*) > 1
  ) or exists (
    select 1
    from jsonb_to_recordset(title_rows) as title_row(
      title_id text,
      rank integer,
      title text,
      community_points numeric
    )
    group by lower(btrim(title_row.title))
    having count(*) > 1
  ) then
    raise exception 'The title catalogue contains duplicate titles';
  end if;

  select coalesce(jsonb_agg(to_jsonb(summary)), '[]'::jsonb)
  into old_summaries
  from public.player_summaries as summary;
  select coalesce(jsonb_agg(to_jsonb(totals)), '[]'::jsonb)
  into old_competition_totals
  from (
    select player_key, competition, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key, competition
  ) as totals;

  insert into public.community_titles (title_id, rank, title, community_points)
  select
    title_row.title_id,
    title_row.rank,
    btrim(title_row.title),
    title_row.community_points
  from jsonb_to_recordset(title_rows) as title_row(
    title_id text,
    rank integer,
    title text,
    community_points numeric
  )
  on conflict (title_id) do update
    set rank = excluded.rank,
        title = excluded.title,
        community_points = excluded.community_points;

  insert into public.community_points_rules (singleton, rules, updated_at)
  values (true, rules_payload, now())
  on conflict (singleton) do update
    set rules = excluded.rules,
        updated_at = excluded.updated_at;

  update public.competition_stats as stats
  set points = public.community_points_for_result(
    stats.competition,
    coalesce(stats.details, '{}'::jsonb),
    rules_payload
  )
  where stats.competition in (
    'peteroberts',
    'juniorclubnight',
    'sltc',
    'racketballclubnight',
    'boxleagues',
    'generationcup'
  );

  perform public.community_points_rebuild(
    rules_payload,
    old_summaries,
    old_competition_totals
  );
  select count(*) into player_count from public.player_summaries;
  title_count := jsonb_array_length(title_rows);
  return jsonb_build_object(
    'player_count', player_count,
    'title_count', title_count
  );
end;
$$;

create or replace function public.community_my_titles()
returns table (
  title_id text,
  title text,
  rank integer,
  community_points numeric,
  awarded_at timestamptz,
  is_selected boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select distinct on (title.title_id)
    title.title_id,
    title.title,
    title.rank,
    award.awarded_points,
    award.created_at,
    profile.selected_title_id = title.title_id
  from public.member_profiles as profile
  join public.community_title_awards as award
    on public.community_resolve_player_key(award.player_key)
      = public.community_resolve_player_key(profile.player_key)
  join public.community_titles as title
    on title.title_id = award.title_id
  where profile.user_id = (select auth.uid())
    and profile.player_key is not null
  order by title.title_id, award.created_at, award.award_id;
$$;

create or replace function public.community_set_selected_title(
  target_title_id text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  linked_player_key text;
begin
  select profile.player_key
  into linked_player_key
  from public.member_profiles as profile
  where profile.user_id = (select auth.uid())
  for update;

  if linked_player_key is null then
    raise exception 'A linked player profile is required to select a title';
  end if;

  if target_title_id is not null and not exists (
    select 1
    from public.community_title_awards as award
    where award.title_id = target_title_id
      and public.community_resolve_player_key(award.player_key)
        = public.community_resolve_player_key(linked_player_key)
  ) then
    raise exception 'You have not unlocked that title';
  end if;

  update public.member_profiles
  set selected_title_id = target_title_id
  where user_id = (select auth.uid());
end;
$$;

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

  return query
  select catalog.title, catalog.rank
  from public.member_profiles as profile
  join public.community_titles as catalog
    on catalog.title_id = profile.selected_title_id
  where public.community_resolve_player_key(profile.player_key) = resolved_key
    and exists (
      select 1
      from public.community_title_awards as award
      where award.title_id = catalog.title_id
        and public.community_resolve_player_key(award.player_key) = resolved_key
    )
  limit 1;
end;
$$;

create or replace function public.admin_list_community_titles()
returns table (
  title_id text,
  rank integer,
  title text,
  community_points numeric
)
language sql
stable
security definer
set search_path = ''
as $$
  select catalog.title_id, catalog.rank, catalog.title, catalog.community_points
  from public.community_titles as catalog
  where public.is_member_admin()
  order by catalog.rank, catalog.title;
$$;

create or replace function public.admin_list_player_keys()
returns table (player_key text, player_name text)
language sql
stable
security definer
set search_path = ''
as $$
  select candidates.player_key, min(candidates.player_name) as player_name
  from (
    select stats.player_key, stats.player_name
    from public.competition_stats as stats
    union all
    select stats.player_key, stats.player_name
    from public.team_match_stats as stats
  ) as candidates
  where public.is_member_admin()
  group by candidates.player_key
  order by min(candidates.player_name), candidates.player_key;
$$;

create or replace function public.admin_award_community_title(
  target_player_key text,
  target_title_id text,
  award_reason text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  canonical_player_key text;
  configured_rules jsonb;
  old_summaries jsonb;
  old_competition_totals jsonb;
  inserted_awards integer;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;

  canonical_player_key := public.community_resolve_player_key(target_player_key);
  if not exists (
    select 1
    from public.competition_stats as stats
    where stats.player_key = canonical_player_key
  ) and not exists (
    select 1
    from public.team_match_stats as stats
    where stats.player_key = canonical_player_key
  ) then
    raise exception 'Player profile not found';
  end if;

  if exists (
    select 1
    from public.community_title_awards as award
    where award.title_id = target_title_id
      and public.community_resolve_player_key(award.player_key) = canonical_player_key
  ) then
    raise exception 'This player has already unlocked that title';
  end if;

  select rules into configured_rules
  from public.community_points_rules
  where singleton = true;
  if configured_rules is null then
    raise exception 'Community Points rules have not been loaded';
  end if;

  select coalesce(jsonb_agg(to_jsonb(summary)), '[]'::jsonb)
  into old_summaries
  from public.player_summaries as summary;
  select coalesce(jsonb_agg(to_jsonb(totals)), '[]'::jsonb)
  into old_competition_totals
  from (
    select player_key, competition, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key, competition
  ) as totals;

  insert into public.community_title_awards (
    player_key,
    title_id,
    awarded_points,
    awarded_by,
    award_reason
  )
  select
    canonical_player_key,
    catalog.title_id,
    catalog.community_points,
    (select auth.uid()),
    nullif(trim(award_reason), '')
  from public.community_titles as catalog
  where catalog.title_id = target_title_id
  on conflict (player_key, title_id) do nothing;
  get diagnostics inserted_awards = row_count;

  if inserted_awards = 0 then
    if not exists (
      select 1
      from public.community_titles as catalog
      where catalog.title_id = target_title_id
    ) then
      raise exception 'Title not found';
    end if;
    raise exception 'This player has already unlocked that title';
  end if;

  insert into public.competition_stats (
    player_key,
    player_name,
    competition,
    season,
    points,
    details
  )
  select
    award.player_key,
    coalesce(
      (
        select min(stats.player_name)
        from public.competition_stats as stats
        where stats.player_key = award.player_key
          and stats.competition <> 'titles'
      ),
      (
        select min(stats.player_name)
        from public.team_match_stats as stats
        where stats.player_key = award.player_key
      ),
      award.player_key
    ),
    'titles',
    'Lifetime',
    award.awarded_points,
    jsonb_build_object(
      'source', 'community_title_award',
      'title_id', award.title_id,
      'award_id', award.award_id
    )
  from public.community_title_awards as award
  where award.player_key = canonical_player_key
    and award.title_id = target_title_id;

  perform public.community_points_rebuild(
    configured_rules,
    old_summaries,
    old_competition_totals
  );
end;
$$;

revoke all on function public.community_my_titles()
  from public, anon, authenticated;
revoke all on function public.community_set_selected_title(text)
  from public, anon, authenticated;
revoke all on function public.community_player_selected_title(text)
  from public, anon, authenticated;
revoke all on function public.admin_list_community_titles()
  from public, anon, authenticated;
revoke all on function public.admin_award_community_title(text, text, text)
  from public, anon, authenticated;
revoke all on function public.admin_sync_community_rules(jsonb, jsonb)
  from public, anon, authenticated;
grant execute on function public.community_my_titles()
  to authenticated;
grant execute on function public.community_set_selected_title(text)
  to authenticated;
grant execute on function public.community_player_selected_title(text)
  to authenticated;
grant execute on function public.admin_list_community_titles()
  to authenticated;
revoke all on function public.admin_list_player_keys()
  from public, anon;
grant execute on function public.admin_list_player_keys()
  to authenticated;
grant execute on function public.admin_award_community_title(text, text, text)
  to authenticated;
grant execute on function public.admin_sync_community_rules(jsonb, jsonb)
  to authenticated;
