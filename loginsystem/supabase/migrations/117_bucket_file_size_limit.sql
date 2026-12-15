-- Hard 5 MB cap on the shared avatars bucket (migration 117).
--
-- Both avatar uploads and group logo uploads are already limited to
-- 5 MB in client code; this enforces the same limit server-side on
-- the community-avatars bucket so no oversized object can land in
-- storage through any path.

update storage.buckets
set file_size_limit = 5242880
where id = 'community-avatars';
