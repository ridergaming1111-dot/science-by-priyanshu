-- In-app notifications for tests, study materials and results.
create table if not exists public.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  type text not null check (type in ('new_test','new_material','test_result','student_submission')),
  title text not null,
  message text not null,
  link_view text,
  related_id uuid,
  is_read boolean not null default false,
  created_at timestamptz not null default now()
);
create index if not exists notifications_user_created_idx on public.notifications(user_id,created_at desc);
create index if not exists notifications_user_unread_idx on public.notifications(user_id,is_read,created_at desc);
alter table public.notifications enable row level security;
drop policy if exists "Users read their own notifications" on public.notifications;
create policy "Users read their own notifications" on public.notifications for select to authenticated using(user_id=auth.uid());
drop policy if exists "Users update their own notifications" on public.notifications;
create policy "Users update their own notifications" on public.notifications for update to authenticated using(user_id=auth.uid()) with check(user_id=auth.uid());
drop policy if exists "Users delete their own notifications" on public.notifications;
create policy "Users delete their own notifications" on public.notifications for delete to authenticated using(user_id=auth.uid());

create or replace function public.notify_new_published_test()
returns trigger language plpgsql security definer set search_path=public set row_security=off
as $function$
declare v_teacher_name text;
begin
 if new.status<>'published' or (tg_op='UPDATE' and old.status='published') then return new; end if;
 select coalesce(p.full_name,'Your teacher') into v_teacher_name from public.profiles p where p.id=new.teacher_id;
 if new.class_id is not null then
  insert into public.notifications(user_id,type,title,message,link_view,related_id)
  select cm.student_id,'new_test','New test published',coalesce(new.title,'A new test')||' is now available in your classroom.','tests',new.id
  from public.class_members cm where cm.class_id=new.class_id;
 else
  insert into public.notifications(user_id,type,title,message,link_view,related_id)
  select p.id,'new_test','New test published',coalesce(new.title,'A new test')||' is now available for '||new.class_name||'.','tests',new.id
  from public.profiles p where p.role='student' and p.class_name=new.class_name;
 end if;
 return new;
end;
$function$;
drop trigger if exists trg_notify_new_published_test on public.tests;
create trigger trg_notify_new_published_test after insert or update of status on public.tests
for each row execute function public.notify_new_published_test();

create or replace function public.notify_new_study_material()
returns trigger language plpgsql security definer set search_path=public set row_security=off
as $function$
begin
 insert into public.notifications(user_id,type,title,message,link_view,related_id)
 select p.id,'new_material','New study material added',new.title||' has been added under '||new.category||'.','study-material',new.id
 from public.profiles p where p.role='student' and p.class_name=new.class_name;
 return new;
end;
$function$;
drop trigger if exists trg_notify_new_study_material on public.study_materials;
create trigger trg_notify_new_study_material after insert on public.study_materials
for each row execute function public.notify_new_study_material();

create or replace function public.notify_test_result()
returns trigger language plpgsql security definer set search_path=public set row_security=off
as $function$
declare v_title text; v_teacher uuid; v_student_name text; v_pct numeric;
begin
 if new.status not in ('submitted','auto_submitted') then return new; end if;
 select t.title,t.teacher_id into v_title,v_teacher from public.tests t where t.id=new.test_id;
 select coalesce(p.full_name,'Student') into v_student_name from public.profiles p where p.id=new.student_id;
 v_pct:=case when coalesce(new.total_marks,0)>0 then round((new.score/new.total_marks)*100,1) else 0 end;
 insert into public.notifications(user_id,type,title,message,link_view,related_id)
 values(new.student_id,'test_result','Test result available','Your result for '||coalesce(v_title,'the test')||' is '||coalesce(new.score,0)::text||'/'||coalesce(new.total_marks,0)::text||' ('||v_pct::text||'%).','results',new.id);
 if v_teacher is not null then
  insert into public.notifications(user_id,type,title,message,link_view,related_id)
  values(v_teacher,'student_submission','Student submitted a test',v_student_name||' submitted '||coalesce(v_title,'a test')||'. Score: '||coalesce(new.score,0)::text||'/'||coalesce(new.total_marks,0)::text||'.','test-report',new.test_id);
 end if;
 return new;
end;
$function$;
drop trigger if exists trg_notify_test_result on public.test_attempts;
create trigger trg_notify_test_result after insert on public.test_attempts
for each row execute function public.notify_test_result();

grant select,update,delete on public.notifications to authenticated;
notify pgrst,'reload schema';
