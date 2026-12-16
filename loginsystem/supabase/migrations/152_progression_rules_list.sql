-- Live progression power levels (migration 152).
--
-- Returns every live progression rule (ability, required level,
-- description) so the UI can show required levels dynamically --
-- e.g. the Groups page Create group button/message reads the
-- create_group level from here instead of hard-coding it, so
-- changing community_progression_rules.minimum_level updates
-- the site automatically. Rule levels are not secrets: the
-- points page already lists unlocked powers with their levels.

create function public.community_list_progression_rules()
returns table (
  ability_id text,
  minimum_level integer,
  description text
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    rules.ability_id,
    rules.minimum_level,
    rules.description
  from public.community_progression_rules as rules
  where rules.is_live
  order by rules.minimum_level, rules.ability_id;
$$;

revoke all on function public.community_list_progression_rules()
  from public, anon, authenticated;

grant execute on function public.community_list_progression_rules()
  to authenticated;
