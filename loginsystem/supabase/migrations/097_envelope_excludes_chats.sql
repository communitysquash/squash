-- Envelope badge counts the message centre only (migration 097).
--
-- community_my_unread_count (envelope indicator) previously included
-- group-chat unread messages (086). Chat - 1:1 (092) and group - is its
-- own system: its unread signals are the friends-drawer badges (per
-- friend/chat, the drawer header, and the Friends button), not the
-- message-centre envelope. The envelope now counts only private
-- messages and system messages addressed to the member.

create or replace function public.community_my_unread_count()
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select count(*)
  from public.community_messages as message
  where message.read_at is null
    and message.kind in ('private', 'system')
    and message.recipient_deleted_at is null
    and (
      message.recipient_user_id = (select auth.uid())
      or message.recipient_player_key = (
        select public.community_resolve_player_key(profile.player_key)
        from public.member_profiles as profile
        where profile.user_id = (select auth.uid())
          and profile.player_key is not null
      )
    )
$$;

revoke all on function public.community_my_unread_count() from public, anon, authenticated;
grant execute on function public.community_my_unread_count() to authenticated;
