-- The upload policy only checked the first folder, so a crafted request could nest an avatar
-- deeper, where account deletion did not look. The app uploads to <account id>/<file> only.
drop policy if exists "avatar_upload_active_own" on storage.objects;
create policy "avatar_upload_active_own" on storage.objects for insert to authenticated with check (
  bucket_id = 'avatars' and public.current_account_is_active()
  and (storage.foldername(name))[1] = auth.uid()::text and array_length(storage.foldername(name), 1) = 1
);
