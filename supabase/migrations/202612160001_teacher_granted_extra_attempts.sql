-- Teacher-controlled additional attempts, isolated per student and test.
create table if not exists public.student_test_extra_attempts (
 id uuid primary key default gen_random_uuid(),
 test_id uuid not null references public.tests(id) on delete cascade,
 student_id uuid not null references auth.users(id) on delete cascade,
 extra_attempts integer not null check(extra_attempts between 1 and 3),
 granted_by uuid not null references auth.users(id),
 created_at timestamptz not null default now(),
 unique(test_id,student_id)
);
alter table public.student_test_extra_attempts enable row level security;
revoke all on public.student_test_extra_attempts from anon,authenticated;

create or replace function public.grant_student_test_attempts(p_test_id uuid,p_student_id uuid,p_extra_attempts integer)
returns integer language plpgsql security definer set search_path=public set row_security=off as $$
declare v_total integer;
begin
 if auth.uid() is null then raise exception 'Please sign in first.'; end if;
 if p_extra_attempts not between 1 and 3 then raise exception 'Choose between 1 and 3 extra attempts.'; end if;
 if not exists(select 1 from public.tests t where t.id=p_test_id and t.teacher_id=auth.uid()) then raise exception 'Only the teacher who created this test can grant extra attempts.'; end if;
 if not exists(select 1 from public.class_members m join public.tests t on t.class_id=m.class_id where t.id=p_test_id and m.student_id=p_student_id) then raise exception 'This student is not a member of the test classroom.'; end if;
 insert into public.student_test_extra_attempts(test_id,student_id,extra_attempts,granted_by) values(p_test_id,p_student_id,p_extra_attempts,auth.uid())
 on conflict(test_id,student_id) do update set extra_attempts=least(3,public.student_test_extra_attempts.extra_attempts+excluded.extra_attempts),granted_by=auth.uid(),created_at=now()
 returning extra_attempts into v_total;
 return v_total;
end; $$;

create or replace function public.get_student_test_attempt_limit(p_test_id uuid)
returns table(used_attempts integer,allowed_attempts integer,extra_attempts integer)
language plpgsql security definer set search_path=public set row_security=off as $$
declare v_uid uuid:=auth.uid(); v_base integer; v_extra integer;
begin
 if v_uid is null then raise exception 'Please sign in first.'; end if;
 if not public.student_can_access_test(p_test_id) then raise exception 'This examination is not available for your classroom.'; end if;
 select least(10,coalesce(t.max_attempts,3)) into v_base from public.tests t where t.id=p_test_id;
 select coalesce(sum(g.extra_attempts),0)::integer into v_extra from public.student_test_extra_attempts g where g.test_id=p_test_id and g.student_id=v_uid;
 return query select (select count(*)::integer from public.test_attempts a where a.test_id=p_test_id and a.student_id=v_uid and a.status in ('submitted','auto_submitted')),least(10,v_base+v_extra),v_extra;
end; $$;

create or replace function public.start_test_question(
  p_test_id uuid,
  p_question_id uuid,
  p_reattempt boolean default false
)
returns integer
language plpgsql
security definer
set search_path = public
set row_security = off
as $function$
declare
  v_uid uuid := auth.uid();
  v_attempt_number integer;
  v_position integer;
  v_limit integer;
  v_started timestamptz;
  v_has_previous_submission boolean;
  v_has_previous_run boolean;
  v_max_attempts integer;
  v_attempt_count integer;
  v_extra_attempts integer := 0;
begin
  if v_uid is null then
    raise exception 'Please sign in first.';
  end if;
  if not public.student_can_access_test(p_test_id) then
    raise exception 'This examination is not available for your classroom.';
  end if;

  select count(*)::integer + 1
    into v_attempt_number
  from public.test_attempts a
  where a.test_id = p_test_id
    and a.student_id = v_uid
    and a.status in ('submitted', 'auto_submitted');

  select o.question_position, q.time_limit_seconds
    into v_position, v_limit
  from public.test_attempt_question_orders o
  join public.test_questions q on q.id = o.question_id
  where o.test_id = p_test_id
    and o.student_id = v_uid
    and o.attempt_number = v_attempt_number
    and o.question_id = p_question_id;

  if not found then
    raise exception 'Attempt question order was not found. Please reopen the test.';
  end if;

  if v_position = 1 and p_reattempt then
    select coalesce(t.max_attempts, 3)
      into v_max_attempts
    from public.tests t
    where t.id = p_test_id;

    select count(*)::integer
      into v_attempt_count
    from public.test_attempts a
    where a.test_id = p_test_id
      and a.student_id = v_uid
      and a.status in ('submitted', 'auto_submitted');

    select coalesce(sum(g.extra_attempts),0)::integer into v_extra_attempts from public.student_test_extra_attempts g where g.test_id=p_test_id and g.student_id=v_uid;
    if v_attempt_count >= least(10,coalesce(v_max_attempts,3)+v_extra_attempts) then
      raise exception 'You have used all % attempts for this test.', least(10,coalesce(v_max_attempts,3)+v_extra_attempts);
    end if;

    select exists (
      select 1 from public.test_attempts a
      where a.test_id = p_test_id
        and a.student_id = v_uid
        and a.status in ('submitted', 'auto_submitted')
    ) into v_has_previous_submission;

    select exists (
      select 1 from public.test_question_runs r
      where r.test_id = p_test_id
        and r.student_id = v_uid
    ) into v_has_previous_run;

    if v_has_previous_submission or v_has_previous_run then
      delete from public.test_question_runs
      where test_id = p_test_id
        and student_id = v_uid;
    end if;
  end if;

  if exists (
    select 1
    from public.test_attempt_question_orders prior
    where prior.test_id = p_test_id
      and prior.student_id = v_uid
      and prior.attempt_number = v_attempt_number
      and prior.question_position < v_position
      and not exists (
        select 1
        from public.test_question_runs r
        where r.test_id = p_test_id
          and r.question_id = prior.question_id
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
$function$;

create or replace function public.submit_timed_exam(
  p_test_id uuid,
  p_auto boolean default false
)
returns table(id uuid, score numeric, total_marks numeric, status text)
language plpgsql
security definer
set search_path = public
as $function$
declare
  v_uid uuid := auth.uid();
  v_positive numeric(8,2);
  v_negative numeric(8,2);
  v_total numeric(10,2);
  v_score numeric(10,2);
  v_attempt uuid;
  v_max_attempts integer;
  v_extra_attempts integer := 0;
  v_attempt_count integer;
begin
  if v_uid is null then
    raise exception 'Please sign in first.';
  end if;

  if not public.student_can_access_test(p_test_id) then
    raise exception 'This examination is not available for your classroom.';
  end if;

  select t.max_attempts, t.positive_marks, t.negative_marks
    into v_max_attempts, v_positive, v_negative
  from public.tests t
  where t.id = p_test_id
  for update;

  if not found then
    raise exception 'Examination not found.';
  end if;

  select count(*) into v_attempt_count
  from public.test_attempts a
  where a.test_id = p_test_id
    and a.student_id = v_uid
    and a.status in ('submitted', 'auto_submitted');

  select coalesce(sum(g.extra_attempts),0)::integer into v_extra_attempts from public.student_test_extra_attempts g where g.test_id=p_test_id and g.student_id=v_uid;
  if v_attempt_count >= least(10,coalesce(v_max_attempts,3)+v_extra_attempts) then
    raise exception 'You have used all % attempts for this test.', least(10,coalesce(v_max_attempts,3)+v_extra_attempts);
  end if;

  if not exists (
    select 1
    from public.test_question_runs r
    where r.test_id = p_test_id
      and r.student_id = v_uid
  ) then
    raise exception 'Start the examination before submitting.';
  end if;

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

  insert into public.test_attempt_answers(
    attempt_id, question_id, selected_index, is_correct, timed_out, answered_at
  )
  select
    v_attempt,
    q.id,
    r.selected_index,
    coalesce(r.is_correct, false),
    coalesce(r.timed_out, false),
    r.answered_at
  from public.test_questions q
  left join public.test_question_runs r
    on r.question_id = q.id
   and r.test_id = q.test_id
   and r.student_id = v_uid
  where q.test_id = p_test_id;

  return query
  select a.id, a.score, a.total_marks, a.status
  from public.test_attempts a
  where a.id = v_attempt;
end;
$function$;

revoke all on function public.grant_student_test_attempts(uuid,uuid,integer) from public;
revoke all on function public.get_student_test_attempt_limit(uuid) from public;
grant execute on function public.grant_student_test_attempts(uuid,uuid,integer) to authenticated;
grant execute on function public.get_student_test_attempt_limit(uuid) to authenticated;
notify pgrst,'reload schema';
