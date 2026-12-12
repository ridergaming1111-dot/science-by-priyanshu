-- Classmates and teachers can view only aggregate attempt counts and best scores.
-- No answers, selected options, or individual attempt history are exposed.
alter table public.tests
  add column if not exists class_id uuid
  references public.teacher_classes(id) on delete restrict;

create or replace function public.get_class_performance(p_class_id uuid)
returns table(
  student_id uuid,
  student_name text,
  total_attempts bigint,
  best_score numeric,
  best_total_marks numeric,
  best_test_title text,
  best_percentage numeric
)
language plpgsql
stable
security definer
set search_path = public
set row_security = off
as $function$
begin
  if auth.uid() is null then
    raise exception 'Please sign in first.';
  end if;

  if not public.is_class_member_or_teacher(p_class_id) then
    raise exception 'You are not a member of this classroom.';
  end if;

  return query
  with enrolled as (
    select m.student_id, p.full_name
    from public.class_members m
    join public.profiles p on p.id = m.student_id
    where m.class_id = p_class_id
      and p.role = 'student'
  ),
  ranked_attempts as (
    select
      a.student_id,
      count(*) over (partition by a.student_id) as attempt_count,
      a.score,
      a.total_marks,
      t.title as test_title,
      case when coalesce(a.total_marks, 0) > 0
        then (a.score / a.total_marks) * 100
        else 0 end as percentage,
      row_number() over (
        partition by a.student_id
        order by
          case when coalesce(a.total_marks, 0) > 0
            then a.score / a.total_marks else 0 end desc,
          a.score desc,
          a.submitted_at desc
      ) as rn
    from public.test_attempts a
    join public.tests t on t.id = a.test_id
    where t.class_id = p_class_id
      and t.status = 'published'
      and a.status in ('submitted', 'auto_submitted')
  )
  select
    e.student_id,
    coalesce(e.full_name, 'Student')::text,
    coalesce(r.attempt_count, 0)::bigint,
    r.score,
    r.total_marks,
    r.test_title,
    r.percentage
  from enrolled e
  left join ranked_attempts r
    on r.student_id = e.student_id and r.rn = 1
  order by
    coalesce(r.percentage, -1) desc,
    coalesce(r.attempt_count, 0) desc,
    e.full_name asc;
end;
$function$;

revoke all on function public.get_class_performance(uuid) from public;
grant execute on function public.get_class_performance(uuid) to authenticated;

notify pgrst, 'reload schema';
