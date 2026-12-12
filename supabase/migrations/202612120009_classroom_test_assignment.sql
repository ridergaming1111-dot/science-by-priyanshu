-- Assign new examinations to one specific teacher classroom while preserving legacy class-wide tests.
alter table public.tests add column if not exists class_id uuid references public.teacher_classes(id) on delete restrict;
create index if not exists tests_classroom_status_idx on public.tests(class_id, status, created_at desc);

create or replace function public.student_can_access_test(p_test_id uuid)
returns boolean language sql stable security definer set search_path=public set row_security=off
as $function$
 select exists(select 1 from public.tests t join public.profiles p on p.id=auth.uid()
 where t.id=p_test_id and t.status='published' and p.role='student'
 and ((t.class_id is not null and exists(select 1 from public.class_members m where m.class_id=t.class_id and m.student_id=p.id))
 or (t.class_id is null and t.class_name=p.class_name)));
$function$;

drop policy if exists "Students view published class tests; teachers view own" on public.tests;
create policy "Students view assigned classroom tests; teachers view own" on public.tests for select to authenticated
using (teacher_id=auth.uid() or (status='published' and (
 (class_id is not null and exists(select 1 from public.class_members m where m.class_id=tests.class_id and m.student_id=auth.uid()))
 or (class_id is null and class_name=(select p.class_name from public.profiles p where p.id=auth.uid() and p.role='student'))
)));

drop policy if exists "Teachers create own tests" on public.tests;
create policy "Teachers create own tests" on public.tests for insert to authenticated
with check (teacher_id=auth.uid() and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='teacher')
and (class_id is null or exists(select 1 from public.teacher_classes tc where tc.id=class_id and tc.teacher_id=auth.uid())));

drop policy if exists "Teachers update own tests" on public.tests;
create policy "Teachers update own tests" on public.tests for update to authenticated
using (teacher_id=auth.uid() and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='teacher'))
with check (teacher_id=auth.uid() and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='teacher')
and (class_id is null or exists(select 1 from public.teacher_classes tc where tc.id=class_id and tc.teacher_id=auth.uid())));

create or replace function public.get_test_questions(p_test_id uuid)
returns table(id uuid,prompt text,options jsonb,marks integer)
language sql security definer set search_path=public
as $function$
 select q.id,q.prompt,q.options,1 from public.test_questions q
 where q.test_id=p_test_id and public.student_can_access_test(p_test_id)
 order by q.question_order,q.created_at;
$function$;

create or replace function public.start_test_question(p_test_id uuid,p_question_id uuid,p_reattempt boolean default false)
returns integer language plpgsql security definer set search_path=public
as $function$
declare v_uid uuid:=auth.uid(); v_order integer; v_limit integer; v_started timestamptz; v_has_previous_submission boolean; v_has_previous_run boolean;
begin
 if v_uid is null then raise exception 'Please sign in first.'; end if;
 if not public.student_can_access_test(p_test_id) then raise exception 'This examination is not available for your classroom.'; end if;
 select q.question_order,q.time_limit_seconds into v_order,v_limit from public.test_questions q where q.id=p_question_id and q.test_id=p_test_id;
 if not found then raise exception 'Question not found in this examination.'; end if;
 if v_order=1 and p_reattempt then
  select exists(select 1 from public.test_attempts a where a.test_id=p_test_id and a.student_id=v_uid and a.status in ('submitted','auto_submitted')) into v_has_previous_submission;
  select exists(select 1 from public.test_question_runs r where r.test_id=p_test_id and r.student_id=v_uid) into v_has_previous_run;
  if v_has_previous_submission or v_has_previous_run then delete from public.test_question_runs where test_id=p_test_id and student_id=v_uid; end if;
 end if;
 if exists(select 1 from public.test_questions prior where prior.test_id=p_test_id and prior.question_order<v_order
 and not exists(select 1 from public.test_question_runs r where r.test_id=p_test_id and r.question_id=prior.id and r.student_id=v_uid and r.answered_at is not null))
 then raise exception 'Please complete the previous question first.'; end if;
 insert into public.test_question_runs(test_id,question_id,student_id) values(p_test_id,p_question_id,v_uid) on conflict(test_id,question_id,student_id) do nothing;
 select r.started_at into v_started from public.test_question_runs r where r.test_id=p_test_id and r.question_id=p_question_id and r.student_id=v_uid;
 if exists(select 1 from public.test_question_runs r where r.test_id=p_test_id and r.question_id=p_question_id and r.student_id=v_uid and r.answered_at is not null)
 then raise exception 'This question has already been answered.'; end if;
 return greatest(0,v_limit-ceil(extract(epoch from(clock_timestamp()-v_started)))::integer);
end;
$function$;

create or replace function public.submit_timed_exam(p_test_id uuid,p_auto boolean default false)
returns table(id uuid,score numeric,total_marks numeric,status text)
language plpgsql security definer set search_path=public
as $function$
declare v_uid uuid:=auth.uid(); v_positive numeric(8,2); v_negative numeric(8,2); v_total numeric(10,2); v_score numeric(10,2); v_attempt uuid;
begin
 if v_uid is null then raise exception 'Please sign in first.'; end if;
 if not public.student_can_access_test(p_test_id) then raise exception 'This examination is not available for your classroom.'; end if;
 select t.positive_marks,t.negative_marks into v_positive,v_negative from public.tests t where t.id=p_test_id;
 if not exists(select 1 from public.test_question_runs r where r.test_id=p_test_id and r.student_id=v_uid)
 then raise exception 'Start the examination before submitting.'; end if;
 select count(*)*v_positive,coalesce(sum(case when r.is_correct is true then v_positive when r.selected_index is not null then -v_negative else 0 end),0)
 into v_total,v_score from public.test_questions q left join public.test_question_runs r
 on r.question_id=q.id and r.test_id=q.test_id and r.student_id=v_uid where q.test_id=p_test_id;
 insert into public.test_attempts(test_id,student_id,score,total_marks,status,submitted_at)
 values(p_test_id,v_uid,coalesce(v_score,0),coalesce(v_total,0),case when p_auto then 'auto_submitted' else 'submitted' end,clock_timestamp())
 returning test_attempts.id into v_attempt;
 return query select a.id,a.score,a.total_marks,a.status from public.test_attempts a where a.id=v_attempt;
end;
$function$;

revoke all on function public.student_can_access_test(uuid) from public;
grant execute on function public.student_can_access_test(uuid) to authenticated;
revoke all on function public.get_test_questions(uuid) from public;
revoke all on function public.start_test_question(uuid,uuid,boolean) from public;
revoke all on function public.submit_timed_exam(uuid,boolean) from public;
grant execute on function public.get_test_questions(uuid) to authenticated;
grant execute on function public.start_test_question(uuid,uuid,boolean) to authenticated;
grant execute on function public.submit_timed_exam(uuid,boolean) to authenticated;


-- Keep the legacy submission RPC protected by the same classroom membership rule.
create or replace function public.submit_exam(
  p_test_id uuid,
  p_responses jsonb,
  p_auto boolean default false
)
returns table(id uuid,score numeric,total_marks numeric,status text)
language plpgsql
security definer
set search_path=public
as $function$
declare
 v_uid uuid:=auth.uid();
 v_positive numeric(8,2);
 v_negative numeric(8,2);
 v_total numeric(10,2);
 v_score numeric(10,2);
 v_attempt uuid;
begin
 if v_uid is null then raise exception 'Please sign in first.'; end if;
 if not public.student_can_access_test(p_test_id) then
  raise exception 'This examination is not available for your classroom.';
 end if;
 select t.positive_marks,t.negative_marks into v_positive,v_negative
 from public.tests t where t.id=p_test_id;
 if exists(select 1 from public.test_attempts a where a.test_id=p_test_id and a.student_id=v_uid) then
  raise exception 'You have already submitted this examination.';
 end if;
 select count(*)*v_positive,
  coalesce(sum(case
   when (p_responses->>q.id::text) ~ '^[0-3]$'
    and (p_responses->>q.id::text)::integer=q.correct_index then v_positive
   when (p_responses->>q.id::text) ~ '^[0-3]$' then -v_negative
   else 0 end),0)
 into v_total,v_score
 from public.test_questions q where q.test_id=p_test_id;
 insert into public.test_attempts(test_id,student_id,score,total_marks,status,submitted_at)
 values(p_test_id,v_uid,coalesce(v_score,0),coalesce(v_total,0),
  case when p_auto then 'auto_submitted' else 'submitted' end,now())
 returning test_attempts.id into v_attempt;
 return query select a.id,a.score,a.total_marks,a.status
 from public.test_attempts a where a.id=v_attempt;
end;
$function$;

revoke all on function public.submit_exam(uuid,jsonb,boolean) from public;
grant execute on function public.submit_exam(uuid,jsonb,boolean) to authenticated;
