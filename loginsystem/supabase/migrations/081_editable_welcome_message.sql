-- Editable welcome message (migration 081). See docs/groups.md.
--
-- The welcome text sent to new accounts now lives in
-- community_welcome_message (one row) instead of being hardcoded in the
-- sign-up trigger. Admins edit it from the Admin panel; a blank body
-- disables the welcome message entirely. Also adds deleting your own
-- messages from the Messages page.

create table public.community_welcome_message (
  singleton boolean primary key default true check (singleton),
  subject text not null default 'Welcome to The Squash Community',
  body text not null default '',
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users (id) on delete set null
);

alter table public.community_welcome_message enable row level security;
revoke all on public.community_welcome_message from public, anon, authenticated;

insert into public.community_welcome_message (singleton, subject, body)
values (
  true,
  'Welcome to The Squash Community',
  $welcome$Welcome aboard — you're now part of the community.

We're building one home for everyone who makes squash happen: the players, parents, coaches, organisers and helpers who show up season after season. This site is where that community keeps its shared history and plans what comes next.

And this website itself is part of that effort — it's being built by the community, for the community, brick by brick. Every result recorded, every team gathered, every junior brought along, every question answered in the forum adds another brick. However much or however little you can give, you're helping build something that's bigger than any one of us — a place that belongs to all of us, and grows stronger with every member of our community.

How it works:
- Results and rankings from our competitions and team matches live here, with points, levels and titles that recognise your contribution — on the court and off it. Every point you earn is tracked on your profile.
- Clubs and groups bring people together: teams for Squash Levels Team Challenge nights, training groups, and social squash all have a home here, each with their own members, forum tab and events.
- Conversations happen in the Community forum, in group forums, in messages (look for the envelope at the top — private messaging unlocks at level 6), and on player profiles.
- Juniors are part of the community too, with parent/guardian oversight built in: linked parents control which features a junior account can use.

A quick word on safety: treat other members as you'd like to be treated, and never share your password — administrators will never ask for it.

Have a look around, say hello in the forum, and if anything is unclear, message an administrator — we're glad you're here.

See you on court.$welcome$
)
on conflict (singleton) do nothing;

create or replace function public.create_member_profile()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  member_name text;
  sharing_choice boolean;
  chosen_kind text;
  synthetic_key text;
  welcome_record record;
begin
  member_name := nullif(trim(new.raw_user_meta_data ->> 'display_name'), '');
  if member_name is null then
    member_name := coalesce(split_part(new.email, '@', 1), 'Member');
  end if;

  sharing_choice :=
    coalesce(new.raw_user_meta_data ->> 'share_competition_stats', 'true') = 'true';

  chosen_kind := lower(coalesce(new.raw_user_meta_data ->> 'account_kind', 'player'));
  if chosen_kind not in ('player', 'parent', 'helper') then
    chosen_kind := 'player';
  end if;

  synthetic_key := case
    when chosen_kind <> 'player' then 'member-' || new.id::text
  end;

  insert into public.member_profiles (
    user_id,
    display_name,
    share_competition_stats,
    sharing_consent_at,
    account_kind,
    player_key
  )
  values (
    new.id,
    member_name,
    sharing_choice,
    case when sharing_choice then now() else null end,
    chosen_kind,
    synthetic_key
  );

  if synthetic_key is not null then
    insert into public.competition_stats (
      player_key,
      player_name,
      club_id,
      competition,
      season,
      points,
      details
    ) values (
      synthetic_key,
      member_name,
      'general',
      'helper',
      'alltime',
      0,
      jsonb_build_object('source', 'signup')
    );
  end if;

  select * into welcome_record
  from public.community_welcome_message
  where singleton = true;

  if welcome_record.body is not null and btrim(welcome_record.body) <> '' then
    insert into public.community_messages (
      sender_user_id,
      recipient_user_id,
      kind,
      subject,
      body
    ) values (
      null,
      new.id,
      'system',
      coalesce(nullif(btrim(welcome_record.subject), ''), 'Welcome to The Squash Community'),
      welcome_record.body
    );
  end if;

  return new;
end;
$$;

revoke all on function public.create_member_profile()
  from public, anon, authenticated;

create or replace function public.community_get_welcome_message()
returns table (
  subject text,
  body text,
  updated_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;

  return query
  select welcome.subject, welcome.body, welcome.updated_at
  from public.community_welcome_message as welcome
  where welcome.singleton = true;
end;
$$;

create or replace function public.admin_set_welcome_message(
  welcome_subject text,
  welcome_body text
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
  if char_length(coalesce(welcome_subject, '')) > 120 then
    raise exception 'Welcome subjects must be at most 120 characters';
  end if;
  if char_length(coalesce(welcome_body, '')) > 5000 then
    raise exception 'Welcome messages must be at most 5000 characters';
  end if;

  insert into public.community_welcome_message (singleton, subject, body, updated_at, updated_by)
  values (
    true,
    coalesce(nullif(btrim(welcome_subject), ''), 'Welcome to The Squash Community'),
    coalesce(welcome_body, ''),
    now(),
    (select auth.uid())
  )
  on conflict (singleton) do update
  set
    subject = excluded.subject,
    body = excluded.body,
    updated_at = now(),
    updated_by = excluded.updated_by;
end;
$$;

create or replace function public.community_delete_my_message(
  target_message_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.community_messages as message
  where message.message_id = target_message_id
    and (
      message.recipient_user_id = (select auth.uid())
      or message.sender_user_id = (select auth.uid())
    );

  if not found then
    raise exception 'Message not found';
  end if;
end;
$$;

revoke all on function public.community_get_welcome_message() from public, anon, authenticated;
revoke all on function public.admin_set_welcome_message(text, text) from public, anon, authenticated;
revoke all on function public.community_delete_my_message(uuid) from public, anon, authenticated;

grant execute on function public.community_get_welcome_message() to authenticated;
grant execute on function public.admin_set_welcome_message(text, text) to authenticated;
grant execute on function public.community_delete_my_message(uuid) to authenticated;
