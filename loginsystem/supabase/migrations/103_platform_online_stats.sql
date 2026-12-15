-- Platform stats bar: registered users, online now, peak today (103).
--
-- community_heartbeat (075) also maintains today's simultaneous-online
-- peak (Europe/London day) in community_online_peaks, sampled on each
-- heartbeat. community_platform_stats returns the three headline
-- numbers for the members-area stats bar;
-- community_list_online_members returns who's online for the popover
-- (admins first, then alphabetical; profile links only when the member
-- shares their stats).

create table if not exists public.community_online_peaks (
  day date primary key,
  peak_online integer not null default 0,
  updated_at timestamptz not null default now()
);

alter table public.community_online_peaks enable row level security;
revoke all on public.community_online_peaks from public, anon, authenticated;

create or replace function public.community_heartbeat()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  linked_player_key text;
  today date := (now() at time zone 'Europe/London')::date;
begin
  select public.community_resolve_player_key(profile.player_key)
  into linked_player_key
  from public.member_profiles as profile
  where profile.user_id = (select auth.uid())
    and profile.player_key is not null;

  if linked_player_key is null then
    return;
  end if;

  insert into public.community_presence (user_id, player_key, last_seen_at)
  values ((select auth.uid()), linked_player_key, now())
  on conflict (user_id) do update
  set
    player_key = excluded.player_key,
    last_seen_at = now();

  insert into public.community_online_peaks (day, peak_online)
  values (
    today,
    (
      select count(*)
      from public.community_presence as presence
      where presence.last_seen_at >= now() - interval '15 minutes'
    )
  )
  on conflict (day) do update
  set
    peak_online = greatest(
      public.community_online_peaks.peak_online,
      excluded.peak_online
    ),
    updated_at = now();
end;
$$;

create or replace function public.community_platform_stats()
returns table (
  registered_count bigint,
  online_count bigint,
  peak_today integer
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  today date := (now() at time zone 'Europe/London')::date;
  current_online bigint;
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required';
  end if;

  select count(*)
  into current_online
  from public.community_presence as presence
  where presence.last_seen_at >= now() - interval '15 minutes';

  return query
  select
    (select count(*) from public.member_profiles),
    current_online,
    coalesce(
      (
        select peaks.peak_online
        from public.community_online_peaks as peaks
        where peaks.day = today
      ),
      current_online::integer
    );
end;
$$;

create or replace function public.community_list_online_members()
returns table (
  user_id uuid,
  display_name text,
  player_key text,
  is_admin boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    profile.user_id,
    public.community_member_name(profile.user_id),
    case
      when coalesce(profile.share_competition_stats, true)
        then public.community_resolve_player_key(profile.player_key)
      else null
    end,
    profile.role = 'admin'
  from public.community_presence as presence
  join public.member_profiles as profile
    on profile.user_id = presence.user_id
  where presence.last_seen_at >= now() - interval '15 minutes'
  order by profile.role = 'admin' desc,
           lower(public.community_member_name(profile.user_id));
$$;

revoke all on function public.community_heartbeat() from public, anon, authenticated;
revoke all on function public.community_platform_stats() from public, anon, authenticated;
revoke all on function public.community_list_online_members() from public, anon, authenticated;

grant execute on function public.community_heartbeat() to authenticated;
grant execute on function public.community_platform_stats() to authenticated;
grant execute on function public.community_list_online_members() to authenticated;
