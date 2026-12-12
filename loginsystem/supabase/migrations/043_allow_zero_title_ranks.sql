-- Allow the spreadsheet's rank zero and accept it in the rules sync RPC.

alter table public.community_titles
  drop constraint if exists community_titles_rank_check;
alter table public.community_titles
  add constraint community_titles_rank_nonnegative_check
  check (rank >= 0);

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
