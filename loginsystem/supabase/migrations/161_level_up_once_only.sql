-- Level-up announcements happen once (migration 161).
--
-- Follow-up to 160: the player feed's level banner is derived
-- from stats_activity previous/new level fields, not only from
-- progress messages, so duplicate level-up activities (points
-- drop, then regain the same level) still displayed twice.
-- This nullifies the level rise on later duplicate activities
-- (points history is untouched) and adds a BEFORE INSERT
-- trigger on stats_activity applying the same rule to future
-- rows: a level already announced for a player is never
-- announced again. Title unlocks are guarded at the messages
-- table by 160.

with ranked as (
  select
    activity.activity_id,
    coalesce(
      activity.previous_level,
      case when activity.activity_type = 'level_up'
        then activity.previous_value
      end
    ) as prior_level,
    row_number() over (
      partition by
        public.community_resolve_player_key(activity.player_key),
        coalesce(
          activity.new_level,
          case when activity.activity_type = 'level_up'
            then activity.new_value
          end
        )
      order by activity.activity_id
    ) as announcement_number
  from public.stats_activity as activity
  where coalesce(
          activity.new_level,
          case when activity.activity_type = 'level_up'
            then activity.new_value
          end
        ) is not null
    and coalesce(
          activity.previous_level,
          case when activity.activity_type = 'level_up'
            then activity.previous_value
          end
        ) < coalesce(
          activity.new_level,
          case when activity.activity_type = 'level_up'
            then activity.new_value
          end
        )
)
update public.stats_activity as activity
set
  new_level = ranked.prior_level,
  new_value = case
    when activity.activity_type = 'level_up' then ranked.prior_level
    else activity.new_value
  end
from ranked
where ranked.announcement_number > 1
  and activity.activity_id = ranked.activity_id;

create function public.community_stats_activity_level_once_only()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  announced_level integer := coalesce(
    new.new_level,
    case when new.activity_type = 'level_up' then new.new_value end
  );
  prior_level integer := coalesce(
    new.previous_level,
    case when new.activity_type = 'level_up' then new.previous_value end
  );
begin
  if announced_level is not null
     and prior_level is not null
     and announced_level > prior_level
     and exists (
       select 1
       from public.stats_activity as existing
       where public.community_resolve_player_key(existing.player_key) =
               public.community_resolve_player_key(new.player_key)
         and coalesce(
               existing.new_level,
               case when existing.activity_type = 'level_up'
                 then existing.new_value
               end
             ) = announced_level
         and coalesce(
               existing.previous_level,
               case when existing.activity_type = 'level_up'
                 then existing.previous_value
               end
             ) < announced_level
     ) then
    new.new_level := prior_level;
    if new.activity_type = 'level_up' then
      new.new_value := prior_level;
    end if;
  end if;

  return new;
end;
$$;

drop trigger if exists community_stats_activity_level_once_only
  on public.stats_activity;

create trigger community_stats_activity_level_once_only
  before insert on public.stats_activity
  for each row
  execute function public.community_stats_activity_level_once_only();

revoke all on function public.community_stats_activity_level_once_only()
  from public, anon, authenticated;
