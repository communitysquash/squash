-- Administrators bypass level thresholds for every live progression power.

create or replace function public.community_has_linked_player()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select public.is_member_admin()
    or exists (
      select 1
      from public.member_profiles as profile
      where profile.user_id = (select auth.uid())
        and profile.player_key is not null
    );
$$;

create or replace function public.community_can_use(ability text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when public.is_member_admin() then exists (
      select 1
      from public.community_progression_rules as rules
      where rules.ability_id = ability
        and rules.is_live
    )
    else public.community_has_linked_player()
      and coalesce(
        (
          select summary.level
          from public.member_profiles as profile
          left join public.player_summaries as summary
            on summary.player_key = profile.player_key
          where profile.user_id = (select auth.uid())
        ),
        1
      ) >= coalesce(
        (
          select rules.minimum_level
          from public.community_progression_rules as rules
          where rules.ability_id = ability
            and rules.is_live
        ),
        2147483647
      )
  end;
$$;

revoke all on function public.community_can_use(text)
  from public, anon, authenticated;
grant execute on function public.community_can_use(text)
  to authenticated;

create or replace function public.community_forum_access()
returns table (
  can_enter boolean,
  member_level integer,
  post_count bigint,
  can_create_topic boolean,
  can_reply boolean,
  can_edit boolean,
  is_moderator boolean,
  posting_level integer,
  reply_level integer,
  edit_level integer
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    public.community_has_linked_player(),
    coalesce(summary.level, 1),
    (
      select count(*)
      from public.community_posts as posts
      where posts.author_user_id = profile.user_id
        and not posts.is_removed
    ),
    public.community_can_use('create_topic'),
    public.community_can_use('reply_to_topic'),
    public.community_can_use('edit_own_post'),
    public.community_is_moderator(),
    coalesce(
      (
        select rules.minimum_level
        from public.community_progression_rules as rules
        where rules.ability_id = 'create_topic'
          and rules.is_live
      ),
      1
    ),
    coalesce(
      (
        select rules.minimum_level
        from public.community_progression_rules as rules
        where rules.ability_id = 'reply_to_topic'
          and rules.is_live
      ),
      1
    ),
    coalesce(
      (
        select rules.minimum_level
        from public.community_progression_rules as rules
        where rules.ability_id = 'edit_own_post'
          and rules.is_live
      ),
      2
    )
  from public.member_profiles as profile
  left join public.player_summaries as summary
    on summary.player_key = profile.player_key
  where profile.user_id = (select auth.uid());
$$;

revoke all on function public.community_has_linked_player()
  from public, anon, authenticated;
revoke all on function public.community_forum_access()
  from public, anon, authenticated;
grant execute on function public.community_forum_access()
  to authenticated;

create or replace function public.community_avatar_upload_allowed()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when public.is_member_admin() then exists (
      select 1
      from public.community_progression_rules as rule
      where rule.ability_id = 'upload_avatar'
        and rule.is_live
    )
    else exists (
      select 1
      from public.member_profiles as profile
      left join public.player_summaries as summary
        on summary.player_key = profile.player_key
      join public.community_progression_rules as rule
        on rule.ability_id = 'upload_avatar'
        and rule.is_live
      where profile.user_id = (select auth.uid())
        and profile.player_key is not null
        and coalesce(summary.level, 1) >= rule.minimum_level
    )
  end;
$$;

drop function public.community_points_summary();
create function public.community_points_summary()
returns table (
  player_linked boolean,
  member_level integer,
  total_points numeric,
  member_rank integer,
  next_level_total_points numeric,
  points_to_next_level numeric,
  competition_breakdown jsonb,
  unlocked_powers jsonb,
  is_admin boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  with account_summary as (
    select
      profile.player_key,
      profile.player_key is not null as player_linked,
      coalesce(summary.level, 1)::integer as member_level,
      coalesce(summary.total_points, 0)::numeric as total_points,
      summary.rank as member_rank,
      profile.role = 'admin' as is_admin,
      (
        coalesce(summary.level, 1)::numeric * 100
        + 10 * (coalesce(summary.level, 1) - 1) * coalesce(summary.level, 1) / 2
      )::numeric as next_level_total_points
    from public.member_profiles as profile
    left join public.player_summaries as summary
      on summary.player_key = profile.player_key
    where profile.user_id = (select auth.uid())
  )
  select
    account.player_linked,
    account.member_level,
    account.total_points,
    account.member_rank,
    account.next_level_total_points,
    case
      when account.player_linked
        then greatest(0, account.next_level_total_points - account.total_points)
      else 0
    end,
    coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'competition_id', grouped.competition_id,
          'competition', grouped.competition_name,
          'total_points', grouped.total_points,
          'seasons', grouped.seasons
        )
        order by grouped.competition_name
      )
      from (
        select
          season_totals.competition_id,
          case season_totals.competition_id
            when 'peteroberts' then 'Wednesday Handicap'
            when 'sltc' then 'Squash Levels Team Challenge'
            when 'generationcup' then 'Generation Cup'
            when 'juniorclubnight' then 'Junior Handicap'
            when 'racketballclubnight' then 'Racketball Handicap'
            when 'boxleagues' then 'Box Leagues'
            else season_totals.competition_id
          end as competition_name,
          sum(season_totals.season_points) as total_points,
          jsonb_agg(
            jsonb_build_object(
              'season', season_totals.season,
              'points', season_totals.season_points
            )
            order by season_totals.season desc
          ) as seasons
        from (
          select
            stats.competition as competition_id,
            stats.season,
            sum(coalesce(stats.points, 0)) as season_points
          from public.competition_stats as stats
          where account.player_linked
            and stats.player_key = account.player_key
          group by stats.competition, stats.season
        ) as season_totals
        group by season_totals.competition_id
      ) as grouped
    ), '[]'::jsonb),
    coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'ability_id', rules.ability_id,
          'description', rules.description,
          'minimum_level', rules.minimum_level
        )
        order by rules.minimum_level, rules.ability_id
      )
      from public.community_progression_rules as rules
      where rules.is_live
        and (
          account.is_admin
          or (
            account.player_linked
            and rules.minimum_level <= account.member_level
          )
        )
    ), '[]'::jsonb),
    account.is_admin
  from account_summary as account;
$$;

revoke all on function public.community_points_summary()
  from public, anon, authenticated;
grant execute on function public.community_points_summary()
  to authenticated;
