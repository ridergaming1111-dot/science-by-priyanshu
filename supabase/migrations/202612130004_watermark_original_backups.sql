-- Keep an untouched copy of each original file before bulk watermark replacement.
alter table public.study_materials
  add column if not exists watermark_backup_path text;

drop policy if exists "Teachers can read their own watermark backups" on storage.objects;
create policy "Teachers can read their own watermark backups"
on storage.objects for select to authenticated
using (
  bucket_id='study-materials'
  and (storage.foldername(name))[1]=auth.uid()::text
  and (storage.foldername(name))[2]='__watermark_backups'
  and exists (select 1 from public.profiles p where p.id=auth.uid() and p.role='teacher')
);

notify pgrst, 'reload schema';
