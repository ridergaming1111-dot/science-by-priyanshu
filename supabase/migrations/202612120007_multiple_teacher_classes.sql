-- Enable multiple classrooms per teacher and make code rotation class-specific.
alter table public.teacher_classes drop constraint if exists teacher_classes_teacher_id_key;
create index if not exists teacher_classes_teacher_idx on public.teacher_classes(teacher_id, created_at);

create or replace function public.create_teacher_class(p_class_name text default 'My Class')
returns setof public.teacher_classes
language plpgsql
security definer
set search_path = public
as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null or not exists (
    select 1 from public.profiles p where p.id = v_uid and p.role = 'teacher'
  ) then raise exception 'Only teacher accounts can create a classroom.'; end if;
  if char_length(trim(coalesce(p_class_name,''))) not between 2 and 60 then
    raise exception 'Class name must be between 2 and 60 characters.';
  end if;
  insert into public.teacher_classes(teacher_id, class_name, join_code)
  values (v_uid, trim(p_class_name), public.generate_class_join_code())
  returning *;
  return query select * from public.teacher_classes
    where teacher_id = v_uid and class_name = trim(p_class_name)
    order by created_at desc limit 1;
end;
$$;

create or replace function public.rotate_teacher_class_code(p_class_id uuid)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare v_uid uuid := auth.uid(); v_code text;
begin
  if v_uid is null or not exists (
    select 1 from public.profiles p where p.id = v_uid and p.role = 'teacher'
  ) then raise exception 'Only teachers can reset a classroom code.'; end if;
  update public.teacher_classes
    set join_code = public.generate_class_join_code(), updated_at = now()
    where id = p_class_id and teacher_id = v_uid and is_active = true
    returning join_code into v_code;
  if v_code is null then raise exception 'Classroom not found or inactive.'; end if;
  return v_code;
end;
$$;

revoke all on function public.create_teacher_class(text) from public;
revoke all on function public.rotate_teacher_class_code(uuid) from public;
grant execute on function public.create_teacher_class(text) to authenticated;
grant execute on function public.rotate_teacher_class_code(uuid) to authenticated;
