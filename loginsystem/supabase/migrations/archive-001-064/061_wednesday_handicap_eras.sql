-- Wednesday Handicap eras (migration 061).
--
-- The Wednesday Handicap was played at Alverstoke before 2022 and its
-- Competitions tab rows now say so: seasons starting before 2022 take the
-- `alverstoke` bucket, 2022 onwards takes the bucket on the sheet
-- (`general` today). The split is stored in the rules as
-- competitions.peteroberts.bucket_before_2022 by the rules sync.
--
-- Existing pre-2022 Wednesday Handicap rows are moved to the Alverstoke
-- bucket here; future stats refreshes rewrite them from the sheet.

insert into public.clubs (club_id, display_name, league_master_club_id) values
  ('alverstoke', 'Alverstoke', null)
on conflict (club_id) do update
set display_name = excluded.display_name;

update public.competition_stats
set club_id = 'alverstoke'
where competition = 'peteroberts'
  and season ~ '^[0-9]{4}/'
  and substring(season from 1 for 4)::integer < 2022;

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

  -- Buckets come from the Competitions tab. A missing bucket falls back to
  -- the built-in defaults below; anything present must be a real bucket.
  if exists (
    select 1
    from unnest(array[
      'peteroberts',
      'juniorclubnight',
      'sltc',
      'racketballclubnight',
      'boxleagues',
      'generationcup'
    ]) as required(competition)
    where coalesce(
      nullif(rules_payload #>> array['competitions', required.competition, 'bucket'], ''),
      case required.competition
        when 'peteroberts' then 'general'
        when 'sltc' then 'general'
        else 'lee'
      end
    ) not in ('lee', 'abshot', 'alverstoke', 'general')
  ) then
    raise exception 'A competition bucket in the rules is invalid';
  end if;

  if coalesce(
    nullif(rules_payload #>> array['competitions', 'peteroberts', 'bucket_before_2022'], ''),
    'alverstoke'
  ) not in ('lee', 'abshot', 'alverstoke', 'general') then
    raise exception 'The pre-2022 Wednesday Handicap bucket in the rules is invalid';
  end if;

  if coalesce(
    nullif(rules_payload #>> array['competitions', 'teams', 'bucket'], ''),
    'dynamic'
  ) not in ('lee', 'abshot', 'alverstoke', 'general', 'dynamic') then
    raise exception 'The Teams bucket in the rules is invalid';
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
  where competition not in ('teams', 'ladies_teams', 'racketball_teams');

  insert into public.competition_stats (
    player_key,
    player_name,
    club_id,
    competition,
    season,
    points,
    details
  )
  select
    imported.player_key,
    imported.player_name,
    case imported.competition
      -- Rewritten by the points rebuild from the club actually played
      -- for; the placeholder is replaced there.
      when 'teams' then 'lee'
      when 'ladies_teams' then 'lee'
      when 'racketball_teams' then 'lee'
      when 'peteroberts' then
        case
          when imported.season ~ '^[0-9]{4}/'
            and substring(imported.season from 1 for 4)::integer < 2022
            then coalesce(
              nullif(rules_payload #>> array['competitions', 'peteroberts', 'bucket_before_2022'], ''),
              'alverstoke'
            )
          else coalesce(
            nullif(rules_payload #>> array['competitions', 'peteroberts', 'bucket'], ''),
            'general'
          )
        end
      when 'juniorclubnight' then coalesce(
        nullif(rules_payload #>> array['competitions', 'juniorclubnight', 'bucket'], ''),
        'lee'
      )
      when 'sltc' then coalesce(
        nullif(rules_payload #>> array['competitions', 'sltc', 'bucket'], ''),
        'general'
      )
      when 'racketballclubnight' then coalesce(
        nullif(rules_payload #>> array['competitions', 'racketballclubnight', 'bucket'], ''),
        'lee'
      )
      when 'boxleagues' then coalesce(
        nullif(rules_payload #>> array['competitions', 'boxleagues', 'bucket'], ''),
        'lee'
      )
      when 'generationcup' then coalesce(
        nullif(rules_payload #>> array['competitions', 'generationcup', 'bucket'], ''),
        'lee'
      )
      else 'general'
    end,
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

revoke all on function public.admin_import_community_points(jsonb, jsonb)
  from public, anon, authenticated;
grant execute on function public.admin_import_community_points(jsonb, jsonb)
  to authenticated;
