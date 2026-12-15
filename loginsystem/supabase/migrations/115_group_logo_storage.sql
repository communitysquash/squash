-- Storage access for group logos (migration 115).
--
-- Group logos live in the existing community-avatars bucket under
-- groups/<group_id>/<file>. The avatar policies only allow a user's
-- own folder, so add group-folder policies: group owners/admins (or
-- site admins) may upload/replace/delete their group's objects, and
-- any signed-in member may read them (signed URLs for display).
-- Folder segment 2 is cast to uuid only inside a CASE guard so
-- ordinary avatar paths are never cast.

drop policy if exists community_group_logo_upload on storage.objects;
create policy community_group_logo_upload
on storage.objects for insert to authenticated
with check (
  bucket_id = 'community-avatars'
  and (storage.foldername(name))[1] = 'groups'
  and case
    when (storage.foldername(name))[2] ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
      then public.community_group_role(((storage.foldername(name))[2])::uuid) in ('owner', 'admin')
         or public.is_member_admin()
    else false
  end
);

drop policy if exists community_group_logo_read on storage.objects;
create policy community_group_logo_read
on storage.objects for select to authenticated
using (
  bucket_id = 'community-avatars'
  and (storage.foldername(name))[1] = 'groups'
);

drop policy if exists community_group_logo_delete on storage.objects;
create policy community_group_logo_delete
on storage.objects for delete to authenticated
using (
  bucket_id = 'community-avatars'
  and (storage.foldername(name))[1] = 'groups'
  and case
    when (storage.foldername(name))[2] ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
      then public.community_group_role(((storage.foldername(name))[2])::uuid) in ('owner', 'admin')
         or public.is_member_admin()
    else false
  end
);
