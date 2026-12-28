-- Allow each authenticated Telegram guest to upload and replace only their own avatar.
-- The bucket remains private; no public read access is granted.
drop policy if exists tg_avatar_self_insert on storage.objects;
create policy tg_avatar_self_insert on storage.objects
for insert to authenticated
with check (
  bucket_id = 'tg-guest-avatars'
  and (storage.foldername(name))[1] = (select auth.uid())::text
);

drop policy if exists tg_avatar_self_update on storage.objects;
create policy tg_avatar_self_update on storage.objects
for update to authenticated
using (
  bucket_id = 'tg-guest-avatars'
  and (storage.foldername(name))[1] = (select auth.uid())::text
)
with check (
  bucket_id = 'tg-guest-avatars'
  and (storage.foldername(name))[1] = (select auth.uid())::text
);
