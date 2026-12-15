-- Preserve a separate answer snapshot for every submitted attempt.
-- Live timer rows are reset when a student starts a reattempt, so they
-- must never be used as the source of historical answer sheets.

create table if not exists public.test_attempt_answers (
  id uuid primary key default gen_random_uuid(),
  attempt_id uuid not null references public.test_attempts(id) on delete cascade,
  question_id uuid not null references public.test_questions(id) on delete cascade,
  selected_index integer check (selected_index between 0 and 3),
  is_correct boolean not null default false,
  timed_out boolean not null default false,
  answered_at timestamptz,
  unique (attempt_id, question_id)
);

create index if not exists test_attempt_answers_attempt_idx
  on public.test_attempt_answers(attempt_id);

alter table public.test_attempt_answers enable row level security;
revoke all on public.test_attempt_answers from anon, authenticated;

-- Keep existing classroom access and attempt-limit protections, while
-- snapshotting all questions (including unanswered ones) before returning.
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

  if v_attempt_count >= coalesce(v_max_attempts, 3) then
    raise exception 'You have used all % attempts for this test.', coalesce(v_max_attempts, 3);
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

revoke all on function public.submit_timed_exam(uuid, boolean) from public;
grant execute on function public.submit_timed_exam(uuid, boolean) to authenticated;

-- Answer sheets now read the immutable snapshot belonging to that exact attempt.
create or replace function public.get_teacher_attempt_review(p_attempt_id uuid)
returns table(
  question_id uuid,
  question_order integer,
  prompt text,
  options jsonb,
  correct_index integer,
  selected_index integer,
  is_correct boolean,
  timed_out boolean,
  answered_at timestamptz
)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_test_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Please sign in first.';
  end if;

  select a.test_id into v_test_id
  from public.test_attempts a
  join public.tests t on t.id = a.test_id
  where a.id = p_attempt_id
    and t.teacher_id = auth.uid()
    and a.status in ('submitted', 'auto_submitted');

  if v_test_id is null then
    raise exception 'You do not have access to this student answer sheet.';
  end if;

  return query
  select
    q.id,
    q.question_order,
    q.prompt,
    q.options,
    q.correct_index,
    r.selected_index,
    coalesce(r.is_correct, false),
    coalesce(r.timed_out, false),
    r.answered_at
  from public.test_questions q
  left join public.test_attempt_answers r
    on r.question_id = q.id
   and r.attempt_id = p_attempt_id
  where q.test_id = v_test_id
  order by q.question_order, q.created_at;
end;
$$;

-- Class question analytics also use attempt snapshots, not mutable timer rows.
create or replace function public.get_teacher_question_analysis(p_test_id uuid)
returns table(
  question_id uuid,
  question_order integer,
  prompt text,
  total_attempts bigint,
  correct_count bigint,
  wrong_count bigint,
  unanswered_count bigint,
  accuracy numeric
)
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is null then
    raise exception 'Please sign in first.';
  end if;

  if not exists (
    select 1
    from public.tests t
    where t.id = p_test_id
      and t.teacher_id = auth.uid()
  ) then
    raise exception 'You do not have access to this examination.';
  end if;

  return query
  select
    q.id,
    q.question_order,
    q.prompt,
    count(a.id),
    count(a.id) filter (where r.is_correct is true),
    count(a.id) filter (where r.selected_index is not null and r.is_correct is false),
    count(a.id) filter (where r.selected_index is null),
    case
      when count(a.id) = 0 then 0::numeric
      else round(100.0 * count(a.id) filter (where r.is_correct is true) / count(a.id), 1)
    end
  from public.test_questions q
  left join public.test_attempt_answers r
    on r.question_id = q.id
  left join public.test_attempts a
    on a.id = r.attempt_id
   and a.test_id = q.test_id
   and a.status in ('submitted', 'auto_submitted')
  where q.test_id = p_test_id
  group by q.id, q.question_order, q.prompt
  order by q.question_order, q.created_at;
end;
$$;

revoke all on function public.get_teacher_attempt_review(uuid) from public;
revoke all on function public.get_teacher_question_analysis(uuid) from public;
grant execute on function public.get_teacher_attempt_review(uuid) to authenticated;
grant execute on function public.get_teacher_question_analysis(uuid) to authenticated;

notify pgrst, 'reload schema';
