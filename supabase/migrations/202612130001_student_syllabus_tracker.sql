-- Student syllabus tracker: first phase covers Science for Classes 9 and 10.
create table if not exists public.student_chapter_progress (
  id uuid primary key default gen_random_uuid(),
  student_id uuid not null references public.profiles(id) on delete cascade,
  class_name text not null check (class_name in ('Class 9','Class 10')),
  subject text not null default 'Science' check (subject = 'Science'),
  chapter text not null check (char_length(trim(chapter)) between 1 and 160),
  completed_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  unique (student_id, class_name, subject, chapter)
);

create index if not exists student_chapter_progress_student_idx
  on public.student_chapter_progress(student_id, class_name, subject);

alter table public.student_chapter_progress enable row level security;

drop policy if exists "Students manage their own syllabus progress" on public.student_chapter_progress;
create policy "Students manage their own syllabus progress"
on public.student_chapter_progress
for all to authenticated
using (
  student_id = auth.uid()
  and exists (
    select 1 from public.profiles p
    where p.id = auth.uid()
      and p.role = 'student'
      and p.class_name = class_name
  )
)
with check (
  student_id = auth.uid()
  and exists (
    select 1 from public.profiles p
    where p.id = auth.uid()
      and p.role = 'student'
      and p.class_name = class_name
  )
);

grant select, insert, delete on public.student_chapter_progress to authenticated;
notify pgrst, 'reload schema';
