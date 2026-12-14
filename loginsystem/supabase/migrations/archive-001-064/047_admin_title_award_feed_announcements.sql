-- Attach title details to activity created by the manual admin award RPC.
-- This only enriches feed metadata; it does not change awards or point totals.

update public.stats_activity as activity
set changed_competitions = (
  select coalesce(
    jsonb_agg(
      case
        when event.value ->> 'competition' = 'titles'
          and event.value ->> 'title_id' is null
          and award.award_id is not null
          then event.value || jsonb_build_object(
            'award_id', award.award_id,
            'title_id', award.title_id,
            'title', catalog.title,
            'rank', catalog.rank,
            'points_gained', award.awarded_points
          )
        else event.value
      end
      order by event.ordinality
    ),
    '[]'::jsonb
  )
  from jsonb_array_elements(
    coalesce(activity.changed_competitions, '[]'::jsonb)
  ) with ordinality as event(value, ordinality)
  left join lateral (
    select
      title_award.award_id,
      title_award.title_id,
      title_award.awarded_points
    from public.community_title_awards as title_award
    where title_award.awarded_by is not null
      and title_award.created_at = activity.created_at
      and public.community_resolve_player_key(title_award.player_key)
        = public.community_resolve_player_key(activity.player_key)
    order by title_award.award_id desc
    limit 1
  ) as award
    on event.value ->> 'competition' = 'titles'
    and event.value ->> 'title_id' is null
  left join public.community_titles as catalog
    on catalog.title_id = award.title_id
)
where jsonb_typeof(activity.changed_competitions) = 'array'
  and exists (
    select 1
    from jsonb_array_elements(activity.changed_competitions) as event(value)
    where event.value ->> 'competition' = 'titles'
      and event.value ->> 'title_id' is null
      and exists (
        select 1
        from public.community_title_awards as title_award
        where title_award.awarded_by is not null
          and title_award.created_at = activity.created_at
          and public.community_resolve_player_key(title_award.player_key)
            = public.community_resolve_player_key(activity.player_key)
      )
  );

alter function public.admin_award_community_title(text, text, text)
  rename to admin_award_community_title_before_feed_announcement;
revoke all on function public.admin_award_community_title_before_feed_announcement(text, text, text)
  from public, anon, authenticated;

create function public.admin_award_community_title(
  target_player_key text,
  target_title_id text,
  award_reason text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  previous_activity_id bigint;
  canonical_player_key text;
  awarded_id bigint;
  awarded_player_key text;
  awarded_points numeric;
  title_name text;
  title_rank integer;
  updated_activity_count integer;
  title_event jsonb;
begin
  select coalesce(max(activity.activity_id), 0)
  into previous_activity_id
  from public.stats_activity as activity;

  perform public.admin_award_community_title_before_feed_announcement(
    target_player_key,
    target_title_id,
    award_reason
  );

  canonical_player_key :=
    public.community_resolve_player_key(target_player_key);
  select
    award.award_id,
    award.player_key,
    award.awarded_points,
    catalog.title,
    catalog.rank
  into
    awarded_id,
    awarded_player_key,
    awarded_points,
    title_name,
    title_rank
  from public.community_title_awards as award
  join public.community_titles as catalog
    on catalog.title_id = award.title_id
  where award.title_id = target_title_id
    and public.community_resolve_player_key(award.player_key)
      = canonical_player_key
  order by award.created_at desc, award.award_id desc
  limit 1;

  if not found then
    raise exception 'The title award was saved, but its feed details could not be loaded';
  end if;

  title_event := jsonb_build_object(
    'competition', 'titles',
    'award_id', awarded_id,
    'title_id', target_title_id,
    'title', title_name,
    'rank', title_rank,
    'points_gained', awarded_points
  );

  update public.stats_activity as activity
  set changed_competitions = (
    select coalesce(
      jsonb_agg(
        case
          when event.value ->> 'competition' = 'titles'
            and event.value ->> 'title_id' is null
            then event.value || title_event
          else event.value
        end
        order by event.ordinality
      ),
      '[]'::jsonb
    )
    from jsonb_array_elements(
      coalesce(activity.changed_competitions, '[]'::jsonb)
    ) with ordinality as event(value, ordinality)
  )
  where activity.activity_id > previous_activity_id
    and activity.player_key = awarded_player_key
    and jsonb_typeof(activity.changed_competitions) = 'array'
    and exists (
      select 1
      from jsonb_array_elements(activity.changed_competitions) as event(value)
      where event.value ->> 'competition' = 'titles'
        and event.value ->> 'title_id' is null
    );
  get diagnostics updated_activity_count = row_count;

  if updated_activity_count = 0 then
    insert into public.stats_activity (
      player_key,
      activity_type,
      previous_value,
      new_value,
      points_gained,
      changed_competitions
    )
    values (
      awarded_player_key,
      'stats_update',
      0,
      1,
      awarded_points,
      jsonb_build_array(title_event)
    );
  end if;
end;
$$;

revoke all on function public.admin_award_community_title(text, text, text)
  from public, anon, authenticated;
grant execute on function public.admin_award_community_title(text, text, text)
  to authenticated;
