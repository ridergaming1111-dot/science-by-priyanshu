-- Repair recursive RLS on profiles that prevents teacher login from reading its own role.
-- The old policy queried test_attempts -> tests -> profiles, causing an RLS policy cycle.
drop policy if exists "Teachers view students who attempted own tests" on public.profiles;
drop policy if exists "Users read own profile" on public.profiles;
create policy "Users read own profile"
on public.profiles for select
to authenticated
using (id = auth.uid());

-- Ensure an authenticated user can read/update only their own profile row.
drop policy if exists "Users update own profile" on public.profiles;
create policy "Users update own profile"
on public.profiles for update
to authenticated
using (id = auth.uid())
with check (id = auth.uid());
