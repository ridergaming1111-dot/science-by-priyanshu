-- Persist a randomized question/option order for each student attempt.
-- The server keeps the mapping so scoring and answer review remain correct.
create table if not exists public.test_attempt_question_orders (
  test_id uuid not null references public.tests(id) on delete cascade,
  student_id uuid not null references public.profiles(id) on delete cascade,
  attempt_number integer not null check (attempt_number > 0),
  question_id uuid not null references public.test_questions(id) on delete cascade,
  question_position integer not null check (question_position > 0),
  option_order integer[] not null,
  created_at timestamptz not null default now(),
  primary key (test_id, student_id, attempt_number, question_id),
  unique (test_id, student_id, attempt_number, question_position)
);

create index if not exists test_attempt_question_orders_student_idx
  on public.test_attempt_question_orders(student_id, test_id, attempt_number);

alter table public.test_attempt_question_orders enable row level security;
revoke all on public.test_attempt_question_orders from anon, authenticated;

-- Create one stable randomized plan per attempt. Repeated calls before submission
-- reuse the same plan, including after a page refresh.
create or replace function public.get_test_questions(p_test_id uuid)
returns table(id uuid, prompt text, options jsonb, marks integer, time_limit_seconds integer)
language plpgsql
security definer
set search_path = public
set row_security = off
as $function$
declare
  v_uid uuid := auth.uid();
  v_attempt_number integer;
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

  perform pg_advisory_xact_lock(hashtext(p_test_id::text || ':' || v_uid::text));

  select count(*)::integer + 1
    into v_attempt_number
  from public.test_attempts a
  where a.test_id = p_test_id
    and a.student_id = v_uid
    and a.status in ('submitted', 'auto_submitted');

  if not exists (
    select 1
    from public.test_attempt_question_orders o
    where o.test_id = p_test_id
      and o.student_id = v_uid
      and o.attempt_number = v_attempt_number
  ) then
    insert into public.test_attempt_question_orders (
      test_id, student_id, attempt_number, question_id,
      question_position, option_order
    )
    select
      q.test_id,
      v_uid,
      v_attempt_number,
      q.id,
      row_number() over (order by random())::integer,
      (
        select array_agg(x.option_index order by random())
        from generate_series(0, jsonb_array_length(q.options) - 1) as x(option_index)
      )
    from public.test_questions q
    where q.test_id = p_test_id;
  end if;

  return query
  select
    q.id,
    q.prompt,
    (
      select jsonb_agg(q.options -> (x.original_index) order by x.display_position)
      from unnest(o.option_order) with ordinality as x(original_index, display_position)
    ),
    1,
    q.time_limit_seconds
  from public.test_attempt_question_orders o
  join public.test_questions q on q.id = o.question_id
  where o.test_id = p_test_id
    and o.student_id = v_uid
    and o.attempt_number = v_attempt_number
  order by o.question_position;
end;
$function$;

-- Enforce progression using the saved randomized question position, not the
-- original author-entered question_order.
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

    if v_attempt_count >= coalesce(v_max_attempts, 3) then
      raise exception 'You have used all % attempts for this test.', coalesce(v_max_attempts, 3);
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

-- Convert the displayed option index back to the original option index before
-- storing it and scoring. Return the displayed correct index to the UI.
create or replace function public.submit_test_question_answer(
  p_test_id uuid,
  p_question_id uuid,
  p_selected_index integer default null
)
returns table(is_correct boolean, correct_index integer, timed_out boolean)
language plpgsql
security definer
set search_path = public
set row_security = off
as $function$
declare
  v_uid uuid := auth.uid();
  v_attempt_number integer;
  v_option_order integer[];
  v_limit integer;
  v_correct_original integer;
  v_correct_display integer;
  v_started timestamptz;
  v_answered timestamptz;
  v_selected_original integer;
  v_timeout boolean;
begin
  if v_uid is null then
    raise exception 'Please sign in first.';
  end if;

  select count(*)::integer + 1
    into v_attempt_number
  from public.test_attempts a
  where a.test_id = p_test_id
    and a.student_id = v_uid
    and a.status in ('submitted', 'auto_submitted');

  select q.time_limit_seconds, q.correct_index, o.option_order,
         r.started_at, r.answered_at, r.selected_index, r.timed_out
    into v_limit, v_correct_original, v_option_order,
         v_started, v_answered, v_selected_original, v_timeout
  from public.test_questions q
  join public.test_question_runs r
    on r.question_id = q.id
   and r.test_id = q.test_id
   and r.student_id = v_uid
  join public.test_attempt_question_orders o
    on o.test_id = q.test_id
   and o.question_id = q.id
   and o.student_id = v_uid
   and o.attempt_number = v_attempt_number
  where q.id = p_question_id
    and q.test_id = p_test_id
  for update of r;

  if not found then
    raise exception 'Start this question before answering.';
  end if;

  v_correct_display := array_position(v_option_order, v_correct_original) - 1;

  if v_answered is null then
    v_timeout := clock_timestamp() >= v_started + make_interval(secs => v_limit);
    if p_selected_index is null and not v_timeout then
      raise exception 'Question time has not expired yet.';
    end if;

    if p_selected_index is not null and (
      p_selected_index < 0 or p_selected_index >= coalesce(array_length(v_option_order, 1), 0)
    ) then
      raise exception 'Invalid answer option.';
    end if;

    v_selected_original := case
      when v_timeout then null
      when p_selected_index is null then null
      else v_option_order[p_selected_index + 1]
    end;

    update public.test_question_runs r
    set answered_at = clock_timestamp(),
        selected_index = v_selected_original,
        timed_out = v_timeout,
        is_correct = (v_selected_original is not null and v_selected_original = v_correct_original)
    where r.test_id = p_test_id
      and r.question_id = p_question_id
      and r.student_id = v_uid;
  end if;

  return query
  select
    (r.is_correct is true),
    v_correct_display,
    r.timed_out
  from public.test_question_runs r
  where r.test_id = p_test_id
    and r.question_id = p_question_id
    and r.student_id = v_uid;
end;
$function$;

revoke all on function public.get_test_questions(uuid) from public;
revoke all on function public.start_test_question(uuid, uuid, boolean) from public;
revoke all on function public.submit_test_question_answer(uuid, uuid, integer) from public;
grant execute on function public.get_test_questions(uuid) to authenticated;
grant execute on function public.start_test_question(uuid, uuid, boolean) to authenticated;
grant execute on function public.submit_test_question_answer(uuid, uuid, integer) to authenticated;

notify pgrst, 'reload schema';
