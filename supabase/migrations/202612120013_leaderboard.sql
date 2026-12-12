-- Class leaderboard: show each student's best submitted result from published tests.
create or replace function public.get_leaderboard(p_class text default null)
returns table(
  student_name text,
  class_name text,
  best_score numeric,
  best_percentage numeric,
  best_test_title text
)
language plpgsql
stable
security definer
set search_path = public
set row_security = off
as $function$
declare
  v_uid uuid := auth.uid();
  v_role text;
  v_class_name text;
begin
  if v_uid is null then
    raise exception 'Please sign in first.';
  end if;

  select p.role, p.class_name
    into v_role, v_class_name
  from public.profiles p
  where p.id = v_uid;

  if v_role is null then
    raise exception 'Profile not found.';
  end if;

  if v_role not in ('teacher', 'student') then
    raise exception 'Access denied.';
  end if;

  if v_role = 'student' and p_class is not null
     and p_class is distinct from v_class_name then
    raise exception 'You can only view your own class leaderboard.';
  end if;

  return query
  with ranked as (
    select
      p.full_name,
      p.class_name,
      a.score,
      a.total_marks,
      t.title,
      case
        when coalesce(a.total_marks, 0) > 0
          then (a.score / a.total_marks) * 100
        else 0
      end as percentage,
      row_number() over (
        partition by p.id
        order by
          case
            when coalesce(a.total_marks, 0) > 0
              then (a.score / a.total_marks)
            else 0
          end desc,
          a.score desc,
          a.submitted_at desc
      ) as rn
    from public.test_attempts a
    join public.tests t on t.id = a.test_id
    join public.profiles p on p.id = a.student_id
    where p.role = 'student'
      and a.status in ('submitted', 'auto_submitted')
      and t.status = 'published'
      and (
        (v_role = 'teacher' and (p_class is null or p.class_name = p_class))
        or
        (v_role = 'student'
          and p.class_name = v_class_name
          and (
            (t.class_id is null and t.class_name = v_class_name)
            or exists (
              select 1
              from public.class_members cm
              where cm.class_id = t.class_id
                and cm.student_id = p.id
            )
          )
        )
      )
  )
  select
    coalesce(r.full_name, 'Student')::text,
    r.class_name::text,
    r.score,
    r.percentage,
    r.title::text
  from ranked r
  where r.rn = 1
  order by r.percentage desc, r.score desc, r.full_name asc;
end;
$function$;

revoke all on function public.get_leaderboard(text) from public;
grant execute on function public.get_leaderboard(text) to authenticated;

notify pgrst, 'reload schema';
