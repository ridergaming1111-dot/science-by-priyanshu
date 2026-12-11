-- Phase 1: secure teacher access to participant names and own exam reports.
-- Run once in Supabase SQL Editor. Existing student data and scores are preserved.

create or replace function public.teacher_can_view_student_profile(p_student_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
set row_security = off
as $$
  select exists (
    select 1
    from public.test_attempts a
    join public.tests t on t.id = a.test_id
    where a.student_id = p_student_id
      and t.teacher_id = auth.uid()
  );
$$;

revoke all on function public.teacher_can_view_student_profile(uuid) from public;
grant execute on function public.teacher_can_view_student_profile(uuid) to authenticated;

-- Replace the recursive profile policy with a non-recursive helper check.
drop policy if exists "Teachers view students who attempted own tests" on public.profiles;
drop policy if exists "Users read own profile" on public.profiles;
drop policy if exists "Profiles visible to self and own test teachers" on public.profiles;
create policy "Profiles visible to self and own test teachers"
on public.profiles
for select
to authenticated
using (
  id = auth.uid()
  or public.teacher_can_view_student_profile(id)
);

-- Keep attempts private to the student and the teacher who owns that test.
drop policy if exists "Students view own attempts; teachers view attempts for own tests" on public.test_attempts;
create policy "Students view own attempts; teachers view attempts for own tests"
on public.test_attempts
for select
to authenticated
using (
  student_id = auth.uid()
  or exists (
    select 1
    from public.tests t
    where t.id = test_id
      and t.teacher_id = auth.uid()
  )
);

grant select on public.profiles to authenticated;
grant select on public.tests to authenticated;
grant select on public.test_attempts to authenticated;
