-- Tie title awards to member accounts and grant the default title on linking.

do $$
declare
  canonical_title_id text;
begin
  select title_id
  into canonical_title_id
  from public.community_titles
  where lower(btrim(title)) = lower('Community Member')
  order by (title = 'Community Member') desc, title_id
  limit 1;

  if canonical_title_id is null then
    insert into public.community_titles (title_id, rank, title, community_points)
    values ('community-member', 100, 'Community Member', 1)
    on conflict (title_id) do update
      set rank = excluded.rank,
          title = excluded.title,
          community_points = excluded.community_points;
  else
    update public.community_titles
    set rank = 100,
        title = 'Community Member',
        community_points = 1
    where title_id = canonical_title_id;
  end if;
end;
$$;

create or replace function public.admin_sync_community_rules(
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
  mapped_title_rows jsonb;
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

  select jsonb_agg(
    jsonb_build_object(
      'title_id', coalesce(existing.title_id, title_row.title_id),
      'rank', title_row.rank,
      'title', btrim(title_row.title),
      'community_points', title_row.community_points
    )
    order by title_row.title_id
  )
  into mapped_title_rows
  from jsonb_to_recordset(title_rows) as title_row(
    title_id text,
    rank integer,
    title text,
    community_points numeric
  )
  left join lateral (
    select catalog.title_id
    from public.community_titles as catalog
    where lower(btrim(catalog.title)) = lower(btrim(title_row.title))
    order by (catalog.title = btrim(title_row.title)) desc, catalog.title_id
    limit 1
  ) as existing on true;

  if exists (
    select 1
    from jsonb_to_recordset(mapped_title_rows) as title_row(
      title_id text,
      rank integer,
      title text,
      community_points numeric
    )
    group by title_row.title_id
    having count(*) > 1
  ) then
    raise exception 'Spreadsheet titles map to the same existing title ID; resolve the duplicate catalogue entry before syncing';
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
    title_row.title,
    title_row.community_points
  from jsonb_to_recordset(mapped_title_rows) as title_row(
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
  title_count := jsonb_array_length(mapped_title_rows);
  return jsonb_build_object(
    'player_count', player_count,
    'title_count', title_count
  );
end;
$$;

alter table public.community_title_awards
  add column if not exists user_id uuid
    references public.member_profiles(user_id) on delete set null;

with award_owners as (
  select
    award.award_id,
    profile.user_id,
    row_number() over (
      partition by profile.user_id, award.title_id
      order by award.created_at, award.award_id
    ) as ownership_order
  from public.community_title_awards as award
  join public.member_profiles as profile
    on public.community_resolve_player_key(profile.player_key)
      = public.community_resolve_player_key(award.player_key)
  where award.user_id is null
)
update public.community_title_awards as award
set user_id = owner.user_id
from award_owners as owner
where owner.award_id = award.award_id
  and owner.ownership_order = 1;

create unique index if not exists community_title_awards_user_title_unique
  on public.community_title_awards (user_id, title_id)
  where user_id is not null;

create or replace function public.community_title_award_set_member()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.user_id is null then
    select profile.user_id
    into new.user_id
    from public.member_profiles as profile
    where public.community_resolve_player_key(profile.player_key)
      = public.community_resolve_player_key(new.player_key)
    limit 1;
  end if;

  if new.user_id is not null and exists (
    select 1
    from public.community_title_awards as award
    where award.user_id = new.user_id
      and award.title_id = new.title_id
  ) then
    raise exception 'This member has already unlocked that title';
  end if;

  return new;
end;
$$;

revoke all on function public.community_title_award_set_member()
  from public, anon, authenticated;

drop trigger if exists community_title_award_set_member
  on public.community_title_awards;
create trigger community_title_award_set_member
before insert on public.community_title_awards
for each row execute function public.community_title_award_set_member();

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
  select
    catalog.title_id,
    catalog.title,
    catalog.rank,
    coalesce(award.awarded_points, 0),
    award.created_at,
    profile.selected_title_id = catalog.title_id
  from public.member_profiles as profile
  join public.community_titles as catalog
    on profile.role = 'admin'
    or exists (
      select 1
      from public.community_title_awards as owned
      where owned.user_id = profile.user_id
        and owned.title_id = catalog.title_id
    )
  left join public.community_title_awards as award
    on award.user_id = profile.user_id
    and award.title_id = catalog.title_id
  where profile.user_id = (select auth.uid())
  order by catalog.rank, catalog.title;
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
  account_role text;
begin
  select profile.player_key, profile.role
  into linked_player_key, account_role
  from public.member_profiles as profile
  where profile.user_id = (select auth.uid())
  for update;

  if not found then
    raise exception 'Member account not found';
  end if;
  if linked_player_key is null and account_role <> 'admin' then
    raise exception 'A linked player profile is required to select a title';
  end if;

  if target_title_id is not null and not exists (
    select 1
    from public.community_titles as catalog
    where catalog.title_id = target_title_id
  ) then
    raise exception 'Title not found';
  end if;

  if target_title_id is not null
    and account_role <> 'admin'
    and not exists (
      select 1
      from public.community_title_awards as award
      where award.user_id = (select auth.uid())
        and award.title_id = target_title_id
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
    and (
      profile.role = 'admin'
      or exists (
        select 1
        from public.community_title_awards as award
        where award.user_id = profile.user_id
          and award.title_id = catalog.title_id
      )
    )
  limit 1;
end;
$$;

create or replace function public.admin_link_member(
  target_user_id uuid,
  target_player_key text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  canonical_player_key text;
  default_title_id text;
  default_title text;
  default_title_points numeric;
  linked_player_name text;
  configured_rules jsonb;
  old_summaries jsonb;
  old_competition_totals jsonb;
  inserted_award_id bigint;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;

  if target_player_key is not null and not exists (
    select 1
    from public.competition_stats
    where player_key = target_player_key
  ) and not exists (
    select 1
    from public.team_match_stats
    where player_key = target_player_key
  ) then
    raise exception 'Player record not found';
  end if;

  update public.member_profiles
  set player_key = target_player_key
  where user_id = target_user_id;

  if not found then
    raise exception 'Member account not found';
  end if;
  if target_player_key is null then
    return;
  end if;

  canonical_player_key := public.community_resolve_player_key(target_player_key);

  select catalog.title_id, catalog.title, catalog.community_points
  into default_title_id, default_title, default_title_points
  from public.community_titles as catalog
  where lower(catalog.title) = lower('Community Member')
  limit 1;
  if default_title_id is null then
    raise exception 'Community Member is not in the title catalogue. Sync the rules spreadsheet before linking accounts.';
  end if;

  with existing_awards as (
    select
      award.award_id,
      row_number() over (
        partition by award.title_id
        order by award.created_at, award.award_id
      ) as award_order
    from public.community_title_awards as award
    where award.user_id is null
      and public.community_resolve_player_key(award.player_key)
        = canonical_player_key
      and not exists (
        select 1
        from public.community_title_awards as owned
        where owned.user_id = target_user_id
          and owned.title_id = award.title_id
      )
  )
  update public.community_title_awards as award
  set user_id = target_user_id
  from existing_awards as existing
  where existing.award_id = award.award_id
    and existing.award_order = 1;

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
  select rules
  into configured_rules
  from public.community_points_rules
  where singleton = true;
  if configured_rules is null then
    raise exception 'Community Points rules have not been loaded';
  end if;

  if not exists (
    select 1
    from public.community_title_awards as award
    where award.user_id = target_user_id
      and award.title_id = default_title_id
  ) then
    insert into public.community_title_awards (
      player_key,
      title_id,
      awarded_points,
      awarded_by,
      award_reason,
      user_id
    )
    values (
      canonical_player_key,
      default_title_id,
      default_title_points,
      (select auth.uid()),
      'Automatically awarded when the member account was linked',
      target_user_id
    )
    on conflict (player_key, title_id) do nothing
    returning award_id into inserted_award_id;
  end if;

  if inserted_award_id is null and not exists (
    select 1
    from public.community_title_awards as award
    where award.user_id = target_user_id
      and award.title_id = default_title_id
  ) then
    raise exception 'Community Member is already awarded to a different account for this player profile';
  end if;

  if inserted_award_id is not null then
    select coalesce(
      (
        select min(stats.player_name)
        from public.competition_stats as stats
        where public.community_resolve_player_key(stats.player_key)
          = canonical_player_key
          and stats.competition <> 'titles'
      ),
      (
        select min(stats.player_name)
        from public.team_match_stats as stats
        where public.community_resolve_player_key(stats.player_key)
          = canonical_player_key
      ),
      canonical_player_key
    )
    into linked_player_name;

    insert into public.competition_stats (
      player_key,
      player_name,
      competition,
      season,
      points,
      details
    )
    values (
      canonical_player_key,
      linked_player_name,
      'titles',
      'Lifetime',
      default_title_points,
      jsonb_build_object(
        'source', 'community_title_award',
        'title_id', default_title_id,
        'award_id', inserted_award_id
      )
    );

    insert into public.stats_activity (
      player_key,
      activity_type,
      previous_value,
      new_value,
      changed_competitions
    )
    values (
      canonical_player_key,
      'stats_update',
      0,
      1,
      jsonb_build_array(jsonb_build_object(
        'competition', 'titles',
        'title_id', default_title_id,
        'title', default_title,
        'points_gained', default_title_points
      ))
    );

    perform public.community_points_rebuild(
      configured_rules,
      old_summaries,
      old_competition_totals
    );
  end if;

  update public.member_profiles
  set selected_title_id = coalesce(selected_title_id, default_title_id)
  where user_id = target_user_id;
end;
$$;

revoke all on function public.community_my_titles()
  from public, anon, authenticated;
revoke all on function public.community_set_selected_title(text)
  from public, anon, authenticated;
revoke all on function public.community_player_selected_title(text)
  from public, anon, authenticated;
revoke all on function public.admin_link_member(uuid, text)
  from public, anon;
grant execute on function public.community_my_titles()
  to authenticated;
grant execute on function public.community_set_selected_title(text)
  to authenticated;
grant execute on function public.community_player_selected_title(text)
  to authenticated;
grant execute on function public.admin_link_member(uuid, text)
  to authenticated;

do $$
declare
  default_title_id text;
  default_title text;
  default_title_points numeric;
  configured_rules jsonb;
  old_summaries jsonb;
  old_competition_totals jsonb;
begin
  select title_id, title, community_points
  into default_title_id, default_title, default_title_points
  from public.community_titles
  where lower(title) = lower('Community Member')
  limit 1;
  select rules
  into configured_rules
  from public.community_points_rules
  where singleton = true;
  if configured_rules is null then
    raise exception 'Community Points rules must be synced before applying migration 042';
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

  create temporary table newly_granted_community_member_titles (
    award_id bigint,
    user_id uuid,
    player_key text,
    title_id text,
    awarded_points numeric
  ) on commit drop;

  with eligible_members as (
    select
      profile.user_id,
      public.community_resolve_player_key(profile.player_key) as player_key
    from public.member_profiles as profile
    where profile.player_key is not null
      and not exists (
        select 1
        from public.community_title_awards as award
        where award.user_id = profile.user_id
          and award.title_id = default_title_id
      )
  ),
  inserted_awards as (
    insert into public.community_title_awards (
      player_key,
      title_id,
      awarded_points,
      award_reason,
      user_id
    )
    select
      member.player_key,
      default_title_id,
      default_title_points,
      'Granted as the default title for an existing linked member account',
      member.user_id
    from eligible_members as member
    on conflict (player_key, title_id) do nothing
    returning award_id, user_id, player_key, title_id, awarded_points
  )
  insert into pg_temp.newly_granted_community_member_titles
  select award_id, user_id, player_key, title_id, awarded_points
  from inserted_awards;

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
        where public.community_resolve_player_key(stats.player_key)
          = award.player_key
          and stats.competition <> 'titles'
      ),
      (
        select min(stats.player_name)
        from public.team_match_stats as stats
        where public.community_resolve_player_key(stats.player_key)
          = award.player_key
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
  from pg_temp.newly_granted_community_member_titles as award;

  insert into public.stats_activity (
    player_key,
    activity_type,
    previous_value,
    new_value,
    changed_competitions
  )
  select
    award.player_key,
    'stats_update',
    0,
    1,
    jsonb_build_array(jsonb_build_object(
      'competition', 'titles',
      'title_id', award.title_id,
      'title', default_title,
      'points_gained', award.awarded_points
    ))
  from pg_temp.newly_granted_community_member_titles as award;

  update public.member_profiles as profile
  set selected_title_id = default_title_id
  where profile.player_key is not null
    and profile.selected_title_id is null
    and exists (
      select 1
      from public.community_title_awards as award
      where award.user_id = profile.user_id
        and award.title_id = default_title_id
    );

  if exists (select 1 from pg_temp.newly_granted_community_member_titles) then
    perform public.community_points_rebuild(
      configured_rules,
      old_summaries,
      old_competition_totals
    );
  end if;
end;
$$;
