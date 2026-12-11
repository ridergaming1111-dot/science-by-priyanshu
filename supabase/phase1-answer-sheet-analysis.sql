-- Secure teacher answer sheet and question-wise analytics.
create or replace function public.get_teacher_attempt_review(p_attempt_id uuid)
returns table(question_id uuid, question_order integer, prompt text, options jsonb, correct_index integer, selected_index integer, is_correct boolean, timed_out boolean, answered_at timestamptz)
language plpgsql security definer set search_path=public as $$
declare v_test_id uuid; v_student_id uuid;
begin
  if auth.uid() is null then raise exception 'Please sign in first.'; end if;
  select a.test_id,a.student_id into v_test_id,v_student_id
  from public.test_attempts a join public.tests t on t.id=a.test_id
  where a.id=p_attempt_id and t.teacher_id=auth.uid()
    and a.status in ('submitted','auto_submitted');
  if v_test_id is null then raise exception 'You do not have access to this student answer sheet.'; end if;
  return query
  select q.id,q.question_order,q.prompt,q.options,q.correct_index,r.selected_index,r.is_correct,coalesce(r.timed_out,false),r.answered_at
  from public.test_questions q
  left join public.test_question_runs r on r.test_id=q.test_id and r.question_id=q.id and r.student_id=v_student_id
  where q.test_id=v_test_id order by q.question_order,q.created_at;
end; $$;

create or replace function public.get_teacher_question_analysis(p_test_id uuid)
returns table(question_id uuid, question_order integer, prompt text, total_attempts bigint, correct_count bigint, wrong_count bigint, unanswered_count bigint, accuracy numeric)
language plpgsql security definer set search_path=public as $$
begin
  if auth.uid() is null then raise exception 'Please sign in first.'; end if;
  if not exists(select 1 from public.tests t where t.id=p_test_id and t.teacher_id=auth.uid()) then
    raise exception 'You do not have access to this examination.';
  end if;
  return query
  select q.id,q.question_order,q.prompt,
    count(a.id),
    count(a.id) filter(where r.is_correct is true),
    count(a.id) filter(where r.selected_index is not null and r.is_correct is false),
    count(a.id) filter(where r.selected_index is null),
    case when count(a.id)=0 then 0::numeric
      else round(100.0*count(a.id) filter(where r.is_correct is true)/count(a.id),1) end
  from public.test_questions q
  left join public.test_question_runs r on r.question_id=q.id and r.test_id=q.test_id
  left join public.test_attempts a on a.test_id=r.test_id and a.student_id=r.student_id and a.status in ('submitted','auto_submitted')
  where q.test_id=p_test_id
  group by q.id,q.question_order,q.prompt
  order by q.question_order,q.created_at;
end; $$;

revoke all on function public.get_teacher_attempt_review(uuid) from public;
revoke all on function public.get_teacher_question_analysis(uuid) from public;
grant execute on function public.get_teacher_attempt_review(uuid) to authenticated;
grant execute on function public.get_teacher_question_analysis(uuid) to authenticated;
