-- Class-wise study material library
create table if not exists public.study_materials (
  id uuid primary key default gen_random_uuid(),
  title text not null check (char_length(title) between 1 and 120),
  description text,
  class_name text not null check (class_name in ('Class 9','Class 10')),
  category text not null check (category in ('Notes','Important Questions','Model Papers','Previous Year Questions')),
  chapter text,
  file_path text not null unique,
  file_name text not null,
  file_size bigint not null default 0,
  created_by uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);
alter table public.study_materials enable row level security;
drop policy if exists "Students and teachers can read class study materials" on public.study_materials;
create policy "Students and teachers can read class study materials" on public.study_materials for select to authenticated using (
 exists (select 1 from public.profiles p where p.id=auth.uid() and (p.role='teacher' or (p.role='student' and p.class_name=study_materials.class_name)))
);
drop policy if exists "Teachers can upload study material metadata" on public.study_materials;
create policy "Teachers can upload study material metadata" on public.study_materials for insert to authenticated with check (
 created_by=auth.uid() and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='teacher')
);
drop policy if exists "Teachers can delete their own study material metadata" on public.study_materials;
create policy "Teachers can delete their own study material metadata" on public.study_materials for delete to authenticated using (
 created_by=auth.uid() and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='teacher')
);
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('study-materials','study-materials',false,26214400,array['application/pdf','application/msword','application/vnd.openxmlformats-officedocument.wordprocessingml.document','application/vnd.ms-powerpoint','application/vnd.openxmlformats-officedocument.presentationml.presentation','text/plain','image/jpeg','image/png'])
on conflict(id) do update set public=false,file_size_limit=26214400,allowed_mime_types=excluded.allowed_mime_types;
drop policy if exists "Teachers can upload study material files" on storage.objects;
create policy "Teachers can upload study material files" on storage.objects for insert to authenticated with check (
 bucket_id='study-materials' and (storage.foldername(name))[1]=auth.uid()::text
 and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='teacher')
);
drop policy if exists "Users can read permitted study material files" on storage.objects;
create policy "Users can read permitted study material files" on storage.objects for select to authenticated using (
 bucket_id='study-materials' and exists (
  select 1 from public.study_materials sm join public.profiles p on p.id=auth.uid()
  where sm.file_path=storage.objects.name and (p.role='teacher' or (p.role='student' and p.class_name=sm.class_name))
 )
);
drop policy if exists "Teachers can delete their own study material files" on storage.objects;
create policy "Teachers can delete their own study material files" on storage.objects for delete to authenticated using (
 bucket_id='study-materials' and (storage.foldername(name))[1]=auth.uid()::text
 and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='teacher')
);
notify pgrst,'reload schema';
