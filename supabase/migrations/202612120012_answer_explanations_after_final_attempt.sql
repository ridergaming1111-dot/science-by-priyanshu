-- Add teacher-written explanations and reveal answer review only after the student's final allowed attempt.
alter table public.test_questions
  add column if not exists explanation text;

create or replace function public.get_test_answer_explanations(p_test_id uuid)
returns table(
  id uuid,
  prompt text,
  options jsonb,
  correct_index integer,
  explanation text,
  question_order integer,
  selected_index integer,
  is_correct boolean
)
language plpgsql
security definer
set search_path = public
set row_security = off
as $function$
declare
  v_uid uuid := auth.uid();
  v_max_attempts integer;
  v_attempt_count integer;
begin
  if v_uid is null then
    raise exception 'Please sign in first.';
  end if;

  if not public.student_can_access_test(p_test_id) then
    raise exception 'This examination is not available for your classroom.';
  end if;

  select coalesce(t.max_attempts, 3)
    into v_max_attempts
  from public.tests t
  where t.id = p_test_id;

  if not found then
    raise exception 'Examination not found.';
  end if;

  select count(*)::integer
    into v_attempt_count
  from public.test_attempts a
  where a.test_id = p_test_id
    and a.student_id = v_uid
    and a.status in ('submitted', 'auto_submitted');

  if v_attempt_count < v_max_attempts then
    raise exception 'Answer explanations unlock after you complete all allowed attempts.';
  end if;

  return query
  select
    q.id,
    q.prompt,
    q.options,
    q.correct_index,
    q.explanation,
    q.question_order,
    r.selected_index,
    r.is_correct
  from public.test_questions q
  left join public.test_question_runs r
    on r.test_id = q.test_id
   and r.question_id = q.id
   and r.student_id = v_uid
  where q.test_id = p_test_id
  order by q.question_order, q.created_at;
end;
$function$;

revoke all on function public.get_test_answer_explanations(uuid) from public;
grant execute on function public.get_test_answer_explanations(uuid) to authenticated;

notify pgrst, 'reload schema';
