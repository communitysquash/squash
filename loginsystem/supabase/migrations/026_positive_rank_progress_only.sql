-- Keep overall stats activity focused on ranks a player climbed to earn.
-- This also corrects the functions if migration 025 was already applied.

do $$
declare
  function_definition text;
  corrected_definition text;
begin
  function_definition := pg_get_functiondef(
    'public.admin_replace_competition_data(jsonb, jsonb)'::regprocedure
  );
  corrected_definition := replace(
    function_definition,
    'current.rank <> previous.rank',
    'current.rank < previous.rank'
  );
  if corrected_definition <> function_definition then
    execute corrected_definition;
  end if;

  function_definition := pg_get_functiondef(
    'public.community_recent_stats_activity(integer, integer)'::regprocedure
  );
  corrected_definition := replace(
    function_definition,
    'activity.progress_new_rank <> activity.progress_previous_rank',
    'activity.progress_new_rank < activity.progress_previous_rank'
  );
  if corrected_definition <> function_definition then
    execute corrected_definition;
  end if;
end;
$$;
