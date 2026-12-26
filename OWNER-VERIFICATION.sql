-- Run in Supabase SQL Editor for the DND-Foodstuff project.
-- This is read-only: it does not change users or permissions.
select
  u.id as auth_user_id,
  u.email,
  exists (
    select 1
    from public.admin_users a
    where a.user_id = u.id
  ) as is_admin
from auth.users u
where lower(u.email) = lower('usmanishola525@gmail.com');

-- Expected: one row and is_admin = true for the intended owner account.
-- If no row appears, the email is not registered in this project's Auth users.
-- If is_admin is false, do not try to bypass RLS; verify the correct Auth user first.
