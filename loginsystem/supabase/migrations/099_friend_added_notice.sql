-- Notify a member when someone adds them as a friend (migration 099).
--
-- A trigger on community_friends insert sends the friended member a
-- system message: "<name> added you as a friend.", linking to the
-- Friends page. Only rows with a real friend_user_id notify (adding an
-- unregistered player by player key has no account to notify). The
-- virtual admin presence (096) creates no friend rows, so it never
-- triggers this. Re-adding after a removal notifies again.

create or replace function public.community_notify_on_friend_added()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.friend_user_id is not null
     and new.friend_user_id <> new.user_id then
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
      new.friend_user_id,
      'system',
      'New friend',
      format(
        '%s added you as a friend.',
        public.community_member_name(new.user_id)
      ),
      'friends',
      'View friends'
    );
  end if;

  return new;
end;
$$;

drop trigger if exists community_notify_on_friend_added
  on public.community_friends;
create trigger community_notify_on_friend_added
after insert on public.community_friends
for each row execute function public.community_notify_on_friend_added();

revoke all on function public.community_notify_on_friend_added() from public, anon, authenticated;
