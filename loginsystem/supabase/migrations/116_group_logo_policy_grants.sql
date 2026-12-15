-- Execute grants for storage policy helpers (migration 116).
--
-- The group logo storage policies (115) call
-- community_group_role() and is_member_admin() in their expressions;
-- storage policies evaluate as the requesting user, who needs
-- EXECUTE on both. Without this, logo uploads fail with
-- "permission denied for function community_group_role".

grant execute on function public.community_group_role(uuid) to authenticated;
grant execute on function public.is_member_admin() to authenticated;
