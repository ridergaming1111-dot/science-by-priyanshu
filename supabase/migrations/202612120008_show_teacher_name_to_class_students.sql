-- Allow a student to see the teacher profile for the classroom they joined.
create or replace function public.can_view_class_profile(p_profile_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
set row_security = off
as $$
  select p_profile_id = auth.uid()
    or exists (
      select 1
      from public.class_members target_member
      join public.teacher_classes tc on tc.id = target_member.class_id
      where target_member.student_id = p_profile_id
        and (
          tc.teacher_id = auth.uid()
          or exists (
            select 1 from public.class_members viewer_member
            where viewer_member.class_id = tc.id
              and viewer_member.student_id = auth.uid()
          )
        )
    )
    or exists (
      select 1
      from public.teacher_classes tc
      join public.class_members m on m.class_id = tc.id
      where tc.teacher_id = p_profile_id
        and m.student_id = auth.uid()
    )
    or public.teacher_can_view_student_profile(p_profile_id);
$$;

revoke all on function public.can_view_class_profile(uuid) from public;
grant execute on function public.can_view_class_profile(uuid) to authenticated;
