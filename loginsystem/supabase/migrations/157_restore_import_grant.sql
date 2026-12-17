-- Restore spreadsheet import permission (migration 157).
--
-- Migration 139 revoked execute on
-- admin_import_community_points from authenticated without
-- re-granting it (every other function in 139 was re-granted),
-- so the Admin spreadsheet update fails with 42501 permission
-- denied. The function itself requires site admin
-- (is_member_admin check first), so granting execute to
-- authenticated -- as in 131 and earlier -- is safe.

grant execute on function public.admin_import_community_points(jsonb, jsonb)
  to authenticated;
