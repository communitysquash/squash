-- Welcome message link button (migration 082).
--
-- The welcome message gains an optional in-site link (stored on
-- community_welcome_message and copied onto each welcome message), by
-- default "Go to My Account" -> my-account, so new members land on the
-- page where linking/parent setup happens. Clearing the link columns
-- removes the button.

alter table public.community_welcome_message
  add column if not exists link_page text,
  add column if not exists link_label text;

update public.community_welcome_message
set
  link_page = 'my-account',
  link_label = 'Go to My Account'
where singleton = true
  and link_page is null;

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
      body,
      link_page,
      link_label
    ) values (
      null,
      new.id,
      'system',
      coalesce(nullif(btrim(welcome_record.subject), ''), 'Welcome to The Squash Community'),
      welcome_record.body,
      welcome_record.link_page,
      welcome_record.link_label
    );
  end if;

  return new;
end;
$$;

revoke all on function public.create_member_profile()
  from public, anon, authenticated;
