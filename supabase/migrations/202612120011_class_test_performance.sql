create or replace function public.get_class_test_performance(p_test_id uuid)
returns table(student_id uuid,student_name text,attempt_count bigint,best_score numeric,total_marks numeric)
language plpgsql
security definer
set search_path=public
as $function$
declare
 v_uid uuid:=auth.uid();
 v_role text;
 v_class_id uuid;
begin
 if v_uid is null then raise exception 'Please sign in first.'; end if;
 select p.role into v_role from public.profiles p where p.id=v_uid;
 select t.class_id into v_class_id from public.tests t where t.id=p_test_id;
 if v_class_id is null then raise exception 'This test is not assigned to a classroom.'; end if;

 if v_role='teacher' then
  if not exists(select 1 from public.tests t where t.id=p_test_id and t.teacher_id=v_uid) then
   raise exception 'You can only view your own test reports.';
  end if;
 elsif v_role='student' then
  if not public.student_can_access_test(p_test_id) then
   raise exception 'This examination is not available for your classroom.';
  end if;
 else
  raise exception 'Access denied.';
 end if;

 return query
 select cm.student_id,coalesce(p.full_name,'Student')::text,
   count(a.id)::bigint,
   (select aa.score from public.test_attempts aa
     where aa.test_id=p_test_id and aa.student_id=cm.student_id
       and aa.status in ('submitted','auto_submitted')
     order by case when coalesce(aa.total_marks,0)>0 then aa.score/aa.total_marks else 0 end desc,
       aa.submitted_at desc limit 1),
   (select aa.total_marks from public.test_attempts aa
     where aa.test_id=p_test_id and aa.student_id=cm.student_id
       and aa.status in ('submitted','auto_submitted')
     order by case when coalesce(aa.total_marks,0)>0 then aa.score/aa.total_marks else 0 end desc,
       aa.submitted_at desc limit 1)
 from public.class_members cm
 join public.profiles p on p.id=cm.student_id
 left join public.test_attempts a on a.test_id=p_test_id and a.student_id=cm.student_id
   and a.status in ('submitted','auto_submitted')
 where cm.class_id=v_class_id
 group by cm.student_id,p.full_name
 order by coalesce((select max(aa.score/ nullif(aa.total_marks,0)) from public.test_attempts aa
   where aa.test_id=p_test_id and aa.student_id=cm.student_id
   and aa.status in ('submitted','auto_submitted')),0) desc,p.full_name;
end;
$function$;
revoke all on function public.get_class_test_performance(uuid) from public;
grant execute on function public.get_class_test_performance(uuid) to authenticated;
notify pgrst, 'reload schema';
