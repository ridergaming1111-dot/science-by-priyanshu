-- Enforce one subject and one daily challenge per student per India calendar day.
create table if not exists public.daily_practice_sessions (
  student_id uuid not null references public.profiles(id) on delete cascade,
  challenge_date date not null,
  subject text not null check (subject in ('Science','Mathematics','Social Science','Hindi','English')),
  started_at timestamptz not null default now(),
  primary key (student_id, challenge_date)
);
alter table public.daily_practice_sessions enable row level security;
revoke all on public.daily_practice_sessions from anon, authenticated;

create or replace function public.get_daily_practice_challenge(p_subject text)
returns table (id uuid, chapter text, prompt text, options jsonb, difficulty text, is_answered boolean, selected_index integer, is_correct boolean)
language plpgsql security definer set search_path=public set row_security=off
as $function$
declare
  v_class text;
  v_role text;
  v_today date := (now() at time zone 'Asia/Kolkata')::date;
  v_locked_subject text;
begin
  select p.class_name,p.role into v_class,v_role
  from public.profiles p where p.id=auth.uid();

  if v_role <> 'student' then raise exception 'Daily challenge is available to students only.'; end if;
  if p_subject not in ('Science','Mathematics','Social Science','Hindi','English') then raise exception 'Invalid subject.'; end if;

  -- Restore a subject lock for students who already answered today before this update.
  insert into public.daily_practice_sessions(student_id,challenge_date,subject)
  select a.student_id,a.challenge_date,q.subject
  from public.daily_practice_answers a
  join public.question_bank q on q.id=a.question_id
  where a.student_id=auth.uid() and a.challenge_date=v_today
  group by a.student_id,a.challenge_date,q.subject
  order by count(*) desc
  limit 1
  on conflict (student_id,challenge_date) do nothing;

  -- First subject selected for today becomes the only subject for today.
  insert into public.daily_practice_sessions(student_id,challenge_date,subject)
  values(auth.uid(),v_today,p_subject)
  on conflict (student_id,challenge_date) do nothing;

  select s.subject into v_locked_subject
  from public.daily_practice_sessions s
  where s.student_id=auth.uid() and s.challenge_date=v_today;

  if v_locked_subject <> p_subject then
    raise exception 'You have already selected % for today. You can try another subject tomorrow.',v_locked_subject;
  end if;

  return query
  with daily_set as (
    select q.id,q.chapter,q.prompt,q.options,q.difficulty
    from public.question_bank q
    where q.class_name=v_class and q.subject=p_subject and q.is_published=true
    order by md5(q.id::text || v_today::text) limit 10
  )
  select d.id,d.chapter,d.prompt,d.options,d.difficulty,
    (a.id is not null),a.selected_index,a.is_correct
  from daily_set d
  left join public.daily_practice_answers a
    on a.question_id=d.id and a.student_id=auth.uid() and a.challenge_date=v_today
  order by md5(d.id::text || v_today::text);
end;
$function$;

create or replace function public.submit_daily_practice_answer(p_question_id uuid,p_selected_index integer)
returns table (is_correct boolean,correct_index integer,explanation text)
language plpgsql security definer set search_path=public set row_security=off
as $function$
declare
  v_class text;
  v_role text;
  v_today date := (now() at time zone 'Asia/Kolkata')::date;
  v_correct integer;
  v_explanation text;
  v_subject text;
  v_locked_subject text;
begin
  if p_selected_index is null or p_selected_index not between 0 and 3 then
    raise exception 'Please select one of the four options.';
  end if;

  select p.class_name,p.role into v_class,v_role
  from public.profiles p where p.id=auth.uid();

  if v_role <> 'student' then raise exception 'Only students can submit daily challenge answers.'; end if;

  select q.correct_index,q.explanation,q.subject into v_correct,v_explanation,v_subject
  from public.question_bank q
  where q.id=p_question_id and q.class_name=v_class and q.is_published=true
    and q.id in (
      select selected.id from public.question_bank selected
      where selected.class_name=v_class and selected.subject=q.subject and selected.is_published=true
      order by md5(selected.id::text || v_today::text) limit 10
    );

  if not found then raise exception 'This question is not part of today''s challenge.'; end if;

  select s.subject into v_locked_subject
  from public.daily_practice_sessions s
  where s.student_id=auth.uid() and s.challenge_date=v_today;

  if v_locked_subject is null or v_locked_subject <> v_subject then
    raise exception 'Your daily subject is not selected or does not match today''s challenge.';
  end if;

  insert into public.daily_practice_answers(student_id,challenge_date,question_id,selected_index,is_correct)
  values(auth.uid(),v_today,p_question_id,p_selected_index,v_correct=p_selected_index)
  on conflict(student_id,challenge_date,question_id) do nothing;

  if not found then raise exception 'You have already answered this question.'; end if;

  return query select (v_correct=p_selected_index),v_correct,v_explanation;
end;
$function$;

revoke all on function public.get_daily_practice_challenge(text) from public;
revoke all on function public.submit_daily_practice_answer(uuid,integer) from public;
grant execute on function public.get_daily_practice_challenge(text) to authenticated;
grant execute on function public.submit_daily_practice_answer(uuid,integer) to authenticated;

create or replace function public.get_daily_practice_subject()
returns text
language plpgsql security definer set search_path=public set row_security=off
as $function$
declare v_today date := (now() at time zone 'Asia/Kolkata')::date; v_subject text;
begin
  insert into public.daily_practice_sessions(student_id,challenge_date,subject)
  select a.student_id,a.challenge_date,q.subject
  from public.daily_practice_answers a
  join public.question_bank q on q.id=a.question_id
  where a.student_id=auth.uid() and a.challenge_date=v_today
  group by a.student_id,a.challenge_date,q.subject
  order by count(*) desc
  limit 1
  on conflict (student_id,challenge_date) do nothing;

  select s.subject into v_subject from public.daily_practice_sessions s
  where s.student_id=auth.uid() and s.challenge_date=v_today;
  return v_subject;
end;
$function$;
revoke all on function public.get_daily_practice_subject() from public;
grant execute on function public.get_daily_practice_subject() to authenticated;

notify pgrst,'reload schema';
