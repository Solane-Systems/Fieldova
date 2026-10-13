-- ============================================================================
-- Fieldova Systems — Management / Employee roles migration
--
-- Adds real, database-enforced role-based access: Management accounts keep
-- full access everywhere; Employee accounts can see projects (minus cost /
-- profit fields), customers, tasks, notes, documents and the calendar, but
-- cannot see Financials, Estimates/Change Orders, Billing, Reports, or
-- manage Settings/Team.
--
-- This is ADDITIVE and designed to be safe to run on a project already in
-- use: every auth account that already exists before you run this keeps
-- full Management access automatically (see step 6). Only brand-new
-- sign-ups *after* this migration go through the new invite-gated flow.
--
-- Run this once in the Supabase Dashboard: SQL Editor -> New Query -> paste
-- -> Run.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. New columns on employees
--    (employees.role already exists and holds a free-text JOB TITLE like
--    "Project Manager" or "Foreman" — do not confuse it with access_role,
--    which is the new access-control field.)
-- ----------------------------------------------------------------------------

alter table public.employees add column if not exists access_role text not null default 'employee';

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'employees_access_role_check') then
    alter table public.employees
      add constraint employees_access_role_check check (access_role in ('management', 'employee'));
  end if;
end $$;

alter table public.employees add column if not exists user_id uuid references auth.users(id) on delete set null;

create unique index if not exists employees_user_id_unique on public.employees(user_id) where user_id is not null;
create index if not exists employees_email_lower_idx on public.employees (lower(email));

-- ----------------------------------------------------------------------------
-- 2. Helper functions — security definer so they can read `employees`
--    without recursing into the RLS policies that call them.
-- ----------------------------------------------------------------------------

create or replace function public.is_linked_employee()
returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.employees e where e.user_id = auth.uid());
$$;

create or replace function public.is_management()
returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.employees e where e.user_id = auth.uid() and e.access_role = 'management');
$$;

revoke all on function public.is_linked_employee() from public;
revoke all on function public.is_management() from public;
grant execute on function public.is_linked_employee() to authenticated;
grant execute on function public.is_management() to authenticated;

-- ----------------------------------------------------------------------------
-- 3. employees RLS — replaces the old "any authenticated user" policy
-- ----------------------------------------------------------------------------

drop policy if exists employees_authenticated_all on public.employees;
drop policy if exists employees_select on public.employees;
drop policy if exists employees_self_link on public.employees;
drop policy if exists employees_management_all on public.employees;
drop policy if exists employees_bootstrap_insert on public.employees;

-- Read: your own row, a row still waiting to be claimed by your email, or
-- (once you're linked) the whole directory.
create policy employees_select on public.employees for select using (
  user_id = auth.uid()
  or lower(email) = lower(coalesce(auth.jwt() ->> 'email', ''))
  or public.is_linked_employee()
);

-- Self-link: claim an unclaimed row that Management created with your email.
create policy employees_self_link on public.employees for update using (
  user_id is null and lower(email) = lower(coalesce(auth.jwt() ->> 'email', ''))
) with check (
  user_id = auth.uid()
);

-- Bootstrap: if the directory is completely empty, the first person to sign
-- in becomes Management (there's no one else yet to invite them).
create policy employees_bootstrap_insert on public.employees for insert with check (
  not exists (select 1 from public.employees)
  and user_id = auth.uid()
  and access_role = 'management'
);

-- Management can fully manage the directory.
create policy employees_management_all on public.employees for all using (
  public.is_management()
) with check (
  public.is_management()
);

-- ----------------------------------------------------------------------------
-- 4. Other tables — restrictive, role-aware RLS
-- ----------------------------------------------------------------------------

do $$
declare
  t text;
begin
  for t in select unnest(array[
    'departments','statuses','customers','projects','project_phases',
    'project_billing_plans','billing_plan_templates','tasks','notes','documents',
    'activity_log','project_estimate_items'
  ])
  loop
    execute format('drop policy if exists %I on public.%I;', t || '_authenticated_all', t);
  end loop;
end $$;

-- Reference data + customers: any linked user can read; only Management writes.
create policy departments_read on public.departments for select using (public.is_linked_employee());
create policy departments_write on public.departments for insert with check (public.is_management());
create policy departments_update on public.departments for update using (public.is_management()) with check (public.is_management());
create policy departments_delete on public.departments for delete using (public.is_management());

create policy statuses_read on public.statuses for select using (public.is_linked_employee());
create policy statuses_write on public.statuses for insert with check (public.is_management());
create policy statuses_update on public.statuses for update using (public.is_management()) with check (public.is_management());
create policy statuses_delete on public.statuses for delete using (public.is_management());

create policy customers_all on public.customers for all using (public.is_linked_employee()) with check (public.is_linked_employee());

-- Projects: base table (all columns, including financials) is Management-only.
-- Employees read projects through the get_projects_safe() function instead
-- (see step 5), and update status through update_project_status().
create policy projects_management_all on public.projects for all using (public.is_management()) with check (public.is_management());

-- Phases carry no financial data: linked users can read; Management plans them.
create policy project_phases_read on public.project_phases for select using (public.is_linked_employee());
create policy project_phases_write on public.project_phases for insert with check (public.is_management());
create policy project_phases_update on public.project_phases for update using (public.is_management()) with check (public.is_management());
create policy project_phases_delete on public.project_phases for delete using (public.is_management());

-- Money-related tables: Management only, no employee access at all.
create policy project_billing_plans_management on public.project_billing_plans for all using (public.is_management()) with check (public.is_management());
create policy billing_plan_templates_management on public.billing_plan_templates for all using (public.is_management()) with check (public.is_management());
create policy project_estimate_items_management on public.project_estimate_items for all using (public.is_management()) with check (public.is_management());

-- Day-to-day field work: both roles, full access. No financial content here.
create policy tasks_all on public.tasks for all using (public.is_linked_employee()) with check (public.is_linked_employee());
create policy notes_all on public.notes for all using (public.is_linked_employee()) with check (public.is_linked_employee());
create policy documents_all on public.documents for all using (public.is_linked_employee()) with check (public.is_linked_employee());

-- Activity log: append-only for linked users (no update/delete policy, so
-- entries can't be altered once written).
create policy activity_log_read on public.activity_log for select using (public.is_linked_employee());
create policy activity_log_insert on public.activity_log for insert with check (public.is_linked_employee());

-- ----------------------------------------------------------------------------
-- 5. Employee-safe project reads + a narrow, non-financial status-change RPC
-- ----------------------------------------------------------------------------

create or replace function public.get_projects_safe()
returns table (
  id uuid, project_code text, project_name text, customer_id uuid, project_manager_id uuid,
  status text, po_number text, reference text, description text, start_date date,
  target_completion_date date, actual_completion_date date, next_action_date date,
  progress_pct numeric, created_at timestamptz, updated_at timestamptz
)
language sql stable security definer set search_path = public as $$
  select id, project_code, project_name, customer_id, project_manager_id, status, po_number, reference,
         description, start_date, target_completion_date, actual_completion_date, next_action_date,
         progress_pct, created_at, updated_at
  from public.projects
  where public.is_linked_employee();
$$;
revoke all on function public.get_projects_safe() from public;
grant execute on function public.get_projects_safe() to authenticated;

create or replace function public.update_project_status(p_project_id uuid, p_status text)
returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_linked_employee() then
    raise exception 'not authorized';
  end if;
  update public.projects set status = p_status, updated_at = now() where id = p_project_id;
end;
$$;
revoke all on function public.update_project_status(uuid, text) from public;
grant execute on function public.update_project_status(uuid, text) to authenticated;

-- ----------------------------------------------------------------------------
-- 6. Backfill — every auth account that already exists keeps full access.
--    Only sign-ups that happen AFTER this migration runs are gated.
-- ----------------------------------------------------------------------------

-- Link any existing employees row to a matching auth user by email, and
-- promote it to Management (it predates the invite system).
update public.employees e
set user_id = u.id, access_role = 'management'
from auth.users u
where lower(e.email) = lower(u.email) and e.user_id is null;

-- Any auth user still unlinked (e.g. never added themselves under Team) gets
-- a Management employee row created for them now.
insert into public.employees (name, email, access_role, user_id, active)
select coalesce(nullif(u.raw_user_meta_data ->> 'full_name', ''), split_part(u.email, '@', 1)), u.email, 'management', u.id, true
from auth.users u
where not exists (select 1 from public.employees e where e.user_id = u.id);
