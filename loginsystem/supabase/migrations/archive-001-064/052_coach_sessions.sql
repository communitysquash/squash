-- Coach-created session pages from spreadsheets (migration 052).
--
-- A coach spreadsheet (currently Mark's) holds one tab per session page.
-- Each tab lists the labelled fields of the standard session page in
-- column B, with the editor's values in column C. The Admin "Mark's
-- sessions" button reads the spreadsheet and replaces that spreadsheet's
-- rows here through admin_sync_coach_sessions below.
--
-- Rows are published: the public site (anonymous visitors included) can
-- read them, and builds one extra tab per row in the Racketball section,
-- after Racketball Night, using the stored values in the standard
-- session page layout.

create table if not exists public.community_coach_sessions (
  session_row_id bigint generated always as identity primary key,
  source_spreadsheet_id text not null,
  source_gid text not null,
  source_tab_name text not null,
  page_id text not null,
  tab_name text not null,
  title1_overview text not null default '',
  title2_describer text not null default '',
  description text not null default '',
  when_value text not null default '',
  when_note text not null default '',
  cost_value text not null default '',
  cost_note text not null default '',
  coach_value text not null default '',
  coach_note text not null default '',
  footnote_lime text not null default '',
  footnote_title text not null default '',
  footnote_describer text not null default '',
  sort_order integer not null default 0,
  updated_at timestamptz not null default now(),
  constraint community_coach_sessions_source_unique
    unique (source_spreadsheet_id, source_gid),
  constraint community_coach_sessions_page_unique
    unique (page_id)
);

create index if not exists community_coach_sessions_order_idx
  on public.community_coach_sessions (sort_order, source_gid);

alter table public.community_coach_sessions enable row level security;

revoke all on public.community_coach_sessions from public, anon, authenticated;
grant select on public.community_coach_sessions to anon, authenticated;

drop policy if exists community_coach_sessions_public_read
  on public.community_coach_sessions;
create policy community_coach_sessions_public_read
  on public.community_coach_sessions
  for select
  to anon, authenticated
  using (true);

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
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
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
