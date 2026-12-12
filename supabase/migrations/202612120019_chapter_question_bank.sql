-- Chapter-wise Question Bank for Bihar Board Classes 9 and 10.
-- Teachers manage their own questions; students receive questions without answer keys.

create table if not exists public.question_bank (
  id uuid primary key default gen_random_uuid(),
  class_name text not null check (class_name in ('Class 9','Class 10')),
  subject text not null check (subject in ('Science','Mathematics','Social Science','Hindi','English')),
  chapter text not null check (char_length(trim(chapter)) between 1 and 160),
  prompt text not null check (char_length(trim(prompt)) between 1 and 2000),
  options jsonb not null check (
    jsonb_typeof(options) = 'array'
    and jsonb_array_length(options) = 4
    and length(trim(coalesce(options->>0,''))) > 0
    and length(trim(coalesce(options->>1,''))) > 0
    and length(trim(coalesce(options->>2,''))) > 0
    and length(trim(coalesce(options->>3,''))) > 0
  ),
  correct_index integer not null check (correct_index between 0 and 3),
  explanation text,
  difficulty text not null default 'Medium' check (difficulty in ('Easy','Medium','Hard')),
  is_published boolean not null default true,
  created_by uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now()
);

create index if not exists question_bank_class_subject_chapter_idx
  on public.question_bank(class_name, subject, chapter, is_published, created_at desc);
create index if not exists question_bank_teacher_idx
  on public.question_bank(created_by, created_at desc);

alter table public.question_bank enable row level security;

drop policy if exists "Teachers manage their own question bank" on public.question_bank;
create policy "Teachers manage their own question bank"
on public.question_bank for all to authenticated
using (
  created_by = auth.uid()
  and exists (select 1 from public.profiles p where p.id = auth.uid() and p.role = 'teacher')
)
with check (
  created_by = auth.uid()
  and exists (select 1 from public.profiles p where p.id = auth.uid() and p.role = 'teacher')
);

-- Students cannot directly select this table because it contains correct answers.
revoke all on public.question_bank from anon, authenticated;
grant select, insert, update, delete on public.question_bank to authenticated;

create or replace function public.get_question_bank_questions(
  p_class_name text,
  p_subject text,
  p_chapter text default null
)
returns table (
  id uuid,
  chapter text,
  prompt text,
  options jsonb,
  difficulty text
)
language plpgsql
stable
security definer
set search_path = public
set row_security = off
as $function$
declare
  v_class text;
  v_role text;
begin
  select p.class_name, p.role into v_class, v_role
  from public.profiles p where p.id = auth.uid();

  if v_role <> 'student' or v_class is distinct from p_class_name then
    raise exception 'You can access question practice only for your own class.';
  end if;
  if p_subject not in ('Science','Mathematics','Social Science','Hindi','English') then
    raise exception 'Invalid subject.';
  end if;

  return query
  select q.id, q.chapter, q.prompt, q.options, q.difficulty
  from public.question_bank q
  where q.class_name = p_class_name
    and q.subject = p_subject
    and q.is_published = true
    and (p_chapter is null or q.chapter = p_chapter)
  order by q.created_at, q.id;
end;
$function$;

create or replace function public.check_question_bank_answer(
  p_question_id uuid,
  p_selected_index integer
)
returns table (
  is_correct boolean,
  correct_index integer,
  explanation text
)
language plpgsql
security definer
set search_path = public
set row_security = off
as $function$
declare
  v_class text;
  v_role text;
begin
  if p_selected_index is null or p_selected_index not between 0 and 3 then
    raise exception 'Please select one of the four options.';
  end if;

  select p.class_name, p.role into v_class, v_role
  from public.profiles p where p.id = auth.uid();

  if v_role <> 'student' then
    raise exception 'Only students can submit practice answers.';
  end if;

  return query
  select (q.correct_index = p_selected_index), q.correct_index, q.explanation
  from public.question_bank q
  where q.id = p_question_id
    and q.class_name = v_class
    and q.is_published = true;

  if not found then
    raise exception 'This practice question is not available for your class.';
  end if;
end;
$function$;

revoke all on function public.get_question_bank_questions(text,text,text) from public;
revoke all on function public.check_question_bank_answer(uuid,integer) from public;
grant execute on function public.get_question_bank_questions(text,text,text) to authenticated;
grant execute on function public.check_question_bank_answer(uuid,integer) to authenticated;

notify pgrst, 'reload schema';
