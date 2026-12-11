-- Enable multiple submissions per student while keeping each submitted score in history.
-- Question-run rows are temporary working data and are cleared after each submission.
drop index if exists public.test_attempts_one_submission_idx;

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
  v_last_submitted timestamptz;
begin
  if v_uid is null then raise exception 'Please sign in first.'; end if;
  if not exists (
    select 1 from public.profiles p
    join public.tests t on t.class_name = p.class_name
    where p.id = v_uid and p.role = 'student'
      and t.id = p_test_id and t.status = 'published'
  ) then raise exception 'This examination is not available for your account.'; end if;

  select q.question_order, q.time_limit_seconds
    into v_order, v_limit
  from public.test_questions q
  where q.id=p_question_id and q.test_id=p_test_id;
  if not found then raise exception 'Question not found in this examination.'; end if;

  -- If a previous attempt was submitted, discard any abandoned timer rows
  -- from an older unfinished session before starting a fresh first question.
  if v_order = 1 then
    select max(a.submitted_at) into v_last_submitted
    from public.test_attempts a
    where a.test_id=p_test_id and a.student_id=v_uid
      and a.status in ('submitted','auto_submitted');
    if v_last_submitted is not null and not exists (
      select 1 from public.test_question_runs r
      where r.test_id=p_test_id and r.student_id=v_uid
        and r.started_at > v_last_submitted
    ) then
      delete from public.test_question_runs
      where test_id=p_test_id and student_id=v_uid;
    end if;
  end if;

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

  -- Preserve the score above, but clear per-question timer rows so the next
  -- attempt starts with a fresh timer for every question.
  delete from public.test_question_runs
  where test_id=p_test_id and student_id=v_uid;

  return query select a.id,a.score,a.total_marks,a.status
  from public.test_attempts a where a.id=v_attempt;
end;
$$;

revoke all on function public.start_test_question(uuid,uuid) from public;
revoke all on function public.submit_timed_exam(uuid,boolean) from public;
grant execute on function public.start_test_question(uuid,uuid) to authenticated;
grant execute on function public.submit_timed_exam(uuid,boolean) to authenticated;
