-- Schedule examinations for a future date and time.
alter table public.tests
  add column if not exists scheduled_at timestamptz;

create index if not exists tests_scheduled_at_idx
  on public.tests(scheduled_at)
  where scheduled_at is not null;

-- Enforce the schedule on the server so students cannot start early by using a direct request.
create or replace function public.student_can_access_test(p_test_id uuid)
returns boolean
language sql
stable
security definer
set search_path=public
set row_security=off
as $function$
  select exists (
    select 1
    from public.tests t
    join public.profiles p on p.id=auth.uid()
    where t.id=p_test_id
      and t.status='published'
      and (t.scheduled_at is null or t.scheduled_at <= now())
      and p.role='student'
      and (
        (t.class_id is not null and exists (
          select 1 from public.class_members m
          where m.class_id=t.class_id and m.student_id=p.id
        ))
        or (t.class_id is null and t.class_name=p.class_name)
      )
  );
$function$;

revoke all on function public.student_can_access_test(uuid) from public;
grant execute on function public.student_can_access_test(uuid) to authenticated;

-- Hide future tests from student queries until their scheduled time.
drop policy if exists "Students view assigned classroom tests; teachers view own" on public.tests;
create policy "Students view assigned classroom tests; teachers view own"
on public.tests for select to authenticated
using (
  teacher_id=auth.uid()
  or (
    status='published'
    and (scheduled_at is null or scheduled_at <= now())
    and (
      (class_id is not null and exists (
        select 1 from public.class_members m
        where m.class_id=tests.class_id and m.student_id=auth.uid()
      ))
      or (
        class_id is null
        and class_name=(
          select p.class_name from public.profiles p
          where p.id=auth.uid() and p.role='student'
        )
      )
    )
  )
);

-- Do not send a "new test" notification before a scheduled test opens.
create or replace function public.notify_new_published_test()
returns trigger
language plpgsql
security definer
set search_path=public
set row_security=off
as $function$
begin
  if new.status<>'published'
    or (tg_op='UPDATE' and old.status='published')
    or (new.scheduled_at is not null and new.scheduled_at > now()) then
    return new;
  end if;

  if new.class_id is not null then
    insert into public.notifications(user_id,type,title,message,link_view,related_id)
    select cm.student_id,'new_test','New test published',
      coalesce(new.title,'A new test')||' is now available in your classroom.',
      'tests',new.id
    from public.class_members cm
    where cm.class_id=new.class_id;
  else
    insert into public.notifications(user_id,type,title,message,link_view,related_id)
    select p.id,'new_test','New test published',
      coalesce(new.title,'A new test')||' is now available for '||new.class_name||'.',
      'tests',new.id
    from public.profiles p
    where p.role='student' and p.class_name=new.class_name;
  end if;
  return new;
end;
$function$;

notify pgrst,'reload schema';
