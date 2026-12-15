-- Storage bucket behind the admin panel's Blog "Upload image" button.
-- Public bucket (the storefront renders the images with a plain <img>);
-- only authenticated admins (is_admin()) may write to it. Safe to re-run.
-- Run once in the Supabase SQL Editor, same convention as the other
-- scripts/*.sql files.

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'blog-images',
  'blog-images',
  true,
  5242880, -- 5 MB
  array['image/jpeg', 'image/png', 'image/webp', 'image/gif', 'image/avif']
)
on conflict (id) do update
  set public = excluded.public,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

-- Public buckets serve objects by URL without any select policy, so no
-- public policy is needed here. Writes are restricted to admins.
drop policy if exists "blog-images admin insert" on storage.objects;
create policy "blog-images admin insert" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'blog-images' and is_admin());

drop policy if exists "blog-images admin update" on storage.objects;
create policy "blog-images admin update" on storage.objects
  for update to authenticated
  using (bucket_id = 'blog-images' and is_admin())
  with check (bucket_id = 'blog-images' and is_admin());

drop policy if exists "blog-images admin delete" on storage.objects;
create policy "blog-images admin delete" on storage.objects
  for delete to authenticated
  using (bucket_id = 'blog-images' and is_admin());
