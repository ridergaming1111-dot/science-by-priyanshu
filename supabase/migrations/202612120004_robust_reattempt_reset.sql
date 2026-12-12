-- Enable repeated submissions while preserving every previous result.
drop index if exists public.test_attempts_one_submission_idx;

-- Explicitly reset per-question timer rows only when a student starts a reattempt.
-- Keeps all earlier submitted scores/results in test_attempts.
create or replace function public.start_test_question(
  p_test_id uuid,
  p_question_id uuid,
  p_reattempt boolean default false
)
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
  v_has_previous_submission boolean;
  v_has_previous_run boolean;
begin
  if v_uid is null then
    raise exception 'Please sign in first.';
  end if;

  if not exists (
    select 1
    from public.profiles p
    join public.tests t on t.class_name = p.class_name
    where p.id = v_uid
      and p.role = 'student'
      and t.id = p_test_id
      and t.status = 'published'
  ) then
    raise exception 'This examination is not available for your account.';
  end if;

  select q.question_order, q.time_limit_seconds
    into v_order, v_limit
  from public.test_questions q
  where q.id = p_question_id
    and q.test_id = p_test_id;

  if not found then
    raise exception 'Question not found in this examination.';
  end if;

  if v_order = 1 and p_reattempt then
    select exists (
      select 1
      from public.test_attempts a
      where a.test_id = p_test_id
        and a.student_id = v_uid
        and a.status in ('submitted', 'auto_submitted')
    ) into v_has_previous_submission;

    select exists (
      select 1
      from public.test_question_runs r
      where r.test_id = p_test_id
        and r.student_id = v_uid
    ) into v_has_previous_run;

    -- Reset prior question state for completed or interrupted attempts.
    -- Submitted scores in test_attempts are preserved.
    if v_has_previous_submission or v_has_previous_run then
      delete from public.test_question_runs
      where test_id = p_test_id
        and student_id = v_uid;
    end if;
  end if;

  if exists (
    select 1
    from public.test_questions prior
    where prior.test_id = p_test_id
      and prior.question_order < v_order
      and not exists (
        select 1
        from public.test_question_runs r
        where r.test_id = p_test_id
          and r.question_id = prior.id
          and r.student_id = v_uid
          and r.answered_at is not null
      )
  ) then
    raise exception 'Please complete the previous question first.';
  end if;

  insert into public.test_question_runs(test_id, question_id, student_id)
  values (p_test_id, p_question_id, v_uid)
  on conflict (test_id, question_id, student_id) do nothing;

  select r.started_at
    into v_started
  from public.test_question_runs r
  where r.test_id = p_test_id
    and r.question_id = p_question_id
    and r.student_id = v_uid;

  if exists (
    select 1
    from public.test_question_runs r
    where r.test_id = p_test_id
      and r.question_id = p_question_id
      and r.student_id = v_uid
      and r.answered_at is not null
  ) then
    raise exception 'This question has already been answered.';
  end if;

  return greatest(
    0,
    v_limit - ceil(extract(epoch from (clock_timestamp() - v_started)))::integer
  );
end;
$$;

revoke all on function public.start_test_question(uuid, uuid, boolean) from public;
grant execute on function public.start_test_question(uuid, uuid, boolean) to authenticated;
