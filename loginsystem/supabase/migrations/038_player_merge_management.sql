-- Add profile resolution, exclusions, merge history, undo, and member name choice.

alter table public.community_player_aliases
  add column alias_player_name text;

update public.community_player_aliases
set alias_player_name = initcap(
  replace(replace(alias_player_key, '-', ' '), '_', ' ')
)
where alias_player_name is null;

alter table public.community_player_aliases
  alter column alias_player_name set not null;

alter table public.competition_stats
  add column source_player_key text,
  add column source_player_name text;
alter table public.team_match_stats
  add column source_player_key text,
  add column source_player_name text;
alter table public.stats_activity
  add column source_player_key text;

update public.stats_activity
set source_player_key = player_key
where source_player_key is null;

create or replace function public.community_preserve_activity_player_key()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    new.source_player_key := coalesce(new.source_player_key, new.player_key);
  elsif new.source_player_key is null
    and new.player_key is distinct from old.player_key then
    new.source_player_key := old.player_key;
  end if;
  return new;
end;
$$;

create trigger community_preserve_activity_player_key
before insert or update on public.stats_activity
for each row execute function public.community_preserve_activity_player_key();

create or replace function public.community_fill_alias_player_name()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.alias_player_name := coalesce(
    nullif(btrim(new.alias_player_name), ''),
    new.alias_player_key
  );
  return new;
end;
$$;

create trigger community_fill_alias_player_name
before insert on public.community_player_aliases
for each row execute function public.community_fill_alias_player_name();
create table public.community_player_merge_exclusions (
  first_player_key text not null,
  second_player_key text not null,
  excluded_by uuid not null references auth.users (id),
  excluded_at timestamptz not null default now(),
  primary key (first_player_key, second_player_key),
  check (first_player_key < second_player_key)
);

create table public.community_player_merge_history (
  merge_id uuid primary key default gen_random_uuid(),
  source_player_key text not null,
  keep_player_key text not null,
  source_player_keys text[] not null,
  merged_player_name text not null,
  source_competition_rows jsonb not null,
  source_team_rows jsonb not null,
  source_activity_rows jsonb not null,
  source_member_rows jsonb not null,
  source_shout_rows jsonb not null,
  source_friend_rows jsonb not null,
  source_alias_rows jsonb not null,
  merged_by uuid not null references auth.users (id),
  merged_at timestamptz not null default now(),
  undone_at timestamptz,
  undone_by uuid references auth.users (id)
);

alter table public.community_player_merge_exclusions enable row level security;
alter table public.community_player_merge_history enable row level security;
revoke all on public.community_player_merge_exclusions from public, anon, authenticated;
revoke all on public.community_player_merge_history from public, anon, authenticated;

create or replace function public.community_canonicalize_player_result()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  alias_record record;
begin
  if tg_op = 'UPDATE' then
    if new.source_player_key is null and new.player_key is distinct from old.player_key then
      new.source_player_key := old.player_key;
      new.source_player_name := old.player_name;
    end if;
  elsif new.source_player_key is null then
    new.source_player_key := new.player_key;
    new.source_player_name := new.player_name;
  end if;

  select alias.canonical_player_key, alias.canonical_player_name
  into alias_record
  from public.community_player_aliases as alias
  where alias.alias_player_key = new.player_key;

  if found then
    new.player_key := alias_record.canonical_player_key;
    new.player_name := alias_record.canonical_player_name;
  end if;
  return new;
end;
$$;

alter function public.community_player_profile(text, boolean)
  rename to community_player_profile_before_alias_resolution;
alter function public.community_player_activity(text, boolean)
  rename to community_player_activity_before_alias_resolution;

create or replace function public.community_resolve_player_key(target_key text)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (
      select alias.canonical_player_key
      from public.community_player_aliases as alias
      where alias.alias_player_key = target_key
    ),
    target_key
  );
$$;

create function public.community_player_profile(
  target_player_key text,
  include_all_shouts boolean default false
)
returns table (
  profile_user_id uuid,
  player_key text,
  player_name text,
  member_level integer,
  total_points numeric,
  player_rank integer,
  approved_avatar_path text,
  is_member boolean,
  member_role text,
  shout_count bigint,
  shouts jsonb,
  friend_count bigint,
  friend_limit integer,
  can_add_friend boolean,
  is_friend boolean,
  can_shout boolean,
  viewer_user_id uuid,
  viewer_level integer,
  viewer_friends_used bigint,
  viewer_friend_limit integer,
  viewer_linked boolean,
  viewer_can_add_friend boolean,
  viewer_player_key text,
  viewer_is_admin boolean
)
language sql
security definer
set search_path = ''
as $$
  select profile.*
  from public.community_player_profile_before_alias_resolution(
    public.community_resolve_player_key(target_player_key),
    include_all_shouts
  ) as profile;
$$;

create function public.community_player_activity(
  target_player_key text,
  include_all_history boolean default false
)
returns table (
  activity_id bigint,
  activity_type text,
  points_gained numeric,
  previous_points numeric,
  new_points numeric,
  previous_rank integer,
  new_rank integer,
  previous_level integer,
  new_level integer,
  changed_competitions jsonb,
  created_at timestamptz
)
language sql
security definer
set search_path = ''
as $$
  select activity.*
  from public.community_player_activity_before_alias_resolution(
    public.community_resolve_player_key(target_player_key),
    include_all_history
  ) as activity;
$$;

create or replace function public.admin_list_player_merge_candidates()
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

create function public.admin_list_player_merge_exclusions()
returns table (first_player_key text, second_player_key text)
language sql
stable
security definer
set search_path = ''
as $$
  select distinct
    least(
      public.community_resolve_player_key(exclusion.first_player_key),
      public.community_resolve_player_key(exclusion.second_player_key)
    ),
    greatest(
      public.community_resolve_player_key(exclusion.first_player_key),
      public.community_resolve_player_key(exclusion.second_player_key)
    )
  from public.community_player_merge_exclusions as exclusion
  where public.is_member_admin()
    and public.community_resolve_player_key(exclusion.first_player_key)
      <> public.community_resolve_player_key(exclusion.second_player_key)
  order by 1, 2;
$$;

alter function public.admin_merge_player_profiles(text, text)
  rename to admin_merge_player_profiles_without_history;
revoke all on function public.admin_merge_player_profiles_without_history(text, text)
  from public, anon, authenticated;

create function public.admin_merge_player_profiles(
  source_player_key text,
  keep_player_key text
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  source_canonical text;
  keep_canonical text;
  source_keys text[];
  source_competition_rows jsonb;
  source_team_rows jsonb;
  source_activity_rows jsonb;
  source_member_rows jsonb;
  source_shout_rows jsonb;
  source_friend_rows jsonb;
  source_alias_rows jsonb;
  merged_name text;
  merge_result text;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;

  source_canonical := public.community_resolve_player_key(source_player_key);
  keep_canonical := public.community_resolve_player_key(keep_player_key);
  if source_canonical = keep_canonical then
    raise exception 'These names already belong to the same player profile';
  end if;

  select array_agg(keys.player_key order by keys.player_key)
  into source_keys
  from (
    select source_canonical as player_key
    union
    select alias.alias_player_key
    from public.community_player_aliases as alias
    where alias.canonical_player_key = source_canonical
  ) as keys;

  select min(names.player_name)
  into merged_name
  from (
    select stats.player_name
    from public.competition_stats as stats
    where stats.player_key = keep_canonical
    union all
    select stats.player_name
    from public.team_match_stats as stats
    where stats.player_key = keep_canonical
  ) as names;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', stats.id,
    'player_key', stats.player_key,
    'player_name', stats.player_name,
    'source_player_key', stats.source_player_key,
    'source_player_name', stats.source_player_name
  )), '[]'::jsonb)
  into source_competition_rows
  from public.competition_stats as stats
  where stats.player_key = any(source_keys);

  select coalesce(jsonb_agg(jsonb_build_object(
    'season', stats.season,
    'competition_id', stats.competition_id,
    'source_player_id', stats.source_player_id,
    'player_key', stats.player_key,
    'player_name', stats.player_name,
    'source_player_key', stats.source_player_key,
    'source_player_name', stats.source_player_name
  )), '[]'::jsonb)
  into source_team_rows
  from public.team_match_stats as stats
  where stats.player_key = any(source_keys);

  select coalesce(jsonb_agg(jsonb_build_object(
    'activity_id', activity.activity_id,
    'player_key', activity.player_key,
    'source_player_key', activity.source_player_key
  )), '[]'::jsonb)
  into source_activity_rows
  from public.stats_activity as activity
  where activity.player_key = any(source_keys);

  select coalesce(jsonb_agg(jsonb_build_object(
    'user_id', profile.user_id,
    'player_key', profile.player_key
  )), '[]'::jsonb)
  into source_member_rows
  from public.member_profiles as profile
  where profile.player_key = any(source_keys);

  select coalesce(jsonb_agg(jsonb_build_object(
    'shout_id', shout.shout_id,
    'target_player_key', shout.target_player_key
  )), '[]'::jsonb)
  into source_shout_rows
  from public.community_profile_shouts as shout
  where shout.target_player_key = any(source_keys);

  select coalesce(jsonb_agg(jsonb_build_object(
    'user_id', friendship.user_id,
    'friend_user_id', friendship.friend_user_id,
    'friend_player_key', friendship.friend_player_key,
    'created_at', friendship.created_at
  )), '[]'::jsonb)
  into source_friend_rows
  from public.community_friends as friendship
  where friendship.friend_player_key = any(source_keys)
    or friendship.friend_player_key = keep_canonical;

  select coalesce(jsonb_agg(to_jsonb(alias)), '[]'::jsonb)
  into source_alias_rows
  from public.community_player_aliases as alias
  where alias.canonical_player_key in (source_canonical, keep_canonical);

  merge_result := public.admin_merge_player_profiles_without_history(
    source_canonical,
    keep_canonical
  );

  update public.community_player_aliases as alias
  set alias_player_name = coalesce(
    (
      select source.player_name
      from jsonb_to_recordset(source_competition_rows) as source(
        id bigint,
        player_key text,
        player_name text,
        source_player_key text,
        source_player_name text
      )
      where source.player_key = alias.alias_player_key
      limit 1
    ),
    (
      select source.player_name
      from jsonb_to_recordset(source_team_rows) as source(
        season text,
        competition_id text,
        source_player_id text,
        player_key text,
        player_name text,
        source_player_key text,
        source_player_name text
      )
      where source.player_key = alias.alias_player_key
      limit 1
    ),
    alias.alias_player_key
  )
  where alias.alias_player_key = any(source_keys);

  update public.community_profile_shouts
  set target_player_key = keep_canonical
  where target_player_key = any(source_keys);
  with duplicate_friends as (
    select
      friendship.ctid,
      row_number() over (
        partition by friendship.user_id
        order by
          (friendship.friend_player_key = keep_canonical) desc,
          friendship.created_at,
          friendship.friend_player_key
      ) as duplicate_number
    from public.community_friends as friendship
    where friendship.friend_player_key = any(source_keys)
      or friendship.friend_player_key = keep_canonical
  )
  delete from public.community_friends as friendship
  using duplicate_friends as duplicate
  where friendship.ctid = duplicate.ctid
    and duplicate.duplicate_number > 1;
  update public.community_friends
  set friend_player_key = keep_canonical
  where friend_player_key = any(source_keys);

  insert into public.community_player_merge_history (
    source_player_key,
    keep_player_key,
    source_player_keys,
    merged_player_name,
    source_competition_rows,
    source_team_rows,
    source_activity_rows,
    source_member_rows,
    source_shout_rows,
    source_friend_rows,
    source_alias_rows,
    merged_by
  )
  values (
    source_canonical,
    keep_canonical,
    source_keys,
    merged_name,
    source_competition_rows,
    source_team_rows,
    source_activity_rows,
    source_member_rows,
    source_shout_rows,
    source_friend_rows,
    source_alias_rows,
    (select auth.uid())
  );
  return merge_result;
end;
$$;

create or replace function public.admin_mark_player_names_not_same(
  first_player_key text,
  second_player_key text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  first_key text := public.community_resolve_player_key(first_player_key);
  second_key text := public.community_resolve_player_key(second_player_key);
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;
  if first_key = second_key then
    raise exception 'These names already belong to the same profile';
  end if;
  insert into public.community_player_merge_exclusions (
    first_player_key,
    second_player_key,
    excluded_by
  )
  values (
    least(first_key, second_key),
    greatest(first_key, second_key),
    (select auth.uid())
  )
  on conflict on constraint community_player_merge_exclusions_pkey do nothing;
end;
$$;

create or replace function public.admin_unmark_player_names_not_same(
  first_player_key text,
  second_player_key text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;
  delete from public.community_player_merge_exclusions as exclusion
  where least(
      public.community_resolve_player_key(
        exclusion.first_player_key
      ),
      public.community_resolve_player_key(
        exclusion.second_player_key
      )
    ) = least(
      public.community_resolve_player_key(first_player_key),
      public.community_resolve_player_key(second_player_key)
    )
    and greatest(
      public.community_resolve_player_key(
        exclusion.first_player_key
      ),
      public.community_resolve_player_key(
        exclusion.second_player_key
      )
    ) = greatest(
      public.community_resolve_player_key(first_player_key),
      public.community_resolve_player_key(second_player_key)
    );
end;
$$;

create or replace function public.admin_list_player_merge_candidates()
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

create function public.admin_list_player_merge_history()
returns table (
  merge_id uuid,
  source_player_key text,
  keep_player_key text,
  merged_player_name text,
  merged_at timestamptz,
  undone_at timestamptz,
  can_unmerge boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    history.merge_id,
    history.source_player_key,
    history.keep_player_key,
    history.merged_player_name,
    history.merged_at,
    history.undone_at,
    not exists (
      select 1
      from public.community_player_merge_history as later
      where later.undone_at is null
        and later.merged_at > history.merged_at
        and (
          later.keep_player_key = history.keep_player_key
          or later.source_player_key = history.keep_player_key
          or later.source_player_keys && array[history.keep_player_key]
          or public.community_resolve_player_key(later.keep_player_key)
            = public.community_resolve_player_key(history.keep_player_key)
          or later.source_player_keys
            && array[public.community_resolve_player_key(history.keep_player_key)]
        )
    )
  from public.community_player_merge_history as history
  where public.is_member_admin()
  order by history.merged_at desc;
$$;

create function public.admin_unmerge_player_profiles(target_merge_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  history public.community_player_merge_history%rowtype;
  current_keep_key text;
  current_summaries jsonb;
  current_totals jsonb;
  configured_rules jsonb;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;
  select *
  into history
  from public.community_player_merge_history
  where merge_id = target_merge_id
    and undone_at is null
  for update;
  if not found then
    raise exception 'Active merge record not found';
  end if;
  current_keep_key := public.community_resolve_player_key(history.keep_player_key);
  if exists (
    select 1
    from public.community_player_merge_history as later
    where later.undone_at is null
      and later.merged_at > history.merged_at
      and (
        later.keep_player_key = history.keep_player_key
        or later.source_player_key = history.keep_player_key
        or later.source_player_keys && array[history.keep_player_key]
        or public.community_resolve_player_key(later.keep_player_key) = current_keep_key
        or later.source_player_keys && array[current_keep_key]
      )
  ) then
    raise exception 'Undo later merges involving this profile first';
  end if;
  if exists (
    select 1
    from public.member_profiles as profile
    where public.community_resolve_player_key(profile.player_key) = current_keep_key
      and profile.user_id not in (
        select source.user_id
        from jsonb_to_recordset(history.source_member_rows) as source(
          user_id uuid,
          player_key text
        )
      )
  ) then
    raise exception 'Another member account is now linked to the kept profile; unlink it before undoing this merge';
  end if;
  select rules into configured_rules
  from public.community_points_rules
  where singleton = true;
  if configured_rules is null then
    raise exception 'Community Points rules have not been loaded';
  end if;

  select coalesce(jsonb_agg(to_jsonb(summary)), '[]'::jsonb)
  into current_summaries
  from public.player_summaries as summary;
  select coalesce(jsonb_agg(to_jsonb(totals)), '[]'::jsonb)
  into current_totals
  from (
    select player_key, competition, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key, competition
  ) as totals;

  delete from public.community_player_aliases
  where alias_player_key = any(history.source_player_keys)
    or canonical_player_key = current_keep_key;

  update public.competition_stats as stats
  set player_key = stats.source_player_key,
      player_name = stats.source_player_name
  where stats.player_key = current_keep_key
    and stats.source_player_key = any(history.source_player_keys);
  update public.team_match_stats as stats
  set player_key = stats.source_player_key,
      player_name = stats.source_player_name
  where stats.player_key = current_keep_key
    and stats.source_player_key = any(history.source_player_keys);
  update public.stats_activity as activity
  set player_key = activity.source_player_key
  where activity.player_key = current_keep_key
    and activity.source_player_key = any(history.source_player_keys);

  update public.competition_stats as stats
  set player_key = source.player_key,
      player_name = source.player_name,
      source_player_key = source.source_player_key,
      source_player_name = source.source_player_name
  from jsonb_to_recordset(history.source_competition_rows) as source(
    id bigint,
    player_key text,
    player_name text,
    source_player_key text,
    source_player_name text
  )
  where stats.id = source.id;
  update public.team_match_stats as stats
  set player_key = source.player_key,
      player_name = source.player_name,
      source_player_key = source.source_player_key,
      source_player_name = source.source_player_name
  from jsonb_to_recordset(history.source_team_rows) as source(
    season text,
    competition_id text,
    source_player_id text,
    player_key text,
    player_name text,
    source_player_key text,
    source_player_name text
  )
  where stats.season = source.season
    and stats.competition_id = source.competition_id
    and stats.source_player_id = source.source_player_id;
  update public.stats_activity as activity
  set player_key = source.player_key,
      source_player_key = source.source_player_key
  from jsonb_to_recordset(history.source_activity_rows) as source(
    activity_id bigint,
    player_key text,
    source_player_key text
  )
  where activity.activity_id = source.activity_id;
  update public.member_profiles as profile
  set player_key = source.player_key
  from jsonb_to_recordset(history.source_member_rows) as source(
    user_id uuid,
    player_key text
  )
  where profile.user_id = source.user_id;
  update public.community_profile_shouts as shout
  set target_player_key = source.target_player_key
  from jsonb_to_recordset(history.source_shout_rows) as source(
    shout_id uuid,
    target_player_key text
  )
  where shout.shout_id = source.shout_id;
  delete from public.community_friends as friendship
  where friendship.friend_player_key = current_keep_key
    and friendship.created_at <= history.merged_at
    and friendship.user_id in (
      select source.user_id
      from jsonb_to_recordset(history.source_friend_rows) as source(
        user_id uuid,
        friend_user_id uuid,
        friend_player_key text,
        created_at timestamptz
      )
      where source.friend_player_key = any(history.source_player_keys)
    );
  insert into public.community_friends (
    user_id,
    friend_user_id,
    friend_player_key,
    created_at
  )
  select
    source.user_id,
    source.friend_user_id,
    source.friend_player_key,
    source.created_at
  from jsonb_to_recordset(history.source_friend_rows) as source(
    user_id uuid,
    friend_user_id uuid,
    friend_player_key text,
    created_at timestamptz
  )
  on conflict (user_id, friend_player_key) do nothing;

  insert into public.community_player_aliases (
    alias_player_key,
    canonical_player_key,
    canonical_player_name,
    alias_player_name,
    merged_by,
    merged_at
  )
  select
    source.alias_player_key,
    source.canonical_player_key,
    source.canonical_player_name,
    source.alias_player_name,
    source.merged_by,
    source.merged_at
  from jsonb_to_recordset(history.source_alias_rows) as source(
    alias_player_key text,
    canonical_player_key text,
    canonical_player_name text,
    alias_player_name text,
    merged_by uuid,
    merged_at timestamptz
  );

  update public.community_player_merge_history
  set undone_at = now(),
      undone_by = (select auth.uid())
  where merge_id = target_merge_id;
  perform public.community_points_rebuild(
    configured_rules,
    current_summaries,
    current_totals
  );
end;
$$;

create function public.community_list_player_profile_names()
returns table (
  player_key text,
  player_name text,
  is_preferred boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  linked_key text;
begin
  select profile.player_key
  into linked_key
  from public.member_profiles as profile
  where profile.user_id = (select auth.uid());
  if linked_key is null then
    return;
  end if;

  return query
  select linked_key, min(names.player_name), true
  from (
    select min(stats.player_name) as player_name
    from public.competition_stats as stats
    where stats.player_key = linked_key
    union
    select min(stats.player_name)
    from public.team_match_stats as stats
    where stats.player_key = linked_key
  ) as names
  group by linked_key
  having min(names.player_name) is not null
  union all
  select alias.alias_player_key, alias.alias_player_name, false
  from public.community_player_aliases as alias
  where alias.canonical_player_key = linked_key;
end;
$$;

create function public.community_set_preferred_player_name(target_key text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  user_key text;
  canonical_key text;
  new_name text;
  current_name text;
  rules jsonb;
  old_summaries jsonb;
  old_totals jsonb;
begin
  select profile.player_key
  into user_key
  from public.member_profiles as profile
  where profile.user_id = (select auth.uid());
  if user_key is null then
    raise exception 'A linked player profile is required';
  end if;
  canonical_key := public.community_resolve_player_key(user_key);
  if canonical_key <> user_key then
    update public.member_profiles
    set player_key = canonical_key
    where user_id = (select auth.uid());
  end if;
  if target_key <> canonical_key and not exists (
    select 1
    from public.community_player_aliases as alias
    where alias.alias_player_key = target_key
      and alias.canonical_player_key = canonical_key
  ) then
    raise exception 'That name is not part of your merged player profile';
  end if;
  if target_key = canonical_key then
    return canonical_key;
  end if;
  select alias.alias_player_name
  into new_name
  from public.community_player_aliases as alias
  where alias.alias_player_key = target_key;
  select min(names.player_name)
  into current_name
  from (
    select stats.player_name
    from public.competition_stats as stats
    where stats.player_key = canonical_key
    union all
    select stats.player_name
    from public.team_match_stats as stats
    where stats.player_key = canonical_key
  ) as names;

  select points.rules
  into rules
  from public.community_points_rules as points
  where points.singleton = true;
  if rules is null then
    raise exception 'Community Points rules have not been loaded';
  end if;
  select coalesce(jsonb_agg(to_jsonb(summary)), '[]'::jsonb)
  into old_summaries
  from public.player_summaries as summary;
  select coalesce(jsonb_agg(to_jsonb(totals)), '[]'::jsonb)
  into old_totals
  from (
    select player_key, competition, sum(coalesce(points, 0)) as total_points
    from public.competition_stats
    group by player_key, competition
  ) as totals;

  delete from public.community_player_aliases
  where alias_player_key = target_key;
  update public.competition_stats
  set player_key = target_key, player_name = new_name
  where player_key = canonical_key;
  update public.team_match_stats
  set player_key = target_key, player_name = new_name
  where player_key = canonical_key;
  update public.stats_activity
  set player_key = target_key
  where player_key = canonical_key;
  update public.community_profile_shouts
  set target_player_key = target_key
  where target_player_key = canonical_key;
  update public.community_friends
  set friend_player_key = target_key
  where friend_player_key = canonical_key;
  update public.community_player_aliases
  set canonical_player_key = target_key,
      canonical_player_name = new_name
  where canonical_player_key = canonical_key;
  insert into public.community_player_aliases (
    alias_player_key,
    canonical_player_key,
    canonical_player_name,
    alias_player_name,
    merged_by
  )
  values (
    canonical_key,
    target_key,
    new_name,
    coalesce(current_name, canonical_key),
    (select auth.uid())
  );
  update public.member_profiles
  set player_key = target_key
  where user_id = (select auth.uid());
  perform public.community_points_rebuild(rules, old_summaries, old_totals);
  return target_key;
end;
$$;

revoke all on function public.community_resolve_player_key(text)
  from public, anon, authenticated;
revoke all on function public.community_preserve_activity_player_key()
  from public, anon, authenticated;
revoke all on function public.community_fill_alias_player_name()
  from public, anon, authenticated;
revoke all on function public.community_player_profile_before_alias_resolution(text, boolean)
  from public, anon, authenticated;
revoke all on function public.community_player_activity_before_alias_resolution(text, boolean)
  from public, anon, authenticated;
revoke all on function public.community_player_profile(text, boolean)
  from public, anon, authenticated;
revoke all on function public.community_player_activity(text, boolean)
  from public, anon, authenticated;
grant execute on function public.community_player_profile(text, boolean)
  to authenticated;
grant execute on function public.community_player_activity(text, boolean)
  to authenticated;
revoke all on function public.admin_list_player_merge_candidates()
  from public, anon;
grant execute on function public.admin_list_player_merge_candidates()
  to authenticated;
revoke all on function public.admin_list_player_merge_exclusions()
  from public, anon, authenticated;
grant execute on function public.admin_list_player_merge_exclusions()
  to authenticated;
revoke all on function public.admin_merge_player_profiles(text, text)
  from public, anon;
grant execute on function public.admin_merge_player_profiles(text, text)
  to authenticated;
revoke all on function public.admin_mark_player_names_not_same(text, text)
  from public, anon, authenticated;
grant execute on function public.admin_mark_player_names_not_same(text, text)
  to authenticated;
revoke all on function public.admin_unmark_player_names_not_same(text, text)
  from public, anon, authenticated;
grant execute on function public.admin_unmark_player_names_not_same(text, text)
  to authenticated;
revoke all on function public.admin_list_player_merge_history()
  from public, anon, authenticated;
grant execute on function public.admin_list_player_merge_history()
  to authenticated;
revoke all on function public.admin_unmerge_player_profiles(uuid)
  from public, anon, authenticated;
grant execute on function public.admin_unmerge_player_profiles(uuid)
  to authenticated;
revoke all on function public.community_list_player_profile_names()
  from public, anon, authenticated;
grant execute on function public.community_list_player_profile_names()
  to authenticated;
revoke all on function public.community_set_preferred_player_name(text)
  from public, anon, authenticated;
grant execute on function public.community_set_preferred_player_name(text)
  to authenticated;
