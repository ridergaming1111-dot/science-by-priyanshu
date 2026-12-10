-- Teacher examination system for Science By Priyanshu
-- Run this migration in Supabase SQL Editor after the existing profiles table exists.
-- It keeps the existing exams/questions/attempts schema intact and adds a compatible
-- teacher exam workflow used by the current React application.

alter table public.profiles add column if not exists class_name text not null default 'Class 9'
  check (class_name in ('Class 9','Class 10'));

create table if not exists public.tests (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  description text,
  class_name text not null check (class_name in ('Class 9','Class 10')),
  chapter text not null,
  duration_minutes integer not null default 30 check (duration_minutes > 0),
  positive_marks numeric(8,2) not null default 1 check (positive_marks >= 0),
  negative_marks numeric(8,2) not null default 0 check (negative_marks >= 0),
  access_code text unique,
  teacher_id uuid not null references public.profiles(id) on delete cascade,
  status text not null default 'draft' check (status in ('draft','published','archived')),
  created_at timestamptz not null default now()
);

create table if not exists public.test_questions (
  id uuid primary key default gen_random_uuid(),
  test_id uuid not null references public.tests(id) on delete cascade,
  prompt text not null,
  options jsonb not null check (jsonb_typeof(options) = 'array' and jsonb_array_length(options) = 4),
  correct_index integer not null check (correct_index between 0 and 3),
  question_order integer not null default 1,
  created_at timestamptz not null default now()
);

create table if not exists public.test_attempts (
  id uuid primary key default gen_random_uuid(),
  test_id uuid not null references public.tests(id) on delete cascade,
  student_id uuid not null references public.profiles(id) on delete cascade,
  score numeric(10,2),
  total_marks numeric(10,2) not null default 0,
  status text not null default 'in_progress' check (status in ('in_progress','submitted','auto_submitted')),
  started_at timestamptz not null default now(),
  submitted_at timestamptz
);

create index if not exists tests_class_status_idx on public.tests(class_name,status);
create index if not exists test_questions_test_order_idx on public.test_questions(test_id,question_order);
create index if not exists test_attempts_student_idx on public.test_attempts(student_id,submitted_at desc);
create index if not exists test_attempts_test_idx on public.test_attempts(test_id);
-- One submission per student per examination. Remove this index only if retakes are intentionally enabled.
create unique index if not exists test_attempts_one_submission_idx on public.test_attempts(test_id,student_id);

alter table public.tests enable row level security;
alter table public.test_questions enable row level security;
alter table public.test_attempts enable row level security;

-- Teachers may see the names of students who have attempted one of their own tests.
drop policy if exists "Teachers view students who attempted own tests" on public.profiles;
create policy "Teachers view students who attempted own tests"
on public.profiles for select to authenticated
using (
  id = auth.uid()
  or exists (
    select 1 from public.test_attempts a
    join public.tests t on t.id = a.test_id
    where a.student_id = profiles.id and t.teacher_id = auth.uid()
  )
);

drop policy if exists "Students view published class tests; teachers view own" on public.tests;
create policy "Students view published class tests; teachers view own"
on public.tests for select to authenticated
using (
  (status = 'published' and class_name = (select p.class_name from public.profiles p where p.id = auth.uid()))
  or teacher_id = auth.uid()
);

drop policy if exists "Teachers create own tests" on public.tests;
create policy "Teachers create own tests"
on public.tests for insert to authenticated
with check (
  teacher_id = auth.uid()
  and exists (select 1 from public.profiles p where p.id = auth.uid() and p.role = 'teacher')
);

drop policy if exists "Teachers update own tests" on public.tests;
create policy "Teachers update own tests"
on public.tests for update to authenticated
using (teacher_id = auth.uid() and exists (select 1 from public.profiles p where p.id = auth.uid() and p.role = 'teacher'))
with check (teacher_id = auth.uid() and exists (select 1 from public.profiles p where p.id = auth.uid() and p.role = 'teacher'));

drop policy if exists "Teachers delete own tests" on public.tests;
create policy "Teachers delete own tests"
on public.tests for delete to authenticated
using (teacher_id = auth.uid() and exists (select 1 from public.profiles p where p.id = auth.uid() and p.role = 'teacher'));

drop policy if exists "Students view published test questions; teachers manage own" on public.test_questions;
drop policy if exists "Teachers view answer keys for own tests" on public.test_questions;
-- Students receive question text/options only through get_test_questions().
-- Direct table reads are teacher-only so correct_index is never exposed to students.
create policy "Teachers view answer keys for own tests"
on public.test_questions for select to authenticated
using (
  exists (
    select 1 from public.tests t
    where t.id = test_id and t.teacher_id = auth.uid()
  )
);

drop policy if exists "Teachers add questions to own tests" on public.test_questions;
create policy "Teachers add questions to own tests"
on public.test_questions for insert to authenticated
with check (
  exists (select 1 from public.tests t where t.id = test_id and t.teacher_id = auth.uid())
  and exists (select 1 from public.profiles p where p.id = auth.uid() and p.role = 'teacher')
);

drop policy if exists "Teachers update questions in own tests" on public.test_questions;
create policy "Teachers update questions in own tests"
on public.test_questions for update to authenticated
using (exists (select 1 from public.tests t where t.id = test_id and t.teacher_id = auth.uid()))
with check (exists (select 1 from public.tests t where t.id = test_id and t.teacher_id = auth.uid()));

drop policy if exists "Teachers delete questions in own tests" on public.test_questions;
create policy "Teachers delete questions in own tests"
on public.test_questions for delete to authenticated
using (exists (select 1 from public.tests t where t.id = test_id and t.teacher_id = auth.uid()));

drop policy if exists "Students view own attempts; teachers view attempts for own tests" on public.test_attempts;
create policy "Students view own attempts; teachers view attempts for own tests"
on public.test_attempts for select to authenticated
using (
  student_id = auth.uid()
  or exists (select 1 from public.tests t where t.id = test_id and t.teacher_id = auth.uid())
);

create or replace function public.get_test_questions(p_test_id uuid)
returns table(id uuid, prompt text, options jsonb, marks integer)
language sql
security definer
set search_path = public
as $$
  select q.id, q.prompt, q.options, 1
  from public.test_questions q
  join public.tests t on t.id = q.test_id
  join public.profiles p on p.id = auth.uid()
  where q.test_id = p_test_id
    and t.status = 'published'
    and p.role = 'student'
    and p.class_name = t.class_name
  order by q.question_order, q.created_at;
$$;

create or replace function public.submit_exam(
  p_test_id uuid,
  p_responses jsonb,
  p_auto boolean default false
)
returns table(id uuid, score numeric, total_marks numeric, status text)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_positive numeric(8,2);
  v_negative numeric(8,2);
  v_total numeric(10,2);
  v_score numeric(10,2);
  v_attempt uuid;
begin
  if v_uid is null then raise exception 'Please sign in first.'; end if;
  if not exists (
    select 1 from public.profiles p join public.tests t on t.class_name = p.class_name
    where p.id = v_uid and p.role = 'student' and t.id = p_test_id and t.status = 'published'
  ) then raise exception 'This examination is not available for your account.'; end if;

  select t.positive_marks, t.negative_marks
    into v_positive, v_negative
  from public.tests t where t.id = p_test_id;

  if exists (select 1 from public.test_attempts a where a.test_id = p_test_id and a.student_id = v_uid) then
    raise exception 'You have already submitted this examination.';
  end if;

  select count(*) * v_positive,
         coalesce(sum(
           case
             when (p_responses ->> q.id::text) ~ '^[0-3]$'
               and (p_responses ->> q.id::text)::integer = q.correct_index then v_positive
             when (p_responses ->> q.id::text) ~ '^[0-3]$' then -v_negative
             else 0
           end
         ),0)
    into v_total, v_score
  from public.test_questions q
  where q.test_id = p_test_id;

  insert into public.test_attempts(test_id,student_id,score,total_marks,status,submitted_at)
  values (p_test_id,v_uid,v_score,v_total,case when p_auto then 'auto_submitted' else 'submitted' end,now())
  returning test_attempts.id into v_attempt;

  return query
    select a.id,a.score,a.total_marks,a.status
    from public.test_attempts a where a.id = v_attempt;
end;
$$;

create or replace function public.get_leaderboard(p_class text default null)
returns table(student_name text,class_name text,best_score numeric)
language sql
security definer
set search_path = public
as $$
  select p.full_name, p.class_name, max(a.score)
  from public.test_attempts a
  join public.profiles p on p.id = a.student_id
  join public.tests t on t.id = a.test_id
  where a.status in ('submitted','auto_submitted')
    and (p_class is null or p.class_name = p_class)
  group by p.id,p.full_name,p.class_name
  order by max(a.score) desc, p.full_name asc
  limit 100;
$$;

revoke all on function public.get_test_questions(uuid) from public;
revoke all on function public.submit_exam(uuid,jsonb,boolean) from public;
revoke all on function public.get_leaderboard(text) from public;
grant execute on function public.get_test_questions(uuid) to authenticated;
grant execute on function public.submit_exam(uuid,jsonb,boolean) to authenticated;
grant execute on function public.get_leaderboard(text) to authenticated;
