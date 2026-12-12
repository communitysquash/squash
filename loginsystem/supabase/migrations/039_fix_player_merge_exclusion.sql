-- Avoid ambiguity between exclusion columns and function parameters.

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
