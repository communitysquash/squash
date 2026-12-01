-- Public guest book with immediate display and administrator deletion.

create table if not exists public.community_guestbook_entries (
  entry_id bigint generated always as identity primary key,
  author_name text not null
    check (char_length(btrim(author_name)) between 1 and 60),
  message text not null
    check (char_length(btrim(message)) between 1 and 500),
  author_user_id uuid references auth.users (id) on delete set null,
  created_at timestamptz not null default now()
);

create index if not exists community_guestbook_entries_recent_idx
  on public.community_guestbook_entries (created_at desc, entry_id desc);

alter table public.community_guestbook_entries enable row level security;
revoke all on public.community_guestbook_entries from public, anon, authenticated;

create or replace function public.community_guestbook_list(
  limit_count integer default 50
)
returns table (
  entry_id bigint,
  author_name text,
  message text,
  created_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    entry.entry_id,
    entry.author_name,
    entry.message,
    entry.created_at
  from public.community_guestbook_entries as entry
  order by entry.created_at desc, entry.entry_id desc
  limit greatest(1, least(coalesce(limit_count, 50), 100));
$$;

create or replace function public.community_guestbook_sign(
  guest_name text,
  message_text text
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  signed_in_user_id uuid := (select auth.uid());
  resolved_author_name text;
  new_entry_id bigint;
begin
  if char_length(btrim(coalesce(message_text, ''))) not between 1 and 500 then
    raise exception 'Message must be between 1 and 500 characters';
  end if;

  if signed_in_user_id is null then
    resolved_author_name := btrim(coalesce(guest_name, ''));
    if char_length(resolved_author_name) not between 1 and 60 then
      raise exception 'Name must be between 1 and 60 characters';
    end if;
  else
    select coalesce(
      nullif(btrim(profile.display_name), ''),
      nullif(split_part(account.email, '@', 1), ''),
      'Member'
    )
    into resolved_author_name
    from auth.users as account
    left join public.member_profiles as profile
      on profile.user_id = account.id
    where account.id = signed_in_user_id;

    if resolved_author_name is null then
      resolved_author_name := 'Member';
    end if;
  end if;

  insert into public.community_guestbook_entries (
    author_name,
    message,
    author_user_id
  )
  values (
    resolved_author_name,
    btrim(message_text),
    signed_in_user_id
  )
  returning entry_id into new_entry_id;

  return new_entry_id;
end;
$$;

create or replace function public.community_admin_delete_guestbook_entry(
  target_entry_id bigint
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

  delete from public.community_guestbook_entries
  where entry_id = target_entry_id;

  if not found then
    raise exception 'Guest book message not found';
  end if;
end;
$$;

revoke all on function public.community_guestbook_list(integer)
  from public, anon, authenticated;
revoke all on function public.community_guestbook_sign(text, text)
  from public, anon, authenticated;
revoke all on function public.community_admin_delete_guestbook_entry(bigint)
  from public, anon, authenticated;

grant execute on function public.community_guestbook_list(integer)
  to anon, authenticated;
grant execute on function public.community_guestbook_sign(text, text)
  to anon, authenticated;
grant execute on function public.community_admin_delete_guestbook_entry(bigint)
  to authenticated;
