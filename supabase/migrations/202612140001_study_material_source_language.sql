-- Record the language of the uploaded source file so translated copies can be generated safely.
alter table public.study_materials
  add column if not exists source_language text not null default 'unknown'
  check (source_language in ('hi','en','unknown'));

notify pgrst, 'reload schema';
