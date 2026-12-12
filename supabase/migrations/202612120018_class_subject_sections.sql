-- Add subject-wise organization for Bihar Board Class 9 and Class 10.
alter table public.tests
  add column if not exists subject text not null default 'Science';

alter table public.study_materials
  add column if not exists subject text not null default 'Science';

alter table public.tests
  drop constraint if exists tests_subject_check;
alter table public.tests
  add constraint tests_subject_check
  check (subject in ('Science','Mathematics','Social Science','Hindi','English'));

alter table public.study_materials
  drop constraint if exists study_materials_subject_check;
alter table public.study_materials
  add constraint study_materials_subject_check
  check (subject in ('Science','Mathematics','Social Science','Hindi','English'));

create index if not exists tests_class_subject_idx
  on public.tests(class_name, subject, status);

create index if not exists study_materials_class_subject_idx
  on public.study_materials(class_name, subject, created_at desc);

notify pgrst, 'reload schema';
