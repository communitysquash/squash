-- Sweep stray drawer messages into chat (migration 093).
--
-- After 092 separated chat from private messages, a browser still
-- running the old cached drawer code sent a few drawer messages through
-- the old private-message path (kind 'private' with the drawer's fixed
-- subject 'Message'). Those rows are invisible to the chat-only
-- conversation functions, so they looked lost. Convert any remaining
-- such rows to kind 'chat'. Rows converted in 092 are already 'chat'
-- and unaffected, so this is a safe one-off sweep; run it once.

update public.community_messages
set kind = 'chat'
where kind = 'private'
  and subject = 'Message';
