-- System message on title unlock (migration 085).
--
-- Title awards already announced themselves in the player feed and the
-- Stats overview (via stats_activity), but the awarded member got no
-- inbox message. This trigger inserts a system message whenever an
-- award gains an account owner: on award insert, and on the later
-- update that attaches an account to a previously account-less award
-- (when the player links). Awards with no account yet send nothing.

create or replace function public.community_title_award_message()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  title_name text;
begin
  if new.user_id is null then
    return new;
  end if;
  if tg_op = 'UPDATE' and old.user_id is not null then
    return new;
  end if;

  select titles.title into title_name
  from public.community_titles as titles
  where titles.title_id = new.title_id;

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
    new.user_id,
    'system',
    'Title unlocked',
    format(
      'Congratulations! You unlocked the title %s. Find it in My Account under Your titles, where you can choose it as the title shown on your profile.',
      coalesce(title_name, new.title_id)
    ),
    'my-account',
    'View your titles'
  );

  return new;
end;
$$;

drop trigger if exists community_title_award_messages
  on public.community_title_awards;
create trigger community_title_award_messages
after insert or update of user_id on public.community_title_awards
for each row execute function public.community_title_award_message();

revoke all on function public.community_title_award_message()
  from public, anon, authenticated;
