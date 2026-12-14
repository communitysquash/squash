-- Rank changes only count as progress when the player earned points.
-- This removes rank-only activity and filters previously recorded pass-downs.

do $$
declare
  function_definition text;
  corrected_definition text;
begin
  function_definition := pg_get_functiondef(
    'public.admin_replace_competition_data(jsonb, jsonb)'::regprocedure
  );
  if position('and current.rank < previous.rank' in function_definition) > 0 then
    corrected_definition := replace(
      function_definition,
      'and current.rank < previous.rank',
      'and false'
    );
  elsif position('and false' in function_definition) > 0 then
    corrected_definition := function_definition;
  else
    raise exception 'Could not find the rank-only import condition; no changes were applied';
  end if;
  if corrected_definition <> function_definition then
    execute corrected_definition;
  end if;

  function_definition := pg_get_functiondef(
    'public.community_recent_stats_activity(integer, integer)'::regprocedure
  );
  if position(
    'and activity.progress_new_rank < activity.progress_previous_rank'
    in function_definition
  ) > 0 then
    corrected_definition := replace(
      function_definition,
      'and activity.progress_new_rank < activity.progress_previous_rank',
      'and false'
    );
  elsif position('and false' in function_definition) > 0 then
    corrected_definition := function_definition;
  else
    raise exception 'Could not find the rank-only activity filter; no changes were applied';
  end if;
  if corrected_definition <> function_definition then
    execute corrected_definition;
  end if;
end;
$$;
