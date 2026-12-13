-- Safe bulk watermarking support for existing study materials.
-- Existing records are marked pending; new PDF/image uploads are marked done by the app.
alter table public.study_materials
  add column if not exists watermark_status text not null default 'pending'
  check (watermark_status in ('pending','processing','done','failed','not_supported'));

drop policy if exists "Teachers can update their own study material metadata" on public.study_materials;
create policy "Teachers can update their own study material metadata"
on public.study_materials for update to authenticated
using (
  created_by = auth.uid()
  and exists (select 1 from public.profiles p where p.id=auth.uid() and p.role='teacher')
)
with check (
  created_by = auth.uid()
  and exists (select 1 from public.profiles p where p.id=auth.uid() and p.role='teacher')
);

drop policy if exists "Teachers can replace their own study material files" on storage.objects;
create policy "Teachers can replace their own study material files"
on storage.objects for update to authenticated
using (
  bucket_id='study-materials'
  and (storage.foldername(name))[1]=auth.uid()::text
  and exists (select 1 from public.profiles p where p.id=auth.uid() and p.role='teacher')
)
with check (
  bucket_id='study-materials'
  and (storage.foldername(name))[1]=auth.uid()::text
  and exists (select 1 from public.profiles p where p.id=auth.uid() and p.role='teacher')
);

notify pgrst, 'reload schema';
