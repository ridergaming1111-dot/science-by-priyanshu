-- Per-question timed examination flow. Run once in Supabase SQL Editor.
alter table public.test_questions
  add column if not exists time_limit_seconds integer not null default 20;
alter table public.test_questions
  drop constraint if exists test_questions_time_limit_seconds_check;
alter table public.test_questions
  add constraint test_questions_time_limit_seconds_check
  check (time_limit_seconds between 5 and 600);

-- Return student-safe question data with the configured per-question time limit.
drop function if exists public.get_test_questions(uuid);
create function public.get_test_questions(p_test_id uuid)
returns table(id uuid, prompt text, options jsonb, marks integer, time_limit_seconds integer)
language sql
security definer
set search_path = public
as $function$
  select q.id, q.prompt, q.options, 1, q.time_limit_seconds
  from public.test_questions q
  join public.tests t on t.id = q.test_id
  join public.profiles p on p.id = auth.uid()
  where q.test_id = p_test_id
    and t.status = 'published'
    and p.role = 'student'
    and p.class_name = t.class_name
  order by q.question_order, q.created_at;
$function$;
revoke all on function public.get_test_questions(uuid) from public;
grant execute on function public.get_test_questions(uuid) to authenticated;
create table if not exists public.test_question_runs (
  id uuid primary key default gen_random_uuid(),
  test_id uuid not null references public.tests(id) on delete cascade,
  question_id uuid not null references public.test_questions(id) on delete cascade,
  student_id uuid not null references public.profiles(id) on delete cascade,
  started_at timestamptz not null default clock_timestamp(),
  answered_at timestamptz,
  selected_index integer check (selected_index between 0 and 3),
  is_correct boolean,
  timed_out boolean not null default false,
  unique (test_id, question_id, student_id)
);
create index if not exists test_question_runs_student_test_idx
  on public.test_question_runs(student_id, test_id);
alter table public.test_question_runs enable row level security;
revoke all on public.test_question_runs from anon, authenticated;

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
begin
  if v_uid is null then raise exception 'Please sign in first.'; end if;
  if not exists (
    select 1 from public.profiles p
    join public.tests t on t.class_name = p.class_name
    where p.id = v_uid and p.role = 'student'
      and t.id = p_test_id and t.status = 'published'
  ) then raise exception 'This examination is not available for your account.'; end if;
  if exists (select 1 from public.test_attempts a where a.test_id=p_test_id and a.student_id=v_uid) then
    raise exception 'You have already submitted this examination.';
  end if;

  select q.question_order, q.time_limit_seconds
    into v_order, v_limit
  from public.test_questions q
  where q.id=p_question_id and q.test_id=p_test_id;
  if not found then raise exception 'Question not found in this examination.'; end if;

  if exists (
    select 1 from public.test_questions prior
    where prior.test_id=p_test_id and prior.question_order < v_order
      and not exists (
        select 1 from public.test_question_runs r
        where r.test_id=p_test_id and r.question_id=prior.id
          and r.student_id=v_uid and r.answered_at is not null
      )
  ) then raise exception 'Please complete the previous question first.'; end if;

  insert into public.test_question_runs(test_id,question_id,student_id)
  values(p_test_id,p_question_id,v_uid)
  on conflict(test_id,question_id,student_id) do nothing;

  select r.started_at into v_started
  from public.test_question_runs r
  where r.test_id=p_test_id and r.question_id=p_question_id and r.student_id=v_uid;
  if exists (
    select 1 from public.test_question_runs r
    where r.test_id=p_test_id and r.question_id=p_question_id
      and r.student_id=v_uid and r.answered_at is not null
  ) then raise exception 'This question has already been answered.'; end if;

  return greatest(0, v_limit - ceil(extract(epoch from (clock_timestamp()-v_started)))::integer);
end;
$$;

create or replace function public.submit_test_question_answer(
  p_test_id uuid,
  p_question_id uuid,
  p_selected_index integer default null
)
returns table(is_correct boolean, correct_index integer, timed_out boolean)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_limit integer;
  v_correct integer;
  v_started timestamptz;
  v_answered timestamptz;
  v_selected integer;
  v_timeout boolean;
begin
  if v_uid is null then raise exception 'Please sign in first.'; end if;
  select q.time_limit_seconds, q.correct_index, r.started_at, r.answered_at,
         r.selected_index, r.timed_out
    into v_limit, v_correct, v_started, v_answered, v_selected, v_timeout
  from public.test_questions q
  join public.test_question_runs r on r.question_id=q.id
  where q.id=p_question_id and q.test_id=p_test_id and r.student_id=v_uid
  for update of r;
  if not found then raise exception 'Start this question before answering.'; end if;

  if v_answered is null then
    v_timeout := clock_timestamp() >= v_started + make_interval(secs => v_limit);
    if p_selected_index is null and not v_timeout then
      raise exception 'Question time has not expired yet.';
    end if;
    v_selected := case when v_timeout then null else p_selected_index end;
    if v_selected is not null and v_selected not between 0 and 3 then
      raise exception 'Invalid answer option.';
    end if;
    update public.test_question_runs r
    set answered_at=clock_timestamp(),
        selected_index=v_selected,
        timed_out=v_timeout,
        is_correct=(v_selected is not null and v_selected=v_correct)
    where r.test_id=p_test_id and r.question_id=p_question_id and r.student_id=v_uid;
  end if;

  return query
  select (r.is_correct is true), v_correct, r.timed_out
  from public.test_question_runs r
  where r.test_id=p_test_id and r.question_id=p_question_id and r.student_id=v_uid;
end;
$$;

create or replace function public.submit_timed_exam(p_test_id uuid, p_auto boolean default false)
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
    select 1 from public.profiles p join public.tests t on t.class_name=p.class_name
    where p.id=v_uid and p.role='student' and t.id=p_test_id and t.status='published'
  ) then raise exception 'This examination is not available for your account.'; end if;
  if exists(select 1 from public.test_attempts a where a.test_id=p_test_id and a.student_id=v_uid) then
    raise exception 'You have already submitted this examination.';
  end if;
  select t.positive_marks,t.negative_marks into v_positive,v_negative
  from public.tests t where t.id=p_test_id;
  if not exists(select 1 from public.test_question_runs r where r.test_id=p_test_id and r.student_id=v_uid) then
    raise exception 'Start the examination before submitting.';
  end if;
  -- A student may submit early only after every question has been answered or timed out.
  if exists (
    select 1 from public.test_questions q
    left join public.test_question_runs r
      on r.question_id=q.id and r.test_id=q.test_id and r.student_id=v_uid
    where q.test_id=p_test_id and r.answered_at is null
  ) and clock_timestamp() < (
    select min(r.started_at) + make_interval(mins => t.duration_minutes)
    from public.test_question_runs r
    join public.tests t on t.id=r.test_id
    where r.test_id=p_test_id and r.student_id=v_uid
  ) then
    raise exception 'Complete every question before submitting the examination.';
  end if;

  select count(*)*v_positive,
    coalesce(sum(case
      when r.is_correct is true then v_positive
      when r.selected_index is not null then -v_negative
      else 0 end),0)
  into v_total,v_score
  from public.test_questions q
  left join public.test_question_runs r
    on r.question_id=q.id and r.test_id=q.test_id and r.student_id=v_uid
  where q.test_id=p_test_id;

  insert into public.test_attempts(test_id,student_id,score,total_marks,status,submitted_at)
  values(p_test_id,v_uid,v_score,v_total,case when p_auto then 'auto_submitted' else 'submitted' end,clock_timestamp())
  returning test_attempts.id into v_attempt;

  return query select a.id,a.score,a.total_marks,a.status
  from public.test_attempts a where a.id=v_attempt;
end;
$$;

revoke all on function public.start_test_question(uuid,uuid) from public;
revoke all on function public.submit_test_question_answer(uuid,uuid,integer) from public;
revoke all on function public.submit_timed_exam(uuid,boolean) from public;
grant execute on function public.start_test_question(uuid,uuid) to authenticated;
grant execute on function public.submit_test_question_answer(uuid,uuid,integer) to authenticated;
grant execute on function public.submit_timed_exam(uuid,boolean) to authenticated;
