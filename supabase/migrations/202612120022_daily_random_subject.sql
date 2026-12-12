-- Automatically assign one random eligible subject per student per India calendar day.
-- A subject is eligible only when at least 10 published MCQs exist in the student's class.

create or replace function public.get_daily_practice_subject()
returns text
language plpgsql
security definer
set search_path = public
set row_security = off
as $function$
declare
  v_today date := (now() at time zone 'Asia/Kolkata')::date;
  v_class text;
  v_role text;
  v_subject text;
begin
  select p.class_name, p.role
    into v_class, v_role
  from public.profiles p
  where p.id = auth.uid();

  if v_role is distinct from 'student' then
    raise exception 'Daily challenge is available to students only.';
  end if;

  -- Preserve any existing lock, including earlier sessions that already have answers.
  insert into public.daily_practice_sessions(student_id, challenge_date, subject)
  select a.student_id, a.challenge_date, q.subject
  from public.daily_practice_answers a
  join public.question_bank q on q.id = a.question_id
  where a.student_id = auth.uid()
    and a.challenge_date = v_today
  group by a.student_id, a.challenge_date, q.subject
  order by count(*) desc
  limit 1
  on conflict (student_id, challenge_date) do nothing;

  select s.subject
    into v_subject
  from public.daily_practice_sessions s
  where s.student_id = auth.uid()
    and s.challenge_date = v_today;

  -- If there is no lock yet, randomly choose among subjects with at least 10
  -- published MCQs. The unique session key ensures refreshes cannot reroll it.
  if v_subject is null then
    select available.subject
      into v_subject
    from (
      select q.subject
      from public.question_bank q
      where q.class_name = v_class
        and q.is_published = true
      group by q.subject
      having count(*) >= 10
    ) available
    order by random()
    limit 1;

    if v_subject is not null then
      insert into public.daily_practice_sessions(student_id, challenge_date, subject)
      values (auth.uid(), v_today, v_subject)
      on conflict (student_id, challenge_date) do nothing;

      -- In a simultaneous request, always return the subject that actually won.
      select s.subject
        into v_subject
      from public.daily_practice_sessions s
      where s.student_id = auth.uid()
        and s.challenge_date = v_today;
    end if;
  end if;

  return v_subject;
end;
$function$;

create or replace function public.get_daily_practice_challenge(p_subject text)
returns table (
  id uuid,
  chapter text,
  prompt text,
  options jsonb,
  difficulty text,
  is_answered boolean,
  selected_index integer,
  is_correct boolean
)
language plpgsql
security definer
set search_path = public
set row_security = off
as $function$
declare
  v_class text;
  v_role text;
  v_today date := (now() at time zone 'Asia/Kolkata')::date;
  v_locked_subject text;
begin
  select p.class_name, p.role
    into v_class, v_role
  from public.profiles p
  where p.id = auth.uid();

  if v_role is distinct from 'student' then
    raise exception 'Daily challenge is available to students only.';
  end if;

  select s.subject
    into v_locked_subject
  from public.daily_practice_sessions s
  where s.student_id = auth.uid()
    and s.challenge_date = v_today;

  if v_locked_subject is null then
    raise exception 'No daily subject is available yet. Please try again later.';
  end if;

  if p_subject is distinct from v_locked_subject then
    raise exception 'You can only access the automatically selected subject for today.';
  end if;

  return query
  with daily_set as (
    select q.id, q.chapter, q.prompt, q.options, q.difficulty
    from public.question_bank q
    where q.class_name = v_class
      and q.subject = v_locked_subject
      and q.is_published = true
    order by md5(q.id::text || v_today::text)
    limit 10
  )
  select d.id, d.chapter, d.prompt, d.options, d.difficulty,
    (a.id is not null), a.selected_index, a.is_correct
  from daily_set d
  left join public.daily_practice_answers a
    on a.question_id = d.id
   and a.student_id = auth.uid()
   and a.challenge_date = v_today
  order by md5(d.id::text || v_today::text);
end;
$function$;

revoke all on function public.get_daily_practice_subject() from public;
revoke all on function public.get_daily_practice_challenge(text) from public;
grant execute on function public.get_daily_practice_subject() to authenticated;
grant execute on function public.get_daily_practice_challenge(text) to authenticated;

notify pgrst, 'reload schema';
