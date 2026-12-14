-- Scoped tool access for members (migration 053).
--
-- Administrators keep full access. Other members can be granted individual
-- tools, scoped to one spreadsheet or section, without becoming admins:
--
--   tool = 'coach_sessions', scope = '<spreadsheet id>'
--
-- A grant with scope '' covers every scope of that tool. The coach
-- sessions sync function accepts administrators and holders of the
-- matching grant, and nobody else. Future tools follow the same shape:
-- one row grants one tool (optionally for one scope) to one member.
--
-- Grants are managed in the Admin panel under "Tool access"
-- (administrators only) through the functions below.

create table if not exists public.member_tool_grants (
  grant_id bigint generated always as identity primary key,
  user_id uuid not null references public.member_profiles (user_id) on delete cascade,
  tool text not null check (tool in ('coach_sessions')),
  scope text not null default '',
  granted_by uuid references public.member_profiles (user_id) on delete set null,
  created_at timestamptz not null default now(),
  constraint member_tool_grants_user_tool_scope_unique
    unique (user_id, tool, scope)
);

alter table public.member_tool_grants enable row level security;

revoke all on public.member_tool_grants from public, anon, authenticated;
grant select on public.member_tool_grants to authenticated;

drop policy if exists member_tool_grants_own_read
  on public.member_tool_grants;
create policy member_tool_grants_own_read
  on public.member_tool_grants
  for select
  to authenticated
  using (
    user_id = (select auth.uid())
    or (select public.is_member_admin())
  );

create or replace function public.has_tool_grant(
  tool_name text,
  tool_scope text default ''
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.member_tool_grants as grants
    where grants.user_id = (select auth.uid())
      and grants.tool = tool_name
      and (grants.scope = '' or grants.scope = coalesce(tool_scope, ''))
  );
$$;

revoke all on function public.has_tool_grant(text, text)
  from public, anon, authenticated;
grant execute on function public.has_tool_grant(text, text)
  to authenticated;

create or replace function public.current_member_tool_grants()
returns table (
  tool text,
  scope text
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if (select auth.uid()) is null then
    return;
  end if;

  return query
  select grants.tool, grants.scope
  from public.member_tool_grants as grants
  where grants.user_id = (select auth.uid())
  order by grants.tool, grants.scope;
end;
$$;

revoke all on function public.current_member_tool_grants()
  from public, anon, authenticated;
grant execute on function public.current_member_tool_grants()
  to authenticated;

create or replace function public.admin_list_member_tool_grants()
returns table (
  user_id uuid,
  display_name text,
  email text,
  tool text,
  scope text,
  created_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    profile.user_id,
    profile.display_name,
    account.email::text,
    grants.tool,
    grants.scope,
    grants.created_at
  from public.member_tool_grants as grants
  join public.member_profiles as profile
    on profile.user_id = grants.user_id
  join auth.users as account
    on account.id = grants.user_id
  where public.is_member_admin()
  order by profile.display_name, grants.tool, grants.scope;
$$;

revoke all on function public.admin_list_member_tool_grants()
  from public, anon, authenticated;
grant execute on function public.admin_list_member_tool_grants()
  to authenticated;

create or replace function public.admin_grant_member_tool(
  target_user_id uuid,
  tool_name text,
  tool_scope text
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

  if tool_name is distinct from 'coach_sessions' then
    raise exception 'Unknown tool: %', tool_name;
  end if;

  if not exists (
    select 1
    from public.member_profiles as profile
    where profile.user_id = target_user_id
  ) then
    raise exception 'Member not found';
  end if;

  insert into public.member_tool_grants (
    user_id,
    tool,
    scope,
    granted_by
  ) values (
    target_user_id,
    tool_name,
    coalesce(tool_scope, ''),
    (select auth.uid())
  )
  on conflict (user_id, tool, scope) do nothing;
end;
$$;

revoke all on function public.admin_grant_member_tool(uuid, text, text)
  from public, anon, authenticated;
grant execute on function public.admin_grant_member_tool(uuid, text, text)
  to authenticated;

create or replace function public.admin_revoke_member_tool(
  target_user_id uuid,
  tool_name text,
  tool_scope text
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

  delete from public.member_tool_grants as grants
  where grants.user_id = target_user_id
    and grants.tool = tool_name
    and grants.scope = coalesce(tool_scope, '');
end;
$$;

revoke all on function public.admin_revoke_member_tool(uuid, text, text)
  from public, anon, authenticated;
grant execute on function public.admin_revoke_member_tool(uuid, text, text)
  to authenticated;

-- The coach sessions sync, updated to accept tool-grant holders.
create or replace function public.admin_sync_coach_sessions(
  sessions_payload jsonb,
  spreadsheet_id text
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  session_record record;
  synced_count integer := 0;
begin
  if not (public.is_member_admin() or public.has_tool_grant('coach_sessions', spreadsheet_id)) then
    raise exception 'Coach sessions access required';
  end if;

  if jsonb_typeof(sessions_payload) is distinct from 'array'
     or jsonb_array_length(sessions_payload) = 0 then
    raise exception 'No coach sessions were supplied; existing sessions were kept';
  end if;

  delete from public.community_coach_sessions as existing
  where existing.source_spreadsheet_id = spreadsheet_id
    and not exists (
      select 1
      from jsonb_array_elements(sessions_payload) as incoming(value)
      where incoming.value ->> 'source_gid' = existing.source_gid
    );

  for session_record in
    select value
    from jsonb_array_elements(sessions_payload) as incoming(value)
  loop
    insert into public.community_coach_sessions (
      source_spreadsheet_id,
      source_gid,
      source_tab_name,
      page_id,
      tab_name,
      title1_overview,
      title2_describer,
      description,
      when_value,
      when_note,
      cost_value,
      cost_note,
      coach_value,
      coach_note,
      footnote_lime,
      footnote_title,
      footnote_describer,
      sort_order,
      updated_at
    ) values (
      spreadsheet_id,
      session_record.value ->> 'source_gid',
      coalesce(session_record.value ->> 'source_tab_name', ''),
      session_record.value ->> 'page_id',
      session_record.value ->> 'tab_name',
      coalesce(session_record.value ->> 'title1_overview', ''),
      coalesce(session_record.value ->> 'title2_describer', ''),
      coalesce(session_record.value ->> 'description', ''),
      coalesce(session_record.value ->> 'when_value', ''),
      coalesce(session_record.value ->> 'when_note', ''),
      coalesce(session_record.value ->> 'cost_value', ''),
      coalesce(session_record.value ->> 'cost_note', ''),
      coalesce(session_record.value ->> 'coach_value', ''),
      coalesce(session_record.value ->> 'coach_note', ''),
      coalesce(session_record.value ->> 'footnote_lime', ''),
      coalesce(session_record.value ->> 'footnote_title', ''),
      coalesce(session_record.value ->> 'footnote_describer', ''),
      coalesce(
        case
          when (session_record.value ->> 'sort_order') ~ '^-?[0-9]+$'
            then (session_record.value ->> 'sort_order')::integer
        end,
        0
      ),
      now()
    )
    on conflict (source_spreadsheet_id, source_gid) do update
    set
      source_tab_name = excluded.source_tab_name,
      page_id = excluded.page_id,
      tab_name = excluded.tab_name,
      title1_overview = excluded.title1_overview,
      title2_describer = excluded.title2_describer,
      description = excluded.description,
      when_value = excluded.when_value,
      when_note = excluded.when_note,
      cost_value = excluded.cost_value,
      cost_note = excluded.cost_note,
      coach_value = excluded.coach_value,
      coach_note = excluded.coach_note,
      footnote_lime = excluded.footnote_lime,
      footnote_title = excluded.footnote_title,
      footnote_describer = excluded.footnote_describer,
      sort_order = excluded.sort_order,
      updated_at = now();

    synced_count := synced_count + 1;
  end loop;

  return synced_count;
end;
$$;

revoke all on function public.admin_sync_coach_sessions(jsonb, text)
  from public, anon, authenticated;
grant execute on function public.admin_sync_coach_sessions(jsonb, text)
  to authenticated;
