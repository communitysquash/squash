-- Welcome system message for new accounts (migration 080).
--
-- create_member_profile now also inserts the standard welcome message
-- (system sender, link-free) into the new account's inbox at sign-up
-- time, for every account kind. It waits unread until the member first
-- signs in after verifying their email; no player linking is required
-- to read it (the inbox is account-scoped).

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
  );

  return new;
end;
$$;

revoke all on function public.create_member_profile()
  from public, anon, authenticated;
