-- Per-question timed MCQ flow with server-side answer validation.
-- Run this migration once in Supabase SQL Editor after teacher-exam-system.sql.

alter table public.test_questions
  add column if not exists time_limit_seconds integer not null default 20
  check (time_limit_seconds between 5 and 600);

create table if not exists public.test_question_sessions (
  student_id uuid not null references public.profiles(id) on delete cascade,
  test_id uuid not null references public.tests(id) on delete cascade,
  question_id uuid not null references public.test_questions(id) on delete cascade,
  started_at timestamptz not null default now(),
  primary key (student_id, test_id, question_id)
);

create table if not exists public.test_question_responses (
  student_id uuid not null references public.profiles(id) on delete cascade,
  test_id uuid not null references public.tests(id) on delete cascade,
  question_id uuid not null references public.test_questions(id) on delete cascade,
  selected_index integer check (selected_index between 0 and 3),
  is_correct boolean not null,
  timed_out boolean not null default false,
  answered_at timestamptz not null default now(),
  primary key (student_id, test_id, question_id)
);

alter table public.test_question_sessions enable row level security;
alter table public.test_question_responses enable row level security;

-- Only expose question text, options and its timer. Never expose the answer key.
drop function if exists public.get_test_questions(uuid);
create function public.get_test_questions(p_test_id uuid)
returns table(id uuid, prompt text, options jsonb, time_limit_seconds integer)
language sql
security definer
set search_path = public
as $$
  select q.id, q.prompt, q.options, q.time_limit_seconds
  from public.test_questions q
  join public.tests t on t.id = q.test_id
  join public.profiles p on p.id = auth.uid()
  where q.test_id = p_test_id
    and t.status = 'published'
    and p.role = 'student'
    and p.class_name = t.class_name
  order by q.question_order, q.created_at;
$$;

create or replace function public.start_test_question(p_test_id uuid, p_question_id uuid)
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_order integer;
  v_limit integer;
  v_started timestamptz;
  v_remaining integer;
begin
  if v_uid is null then raise exception 'Please sign in first.'; end if;
  select q.question_order, q.time_limit_seconds
    into v_order, v_limit
  from public.test_questions q
  join public.tests t on t.id = q.test_id
  join public.profiles p on p.id = v_uid
  where q.id = p_question_id
    and q.test_id = p_test_id
    and t.status = 'published'
    and p.role = 'student'
    and p.class_name = t.class_name;
  if not found then raise exception 'Question is not available for this student.'; end if;

  if exists (select 1 from public.test_question_responses r
             where r.student_id = v_uid and r.question_id = p_question_id) then
    raise exception 'This question has already been answered.';
  end if;

  if exists (
    select 1 from public.test_questions earlier
    where earlier.test_id = p_test_id
      and earlier.question_order < v_order
      and not exists (
        select 1 from public.test_question_responses r
        where r.student_id = v_uid and r.question_id = earlier.id
      )
  ) then
    raise exception 'Please complete the previous question first.';
  end if;

  if exists (
    select 1 from public.test_question_sessions s
    where s.student_id = v_uid and s.test_id = p_test_id
      and s.question_id <> p_question_id
      and not exists (
        select 1 from public.test_question_responses r
        where r.student_id = v_uid and r.question_id = s.question_id
      )
  ) then
    raise exception 'A previous question is still in progress.';
  end if;

  insert into public.test_question_sessions(student_id,test_id,question_id)
  values (v_uid,p_test_id,p_question_id)
  on conflict (student_id,test_id,question_id) do nothing;

  select s.started_at into v_started
  from public.test_question_sessions s
  where s.student_id = v_uid and s.test_id = p_test_id and s.question_id = p_question_id;

  v_remaining := greatest(0, v_limit - floor(extract(epoch from (now()-v_started)))::integer);
  return v_remaining;
end;
$$;

create or replace function public.submit_test_question_answer(
  p_question_id uuid,
  p_selected_index integer default null
)
returns table(correct_index integer, is_correct boolean, timed_out boolean)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_test_id uuid;
  v_correct integer;
  v_limit integer;
  v_started timestamptz;
  v_timed_out boolean;
  v_is_correct boolean;
begin
  if v_uid is null then raise exception 'Please sign in first.'; end if;
  if p_selected_index is not null and p_selected_index not between 0 and 3 then
    raise exception 'Invalid answer option.';
  end if;

  select q.test_id, q.correct_index, q.time_limit_seconds, s.started_at
    into v_test_id, v_correct, v_limit, v_started
  from public.test_questions q
  join public.test_question_sessions s
    on s.question_id = q.id and s.student_id = v_uid and s.test_id = q.test_id
  where q.id = p_question_id;
  if not found then raise exception 'Start this question before answering.'; end if;

  if exists (select 1 from public.test_question_responses r
             where r.student_id = v_uid and r.question_id = p_question_id) then
    raise exception 'An answer has already been recorded for this question.';
  end if;

  v_timed_out := extract(epoch from (now()-v_started)) >= v_limit;
  if p_selected_index is null and not v_timed_out then
    raise exception 'The question timer has not expired yet.';
  end if;
  if v_timed_out then
    p_selected_index := null;
    v_is_correct := false;
  else
    v_is_correct := p_selected_index = v_correct;
  end if;

  insert into public.test_question_responses(
    student_id,test_id,question_id,selected_index,is_correct,timed_out
  ) values (
    v_uid,v_test_id,p_question_id,p_selected_index,v_is_correct,v_timed_out
  );

  return query select v_correct, v_is_correct, v_timed_out;
end;
$$;

-- Final marks are calculated from immutable server-recorded question responses.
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
    select 1 from public.profiles p
    join public.tests t on t.class_name = p.class_name
    where p.id = v_uid and p.role = 'student'
      and t.id = p_test_id and t.status = 'published'
  ) then raise exception 'This examination is not available for your account.'; end if;

  select t.positive_marks,t.negative_marks
    into v_positive,v_negative
  from public.tests t where t.id = p_test_id;

  if exists (select 1 from public.test_attempts a
             where a.test_id = p_test_id and a.student_id = v_uid) then
    raise exception 'You have already submitted this examination.';
  end if;

  select count(*) * v_positive,
    coalesce(sum(case
      when r.is_correct then v_positive
      when r.selected_index is not null then -v_negative
      else 0
    end),0)
    into v_total,v_score
  from public.test_questions q
  left join public.test_question_responses r
    on r.question_id = q.id and r.student_id = v_uid and r.test_id = p_test_id
  where q.test_id = p_test_id;

  insert into public.test_attempts(test_id,student_id,score,total_marks,status,submitted_at)
  values (p_test_id,v_uid,v_score,v_total,
    case when p_auto then 'auto_submitted' else 'submitted' end,now())
  returning test_attempts.id into v_attempt;

  return query select a.id,a.score,a.total_marks,a.status
  from public.test_attempts a where a.id = v_attempt;
end;
$$;

revoke all on function public.get_test_questions(uuid) from public;
revoke all on function public.start_test_question(uuid,uuid) from public;
revoke all on function public.submit_test_question_answer(uuid,integer) from public;
revoke all on function public.submit_exam(uuid,jsonb,boolean) from public;
grant execute on function public.get_test_questions(uuid) to authenticated;
grant execute on function public.start_test_question(uuid,uuid) to authenticated;
grant execute on function public.submit_test_question_answer(uuid,integer) to authenticated;
grant execute on function public.submit_exam(uuid,jsonb,boolean) to authenticated;
