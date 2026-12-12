-- Ensure notifications are created when an attempt is completed by UPDATE.
-- The app creates an in-progress attempt first, then updates its status on submission.
create or replace function public.notify_test_result()
returns trigger
language plpgsql
security definer
set search_path=public
set row_security=off
as $function$
declare
  v_title text;
  v_teacher uuid;
  v_student_name text;
  v_pct numeric;
begin
  if new.status not in ('submitted','auto_submitted') then
    return new;
  end if;

  -- Avoid duplicate notices if an already-submitted attempt is edited later.
  if tg_op='UPDATE' and old.status in ('submitted','auto_submitted') then
    return new;
  end if;

  select t.title,t.teacher_id
    into v_title,v_teacher
  from public.tests t
  where t.id=new.test_id;

  select coalesce(p.full_name,'Student')
    into v_student_name
  from public.profiles p
  where p.id=new.student_id;

  v_pct:=case
    when coalesce(new.total_marks,0)>0
      then round((new.score/new.total_marks)*100,1)
    else 0
  end;

  insert into public.notifications(user_id,type,title,message,link_view,related_id)
  values(
    new.student_id,
    'test_result',
    'Test result available',
    'Your result for '||coalesce(v_title,'the test')||' is '||
      coalesce(new.score,0)::text||'/'||coalesce(new.total_marks,0)::text||
      ' ('||v_pct::text||'%).',
    'results',
    new.id
  );

  if v_teacher is not null then
    insert into public.notifications(user_id,type,title,message,link_view,related_id)
    values(
      v_teacher,
      'student_submission',
      'Student submitted a test',
      v_student_name||' submitted '||coalesce(v_title,'a test')||
        '. Score: '||coalesce(new.score,0)::text||'/'||
        coalesce(new.total_marks,0)::text||'.',
      'test-report',
      new.test_id
    );
  end if;

  return new;
end;
$function$;

drop trigger if exists trg_notify_test_result on public.test_attempts;
create trigger trg_notify_test_result
after insert or update of status on public.test_attempts
for each row
execute function public.notify_test_result();

notify pgrst,'reload schema';
