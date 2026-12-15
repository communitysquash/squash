-- Notify admins when a new account registers (migration 098).
--
-- A trigger on member_profiles insert sends a system message to every
-- site admin (other than the new account itself):
-- "New member registered - <name> just registered an account...",
-- linking to the Admin page. The envelope badge counts system
-- messages, so admins see the flashing envelope on each sign-up.
-- Existing accounts are not re-notified.

create or replace function public.community_notify_admins_on_registration()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.community_messages (
    sender_user_id,
    recipient_user_id,
    kind,
    subject,
    body,
    link_page,
    link_label
  )
  select
    null,
    admin_profile.user_id,
    'system',
    'New member registered',
    format(
      '%s just registered an account on The Squash Community.',
      public.community_member_name(new.user_id)
    ),
    'admin',
    'Open Admin'
  from public.member_profiles as admin_profile
  where admin_profile.role = 'admin'
    and admin_profile.user_id <> new.user_id;

  return new;
end;
$$;

drop trigger if exists community_notify_admins_on_registration
  on public.member_profiles;
create trigger community_notify_admins_on_registration
after insert on public.member_profiles
for each row execute function public.community_notify_admins_on_registration();

revoke all on function public.community_notify_admins_on_registration() from public, anon, authenticated;
