-- Linkable sender names in group chats (migration 100).
--
-- community_group_chat_messages gains sender_player_key (the sender's
-- player key when their profile shares competition stats, else null)
-- so the drawer can link a sender's name to their player profile,
-- matching the 1:1 chat header. No other behaviour changes.

drop function if exists public.community_group_chat_messages(uuid, integer);
create function public.community_group_chat_messages(
  target_chat_id uuid,
  limit_count integer default 100
)
returns table (
  message_id uuid,
  sender_user_id uuid,
  sender_name text,
  sender_level integer,
  sender_player_key text,
  body text,
  created_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not exists (
    select 1
    from public.community_group_chat_members as members
    where members.chat_id = target_chat_id
      and members.user_id = (select auth.uid())
  ) and not public.is_member_admin() then
    raise exception 'Chat members only can view this conversation';
  end if;

  return query
  select
    recent.message_id,
    recent.sender_user_id,
    public.community_member_name(recent.sender_user_id),
    (
      select summaries.level
      from public.member_profiles as sender_profile
      join public.player_summaries as summaries
        on summaries.player_key = public.community_resolve_player_key(sender_profile.player_key)
      where sender_profile.user_id = recent.sender_user_id
    ),
    (
      select case
        when coalesce(sender_profile.share_competition_stats, true)
          then sender_profile.player_key
        else null
      end
      from public.member_profiles as sender_profile
      where sender_profile.user_id = recent.sender_user_id
    ),
    recent.body,
    recent.created_at
  from (
    select message.*
    from public.community_messages as message
    where message.group_chat_id = target_chat_id
    order by message.created_at desc, message.message_id desc
    limit greatest(1, least(coalesce(limit_count, 100), 500))
  ) as recent
  order by recent.created_at, recent.message_id;
end;
$$;

revoke all on function public.community_group_chat_messages(uuid, integer) from public, anon, authenticated;
grant execute on function public.community_group_chat_messages(uuid, integer) to authenticated;
