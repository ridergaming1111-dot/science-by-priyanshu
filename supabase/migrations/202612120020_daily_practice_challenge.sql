-- Daily Practice Challenge: a fixed set of up to 10 questions per subject/day.
create table if not exists public.daily_practice_answers (
  id uuid primary key default gen_random_uuid(),
  student_id uuid not null references public.profiles(id) on delete cascade,
  challenge_date date not null default (now() at time zone 'Asia/Kolkata')::date,
  question_id uuid not null references public.question_bank(id) on delete cascade,
  selected_index integer not null check (selected_index between 0 and 3),
  is_correct boolean not null,
  answered_at timestamptz not null default now(),
  unique (student_id, challenge_date, question_id)
);
create index if not exists daily_practice_student_date_idx on public.daily_practice_answers(student_id, challenge_date desc);
alter table public.daily_practice_answers enable row level security;
revoke all on public.daily_practice_answers from anon, authenticated;
grant select, insert on public.daily_practice_answers to authenticated;

create or replace function public.get_daily_practice_challenge(p_subject text)
returns table (id uuid, chapter text, prompt text, options jsonb, difficulty text, is_answered boolean, selected_index integer, is_correct boolean)
language plpgsql stable security definer set search_path = public set row_security = off
as $function$
declare v_class text; v_role text; v_today date := (now() at time zone 'Asia/Kolkata')::date;
begin
  select p.class_name,p.role into v_class,v_role from public.profiles p where p.id=auth.uid();
  if v_role <> 'student' then raise exception 'Daily challenge is available to students only.'; end if;
  if p_subject not in ('Science','Mathematics','Social Science','Hindi','English') then raise exception 'Invalid subject.'; end if;
  return query
  with daily_set as (
    select q.id,q.chapter,q.prompt,q.options,q.difficulty from public.question_bank q
    where q.class_name=v_class and q.subject=p_subject and q.is_published=true
    order by md5(q.id::text || v_today::text) limit 10
  )
  select d.id,d.chapter,d.prompt,d.options,d.difficulty,(a.id is not null),a.selected_index,a.is_correct
  from daily_set d left join public.daily_practice_answers a
    on a.question_id=d.id and a.student_id=auth.uid() and a.challenge_date=v_today
  order by md5(d.id::text || v_today::text);
end;
$function$;

create or replace function public.submit_daily_practice_answer(p_question_id uuid,p_selected_index integer)
returns table (is_correct boolean,correct_index integer,explanation text)
language plpgsql security definer set search_path=public set row_security=off
as $function$
declare v_class text; v_role text; v_today date := (now() at time zone 'Asia/Kolkata')::date; v_correct integer; v_explanation text;
begin
  if p_selected_index is null or p_selected_index not between 0 and 3 then raise exception 'Please select one of the four options.'; end if;
  select p.class_name,p.role into v_class,v_role from public.profiles p where p.id=auth.uid();
  if v_role <> 'student' then raise exception 'Only students can submit daily challenge answers.'; end if;
  select q.correct_index,q.explanation into v_correct,v_explanation
  from public.question_bank q
  where q.id=p_question_id and q.class_name=v_class and q.is_published=true
    and q.id in (
      select selected.id from public.question_bank selected
      where selected.class_name=v_class and selected.subject=q.subject and selected.is_published=true
      order by md5(selected.id::text || v_today::text) limit 10
    );
  if not found then raise exception 'This question is not part of today''s challenge.'; end if;
  insert into public.daily_practice_answers(student_id,challenge_date,question_id,selected_index,is_correct)
  values(auth.uid(),v_today,p_question_id,p_selected_index,v_correct=p_selected_index)
  on conflict(student_id,challenge_date,question_id) do nothing;
  if not found then raise exception 'You have already answered this question.'; end if;
  return query select (v_correct=p_selected_index),v_correct,v_explanation;
end;
$function$;

create or replace function public.get_daily_practice_stats(p_subject text)
returns table (today_answered integer,today_correct integer,today_total integer,streak_days integer)
language plpgsql stable security definer set search_path=public set row_security=off
as $function$
declare v_class text; v_role text; v_today date := (now() at time zone 'Asia/Kolkata')::date; v_cursor date; v_streak integer:=0;
begin
  select p.class_name,p.role into v_class,v_role from public.profiles p where p.id=auth.uid();
  if v_role <> 'student' then raise exception 'Daily challenge stats are available to students only.'; end if;
  if p_subject not in ('Science','Mathematics','Social Science','Hindi','English') then raise exception 'Invalid subject.'; end if;
  select count(a.id)::integer,count(a.id) filter(where a.is_correct)::integer
  into today_answered,today_correct
  from public.daily_practice_answers a join public.question_bank q on q.id=a.question_id
  where a.student_id=auth.uid() and a.challenge_date=v_today and q.class_name=v_class and q.subject=p_subject;
  select least(count(*)::integer,10) into today_total from public.question_bank q
  where q.class_name=v_class and q.subject=p_subject and q.is_published=true;
  v_cursor:=case when exists(select 1 from public.daily_practice_answers a where a.student_id=auth.uid() and a.challenge_date=v_today)
    then v_today else v_today-1 end;
  while exists(select 1 from public.daily_practice_answers a where a.student_id=auth.uid() and a.challenge_date=v_cursor) loop
    v_streak:=v_streak+1; v_cursor:=v_cursor-1;
  end loop;
  streak_days:=v_streak; return next;
end;
$function$;

revoke all on function public.get_daily_practice_challenge(text) from public;
revoke all on function public.submit_daily_practice_answer(uuid,integer) from public;
revoke all on function public.get_daily_practice_stats(text) from public;
grant execute on function public.get_daily_practice_challenge(text) to authenticated;
grant execute on function public.submit_daily_practice_answer(uuid,integer) to authenticated;
grant execute on function public.get_daily_practice_stats(text) to authenticated;
notify pgrst,'reload schema';
