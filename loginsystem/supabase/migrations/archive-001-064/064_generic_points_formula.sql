-- Generic weighted-fields points formula (migration 064).
--
-- Competitions whose points are a weighted sum of result fields plus the
-- season place bonus now declare that sum in the saved rules as
-- competitions.<id>.weighted_fields: { "<details field>": "<rule name>" }.
-- The rules sync fills it in for peteroberts, juniorclubnight, sltc,
-- racketballclubnight and generationcup; the maths is term-for-term the
-- old per-competition branches, which remain as fallback for saved rules
-- without descriptors. Box Leagues keeps its bespoke branch (highest-box
-- bonus lookup), as do team competitions (rebuilt separately).
--
-- A future competition with the same shape needs only a weighted_fields
-- descriptor in the rules plus a registry/bucket entry, with no new SQL.

create or replace function public.community_points_for_result(
  competition_key text,
  details jsonb,
  rules jsonb
)
returns numeric
language plpgsql
immutable
set search_path = ''
as $$
declare
  rule_set jsonb := rules #> array['competitions', competition_key];
  place integer := public.community_points_json_number(details, 'place')::integer;
  result_points numeric := 0;
  high_box integer;
  field_entry record;
begin
  if jsonb_typeof(rule_set -> 'weighted_fields') = 'object' then
    for field_entry in
      select entries.key as field_name, entries.value as rule_name
      from jsonb_each_text(rule_set -> 'weighted_fields') as entries
    loop
      result_points := result_points
        + public.community_points_json_number(details, field_entry.field_name)
          * public.community_points_json_number(rule_set, field_entry.rule_name);
    end loop;
    result_points := result_points
      + public.community_points_place_bonus(rules, competition_key, place);
  elsif competition_key = 'peteroberts' then
    result_points :=
      public.community_points_json_number(details, 'wins') * public.community_points_json_number(rule_set, 'win_match')
      + public.community_points_json_number(details, 'weeklyWins') * public.community_points_json_number(rule_set, 'weekly_wins')
      + public.community_points_json_number(details, 'runnersUp') * public.community_points_json_number(rule_set, 'weekly_runner_up')
      + public.community_points_json_number(details, 'weeks') * public.community_points_json_number(rule_set, 'weeks_played')
      + public.community_points_place_bonus(rules, competition_key, place);
  elsif competition_key = 'juniorclubnight' then
    result_points :=
      public.community_points_json_number(details, 'weeks') * public.community_points_json_number(rule_set, 'each_week_played')
      + public.community_points_json_number(details, 'score') * public.community_points_json_number(rule_set, 'each_point')
      + public.community_points_place_bonus(rules, competition_key, place);
  elsif competition_key = 'sltc' then
    result_points :=
      public.community_points_json_number(details, 'points') * public.community_points_json_number(rule_set, 'each_point')
      + public.community_points_place_bonus(rules, competition_key, place);
  elsif competition_key = 'racketballclubnight' then
    result_points :=
      public.community_points_json_number(details, 'score') * public.community_points_json_number(rule_set, 'each_point')
      + public.community_points_place_bonus(rules, competition_key, place);
  elsif competition_key = 'generationcup' then
    result_points :=
      public.community_points_json_number(details, 'score') * public.community_points_json_number(rule_set, 'each_point')
      + public.community_points_place_bonus(rules, competition_key, place);
  elsif competition_key = 'boxleagues' then
    high_box := public.community_points_json_number(details, 'highBox')::integer;
    result_points :=
      public.community_points_json_number(details, 'seasons') * public.community_points_json_number(rule_set, 'seasons_played')
      + public.community_points_json_number(details, 'played') * public.community_points_json_number(rule_set, 'matches_played')
      + public.community_points_json_number(details, 'won') * public.community_points_json_number(rule_set, 'matches_won')
      + public.community_points_json_number(details, 'points') * public.community_points_json_number(rule_set, 'league_points')
      + public.community_points_json_number(details, 'leagueChampions') * public.community_points_json_number(rule_set, 'league_championships')
      + public.community_points_json_number(
          rule_set -> 'highest_league_bonus',
          high_box::text
        );
  else
    raise exception 'Unsupported Community Points competition: %', competition_key;
  end if;

  return floor(result_points);
end;
$$;

revoke all on function public.community_points_for_result(text, jsonb, jsonb)
  from public, anon, authenticated;
