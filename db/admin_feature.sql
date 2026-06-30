-- =====================================================================
-- Star Learner — Admin role (applied to the Supabase `star-learner` project)
--
-- This file records the DDL for the admin feature so the database schema is
-- version-controlled alongside the app. It was applied via Supabase
-- migrations; re-running it is idempotent.
--
-- Model: every account is a "parent" who sees only their own children (RLS).
-- An admin is any auth user listed in public.admins; admins can read every
-- family's data through the admin_overview() RPC and an extra RLS policy.
-- =====================================================================

-- 1) Which auth users are admins.
create table if not exists public.admins (
  user_id uuid primary key references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);

alter table public.admins enable row level security;

-- An authenticated user may read only their own admin row (so the client can
-- ask "am I an admin?"). Writes are never exposed to clients.
drop policy if exists "read own admin row" on public.admins;
create policy "read own admin row" on public.admins
  for select to authenticated
  using (auth.uid() = user_id);

-- 2) is_admin(): SECURITY DEFINER so it can read public.admins regardless of
--    RLS (no recursion). Used by the client and by the RLS policy below.
create or replace function public.is_admin()
returns boolean
language sql
security definer
set search_path = ''
stable
as $$
  select exists (select 1 from public.admins a where a.user_id = auth.uid());
$$;

-- Only signed-in users may call it (anon/public revoked to avoid exposing it
-- on the public API). authenticated is required for both the client check and
-- evaluation of the RLS policy below.
revoke execute on function public.is_admin() from public, anon;
grant execute on function public.is_admin() to authenticated;

-- 3) Admins can read every child profile (OR'd with the existing
--    "own profiles" select policy).
drop policy if exists "admins read all profiles" on public.child_profiles;
create policy "admins read all profiles" on public.child_profiles
  for select to authenticated
  using (public.is_admin());

-- 4) admin_overview(): one call returns every parent account and their
--    children's progress. Internally guarded so only admins get data.
create or replace function public.admin_overview()
returns jsonb
language plpgsql
security definer
set search_path = ''
stable
as $$
begin
  if not public.is_admin() then
    raise exception 'not authorized';
  end if;
  return (
    select coalesce(jsonb_agg(fam order by created_at), '[]'::jsonb)
    from (
      select u.created_at,
        jsonb_build_object(
          'user_id', u.id,
          'email', u.email,
          'created_at', u.created_at,
          'children', coalesce((
            select jsonb_agg(jsonb_build_object(
              'id', c.id,
              'name', c.name,
              'avatar', c.avatar,
              'stars', coalesce((c.state->>'stars')::int, 0),
              'totalLessons', coalesce((c.state->>'totalLessons')::int, 0),
              'streak', coalesce((c.state->>'streak')::int, 0),
              'levels', c.state->'levels',
              'updated_at', c.updated_at
            ) order by c.created_at)
            from public.child_profiles c where c.user_id = u.id
          ), '[]'::jsonb)
        ) as fam
      from auth.users u
    ) t
  );
end;
$$;

revoke execute on function public.admin_overview() from public, anon;
grant execute on function public.admin_overview() to authenticated;

-- 5) Grant admin to a user by email (re-run for each admin you want).
-- insert into public.admins (user_id)
-- select id from auth.users where email = 'admin@example.com'
-- on conflict (user_id) do nothing;
