-- Edit minimum_level values here and rerun this file to update level powers.
-- The associated forum feature must also be marked live to be available.

insert into public.community_progression_rules (
  ability_id,
  minimum_level,
  description,
  is_live
)
values
  ('create_topic', 1, 'Start a forum topic', true),
  ('reply_to_topic', 1, 'Reply to a forum topic', true),
  ('add_friend', 1, 'Add a player to your friends list', true),
  ('edit_own_post', 2, 'Edit your own forum posts', true),
  ('leave_profile_shout', 3, 'Leave a message on a player profile', true),
  ('custom_profile_title', 5, 'Choose a custom community title', false),
  ('forum_signature', 8, 'Add a signature to forum posts', false),
  ('create_poll', 10, 'Add polls to forum topics', false),
  ('upload_avatar', 5, 'Upload a profile avatar for moderator approval', true),
  ('feature_topic', 15, 'Nominate a topic to be featured', false),
  ('private_messages', 20, 'Use community private messages', false)
on conflict (ability_id) do update
set minimum_level = excluded.minimum_level,
    description = excluded.description,
    is_live = excluded.is_live;
