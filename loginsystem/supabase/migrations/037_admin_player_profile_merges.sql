-- Preserve alternate competition names while routing their results to one player.

create table public.community_player_aliases (
  alias_player_key text primary key check (alias_player_key <> ''),
  canonical_player_key text not null check (canonical_player_key <> ''),
  canonical_player_name text not null check (btrim(canonical_player_name) <> ''),
  merged_by uuid not null references auth.users (id),
  merged_at timestamptz not null default now(),
  check (alias_player_key <> canonical_player_key)
);

alter table public.community_player_aliases enable row level security;
revoke all on public.community_player_aliases from public, anon, authenticated;

create or replace function public.community_canonicalize_player_result()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  alias_record record;
begin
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

create trigger community_player_alias_competition_stats
before insert or update
on public.competition_stats
for each row execute function public.community_canonicalize_player_result();

create trigger community_player_alias_team_match_stats
before insert or update
on public.team_match_stats
for each row execute function public.community_canonicalize_player_result();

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

create or replace function public.admin_merge_player_profiles(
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
  keep_name text;
  configured_rules jsonb;
  old_summaries jsonb;
  old_competition_totals jsonb;
  linked_account_count integer;
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;
  if nullif(btrim(source_player_key), '') is null
    or nullif(btrim(keep_player_key), '') is null then
    raise exception 'Choose both player profiles before merging';
  end if;

  select alias.canonical_player_key
  into source_canonical
  from public.community_player_aliases as alias
  where alias.alias_player_key = source_player_key;
  source_canonical := coalesce(source_canonical, source_player_key);

  select alias.canonical_player_key
  into keep_canonical
  from public.community_player_aliases as alias
  where alias.alias_player_key = keep_player_key;
  keep_canonical := coalesce(keep_canonical, keep_player_key);

  if source_canonical = keep_canonical then
    raise exception 'These names already belong to the same player profile';
  end if;

  if not exists (
    select 1
    from public.competition_stats as stats
    where stats.player_key = keep_canonical
  ) and not exists (
    select 1
    from public.team_match_stats as stats
    where stats.player_key = keep_canonical
  ) then
    raise exception 'The profile to keep has no competition results';
  end if;
  if not exists (
    select 1
    from public.competition_stats as stats
    where stats.player_key = source_canonical
  ) and not exists (
    select 1
    from public.team_match_stats as stats
    where stats.player_key = source_canonical
  ) then
    raise exception 'The profile to merge has no competition results';
  end if;

  select min(names.player_name)
  into keep_name
  from (
    select stats.player_name
    from public.competition_stats as stats
    where stats.player_key = keep_canonical
    union all
    select stats.player_name
    from public.team_match_stats as stats
    where stats.player_key = keep_canonical
  ) as names;

  select count(*)
  into linked_account_count
  from public.member_profiles as profile
  where profile.player_key = keep_canonical
    or profile.player_key in (
      select alias.alias_player_key
      from public.community_player_aliases as alias
      where alias.canonical_player_key = keep_canonical
    )
    or profile.player_key = source_canonical
    or profile.player_key in (
      select alias.alias_player_key
      from public.community_player_aliases as alias
      where alias.canonical_player_key = source_canonical
    );
  if linked_account_count > 1 then
    raise exception 'Both profiles are linked to member accounts. Unlink one account from its player profile before merging.';
  end if;

  select rules
  into configured_rules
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

  update public.competition_stats as stats
  set player_key = keep_canonical,
      player_name = keep_name
  where stats.player_key = source_canonical
    or stats.player_key in (
      select alias.alias_player_key
      from public.community_player_aliases as alias
      where alias.canonical_player_key = source_canonical
    );
  update public.team_match_stats as stats
  set player_key = keep_canonical,
      player_name = keep_name
  where stats.player_key = source_canonical
    or stats.player_key in (
      select alias.alias_player_key
      from public.community_player_aliases as alias
      where alias.canonical_player_key = source_canonical
    );
  update public.stats_activity as activity
  set player_key = keep_canonical
  where activity.player_key = source_canonical
    or activity.player_key in (
      select alias.alias_player_key
      from public.community_player_aliases as alias
      where alias.canonical_player_key = source_canonical
    );
  update public.member_profiles as profile
  set player_key = keep_canonical
  where profile.player_key = source_canonical
    or profile.player_key in (
      select alias.alias_player_key
      from public.community_player_aliases as alias
      where alias.canonical_player_key = source_canonical
    );

  update public.community_player_aliases as alias
  set canonical_player_key = keep_canonical,
      canonical_player_name = keep_name
  where alias.canonical_player_key = source_canonical;
  insert into public.community_player_aliases (
    alias_player_key,
    canonical_player_key,
    canonical_player_name,
    merged_by
  )
  values (
    source_canonical,
    keep_canonical,
    keep_name,
    (select auth.uid())
  )
  on conflict (alias_player_key) do update
    set canonical_player_key = excluded.canonical_player_key,
        canonical_player_name = excluded.canonical_player_name,
        merged_by = excluded.merged_by,
        merged_at = now();

  perform public.community_points_rebuild(
    configured_rules,
    old_summaries,
    old_competition_totals
  );
  return keep_canonical;
end;
$$;

create or replace view public.member_team_stats
with (security_invoker = false)
as
select
  stats.season,
  case
    when bool_and(coalesce(member.share_competition_stats, true))
      then min(stats.player_name)
    else 'Anonymous player'
  end as player_name,
  case
    when bool_and(coalesce(member.share_competition_stats, true))
      then stats.player_key
    else null
  end as player_key,
  sum(stats.matches_played)::integer as matches_played,
  sum(stats.matches_won)::integer as matches_won,
  sum(stats.games_won)::integer as games_won,
  min(stats.highest_team)::integer as highest_team,
  max(stats.refreshed_at) as refreshed_at,
  stats.competition_id
from public.team_match_stats as stats
left join public.member_profiles as member
  on member.player_key = stats.player_key
group by stats.season, stats.player_key, stats.competition_id;

revoke all on function public.community_canonicalize_player_result()
  from public, anon, authenticated;
revoke all on function public.admin_list_player_merge_candidates()
  from public, anon;
grant execute on function public.admin_list_player_merge_candidates()
  to authenticated;
revoke all on function public.admin_merge_player_profiles(text, text)
  from public, anon, authenticated;
grant execute on function public.admin_merge_player_profiles(text, text)
  to authenticated;
