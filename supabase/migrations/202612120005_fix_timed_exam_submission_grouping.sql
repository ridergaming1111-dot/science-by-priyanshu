-- Fix timed exam submission aggregation and preserve reattempt history.
create or replace function public.submit_timed_exam(
  p_test_id uuid,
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

  select t.positive_marks, t.negative_marks
    into v_positive, v_negative
  from public.tests t
  where t.id = p_test_id;

  if not exists (
    select 1
    from public.test_question_runs r
    where r.test_id = p_test_id
      and r.student_id = v_uid
  ) then
    raise exception 'Start the examination before submitting.';
  end if;

  -- Aggregate marks only from question rows; do not mix test duration
  -- columns into this aggregate query.
  select
    count(*) * v_positive,
    coalesce(sum(
      case
        when r.is_correct is true then v_positive
        when r.selected_index is not null then -v_negative
        else 0
      end
    ), 0)
  into v_total, v_score
  from public.test_questions q
  left join public.test_question_runs r
    on r.question_id = q.id
   and r.test_id = q.test_id
   and r.student_id = v_uid
  where q.test_id = p_test_id;

  insert into public.test_attempts(
    test_id, student_id, score, total_marks, status, submitted_at
  )
  values (
    p_test_id,
    v_uid,
    coalesce(v_score, 0),
    coalesce(v_total, 0),
    case when p_auto then 'auto_submitted' else 'submitted' end,
    clock_timestamp()
  )
  returning test_attempts.id into v_attempt;

  return query
  select a.id, a.score, a.total_marks, a.status
  from public.test_attempts a
  where a.id = v_attempt;
end;
$$;

revoke all on function public.submit_timed_exam(uuid, boolean) from public;
grant execute on function public.submit_timed_exam(uuid, boolean) to authenticated;
