-- Pin messages to the top of the inbox (migration 102).
--
-- Recipients can pin a message-centre message (private or system) to
-- their own inbox: recipient_pinned_at marks their copy, pinned
-- messages sort first (most recently pinned first), and the sender's
-- copy is unaffected. community_list_my_messages gains pinned_at.

alter table public.community_messages
  add column if not exists recipient_pinned_at timestamptz;

create or replace function public.community_set_message_pinned(
  target_message_id uuid,
  pinned boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  viewer_player_key text := (
    select public.community_resolve_player_key(profile.player_key)
    from public.member_profiles as profile
    where profile.user_id = (select auth.uid())
      and profile.player_key is not null
  );
begin
  update public.community_messages as message
  set recipient_pinned_at = case when pinned then now() else null end
  where message.message_id = target_message_id
    and message.kind in ('private', 'system')
    and message.recipient_deleted_at is null
    and (
      message.recipient_user_id = (select auth.uid())
      or (
        viewer_player_key is not null
        and message.recipient_player_key is not null
        and public.community_resolve_player_key(message.recipient_player_key) = viewer_player_key
      )
    );

  if not found then
    raise exception 'Message not found';
  end if;
end;
$$;

drop function if exists public.community_list_my_messages(integer);
create function public.community_list_my_messages(
  limit_count integer default 20
)
returns table (
  message_id uuid,
  sender_user_id uuid,
  sender_name text,
  kind text,
  subject text,
  body text,
  link_page text,
  link_label text,
  group_id uuid,
  created_at timestamptz,
  read_at timestamptz,
  pinned_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  viewer_player_key text := (
    select public.community_resolve_player_key(profile.player_key)
    from public.member_profiles as profile
    where profile.user_id = (select auth.uid())
      and profile.player_key is not null
  );
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required to view messages';
  end if;

  return query
  select
    message.message_id,
    message.sender_user_id,
    case
      when message.sender_user_id is null then 'System'
      else public.community_member_name(message.sender_user_id)
    end,
    message.kind,
    message.subject,
    message.body,
    message.link_page,
    message.link_label,
    message.group_id,
    message.created_at,
    message.read_at,
    message.recipient_pinned_at
  from public.community_messages as message
  where message.kind in ('private', 'system')
    and message.recipient_deleted_at is null
    and (
      message.recipient_user_id = (select auth.uid())
      or (
        viewer_player_key is not null
        and message.recipient_player_key is not null
        and public.community_resolve_player_key(message.recipient_player_key) = viewer_player_key
      )
    )
  order by message.recipient_pinned_at desc nulls last,
           message.created_at desc,
           message.message_id desc
  limit greatest(1, least(coalesce(limit_count, 20), 100));
end;
$$;

revoke all on function public.community_set_message_pinned(uuid, boolean) from public, anon, authenticated;
revoke all on function public.community_list_my_messages(integer) from public, anon, authenticated;

grant execute on function public.community_set_message_pinned(uuid, boolean) to authenticated;
grant execute on function public.community_list_my_messages(integer) to authenticated;
