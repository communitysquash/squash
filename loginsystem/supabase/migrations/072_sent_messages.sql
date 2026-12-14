-- Sent messages for the Messages page (migration 072). See docs/groups.md.

create or replace function public.community_list_my_sent_messages(
  limit_count integer default 20
)
returns table (
  message_id uuid,
  recipient_user_id uuid,
  recipient_name text,
  subject text,
  body text,
  created_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in is required to view sent messages';
  end if;

  return query
  select
    message.message_id,
    message.recipient_user_id,
    public.community_member_name(message.recipient_user_id),
    message.subject,
    message.body,
    message.created_at
  from public.community_messages as message
  where message.sender_user_id = (select auth.uid())
    and message.kind = 'private'
  order by message.created_at desc, message.message_id desc
  limit greatest(1, least(coalesce(limit_count, 20), 100));
end;
$$;

revoke all on function public.community_list_my_sent_messages(integer)
  from public, anon, authenticated;
grant execute on function public.community_list_my_sent_messages(integer)
  to authenticated;
