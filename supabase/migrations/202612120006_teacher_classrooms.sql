-- Teacher classroom system: private six-digit join codes and role-based class roster.
-- Run this migration in Supabase SQL Editor after the existing teacher/report migrations.

create table if not exists public.teacher_classes (
  id uuid primary key default gen_random_uuid(),
  teacher_id uuid not null unique references public.profiles(id) on delete cascade,
  class_name text not null default 'My Class' check (char_length(trim(class_name)) between 2 and 60),
  join_code text not null unique check (join_code ~ '^[0-9]{6}$'),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.class_members (
  id uuid primary key default gen_random_uuid(),
  class_id uuid not null references public.teacher_classes(id) on delete cascade,
  student_id uuid not null unique references public.profiles(id) on delete cascade,
  joined_at timestamptz not null default now(),
  unique(class_id, student_id)
);

create index if not exists class_members_class_idx on public.class_members(class_id, joined_at);
alter table public.teacher_classes enable row level security;
alter table public.class_members enable row level security;

create or replace function public.generate_class_join_code()
returns text
language plpgsql
security definer
set search_path = public
as $$
declare v_code text;
begin
  loop
    v_code := lpad((floor(random() * 1000000))::bigint::text, 6, '0');
    exit when not exists (select 1 from public.teacher_classes where join_code = v_code);
  end loop;
  return v_code;
end;
$$;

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
  on conflict (teacher_id) do update
    set class_name = excluded.class_name, updated_at = now();
  return query select * from public.teacher_classes where teacher_id = v_uid;
end;
$$;

create or replace function public.rotate_teacher_class_code()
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
    where teacher_id = v_uid and is_active = true
    returning join_code into v_code;
  if v_code is null then raise exception 'Create your classroom first.'; end if;
  return v_code;
end;
$$;

create or replace function public.join_teacher_class(p_code text)
returns table(class_id uuid, class_name text, teacher_name text, joined_at timestamptz)
language plpgsql
security definer
set search_path = public
as $$
declare v_uid uuid := auth.uid(); v_class public.teacher_classes%rowtype;
begin
  if v_uid is null then raise exception 'Please sign in first.'; end if;
  if not exists (select 1 from public.profiles p where p.id = v_uid and p.role = 'student') then
    raise exception 'Only student accounts can join a teacher classroom.';
  end if;
  select * into v_class from public.teacher_classes
    where join_code = trim(p_code) and is_active = true;
  if not found then raise exception 'Invalid or inactive class code.'; end if;
  if exists (select 1 from public.class_members m where m.student_id = v_uid and m.class_id <> v_class.id) then
    raise exception 'You are already a member of another teacher class. Ask your teacher to remove you first.';
  end if;
  insert into public.class_members(class_id, student_id)
  values (v_class.id, v_uid)
  on conflict (student_id) do nothing;
  return query
    select v_class.id, v_class.class_name, p.full_name, m.joined_at
    from public.class_members m
    join public.profiles p on p.id = v_class.teacher_id
    where m.class_id = v_class.id and m.student_id = v_uid;
end;
$$;

create or replace function public.is_class_member_or_teacher(p_class_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
set row_security = off
as $function$
  select exists (
    select 1 from public.teacher_classes tc
    where tc.id = p_class_id
      and (
        tc.teacher_id = auth.uid()
        or exists (
          select 1 from public.class_members m
          where m.class_id = tc.id and m.student_id = auth.uid()
        )
      )
  );
$function$;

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
    or public.teacher_can_view_student_profile(p_profile_id);
$$;

drop policy if exists "Profiles visible to self and own test teachers" on public.profiles;
create policy "Profiles visible to self and classroom members"
on public.profiles for select to authenticated
using (public.can_view_class_profile(id));

drop policy if exists "Teachers manage own classroom" on public.teacher_classes;
create policy "Teachers manage own classroom"
on public.teacher_classes for all to authenticated
using (teacher_id = auth.uid())
with check (
  teacher_id = auth.uid()
  and exists (select 1 from public.profiles p where p.id = auth.uid() and p.role = 'teacher')
);

drop policy if exists "Class members and teacher view classroom" on public.teacher_classes;
create policy "Class members and teacher view classroom"
on public.teacher_classes for select to authenticated
using (public.is_class_member_or_teacher(id));

drop policy if exists "Members and teacher view roster" on public.class_members;
create policy "Members and teacher view roster"
on public.class_members for select to authenticated
using (
  student_id = auth.uid()
  or public.is_class_member_or_teacher(class_id)
);

drop policy if exists "Teacher removes classroom members" on public.class_members;
create policy "Teacher removes classroom members"
on public.class_members for delete to authenticated
using (exists (select 1 from public.teacher_classes tc where tc.id = class_id and tc.teacher_id = auth.uid()));

revoke all on function public.generate_class_join_code() from public;
revoke all on function public.create_teacher_class(text) from public;
revoke all on function public.rotate_teacher_class_code() from public;
revoke all on function public.join_teacher_class(text) from public;
revoke all on function public.can_view_class_profile(uuid) from public;
revoke all on function public.is_class_member_or_teacher(uuid) from public;
grant execute on function public.create_teacher_class(text) to authenticated;
grant execute on function public.rotate_teacher_class_code() to authenticated;
grant execute on function public.join_teacher_class(text) to authenticated;
grant execute on function public.can_view_class_profile(uuid) to authenticated;
grant execute on function public.is_class_member_or_teacher(uuid) to authenticated;
grant select on public.teacher_classes, public.class_members to authenticated;
grant delete on public.class_members to authenticated;
