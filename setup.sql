-- ============================================================================
-- Fieldova Systems — Contractor Management Platform
-- One-time setup script for your Supabase project.
--
-- Run this in the Supabase Dashboard: SQL Editor -> New Query -> paste -> Run.
--
-- WHAT THIS DOES
--   1. Drops the old MarineTeknik / Project Analyst invoicing tables and all
--      the data in them (projects, comments, flags, invoice_amounts,
--      payment_term_templates, project_payment_terms, quick_phrases).
--   2. Creates the full Fieldova Systems schema: customers, projects,
--      project phases, tasks (project tasks + standalone recurring company
--      tasks share one table), employees, departments, billing plans,
--      documents, notes, activity log, and a customizable statuses table.
--   3. Enables Row Level Security on every table with a single policy:
--      "any authenticated user of this project may read/write everything."
--      This matches the single-tenant, single-business use of this app —
--      every logged-in user is you or someone on your team.
--
-- This is destructive to any existing data. Only run it once, when you're
-- ready to start fresh on Fieldova Systems.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 0. Drop old schema
-- ----------------------------------------------------------------------------
drop table if exists public.quick_phrases cascade;
drop table if exists public.project_payment_terms cascade;
drop table if exists public.payment_term_templates cascade;
drop table if exists public.invoice_amounts cascade;
drop table if exists public.flags cascade;
drop table if exists public.comments cascade;
drop table if exists public.projects cascade;

-- In case a prior partial run of this script exists, drop the new tables too
-- so this script is safe to re-run.
drop table if exists public.activity_log cascade;
drop table if exists public.notes cascade;
drop table if exists public.documents cascade;
drop table if exists public.tasks cascade;
drop table if exists public.billing_plan_templates cascade;
drop table if exists public.project_billing_plans cascade;
drop table if exists public.project_phases cascade;
drop table if exists public.projects cascade;
drop table if exists public.customers cascade;
drop table if exists public.employees cascade;
drop table if exists public.departments cascade;
drop table if exists public.statuses cascade;

-- ----------------------------------------------------------------------------
-- 1. Reference / directory tables
-- ----------------------------------------------------------------------------

create table public.departments (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  color text not null default '#64748b',
  sort_order int not null default 0,
  created_at timestamptz not null default now()
);

create table public.employees (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  role text, -- e.g. Project Manager, Foreman, Office Admin
  department_id uuid references public.departments(id) on delete set null,
  email text,
  phone text,
  color text not null default '#2563eb',
  active boolean not null default true,
  created_at timestamptz not null default now()
);

-- Customizable statuses, scoped per entity_type so Projects and Tasks each
-- get their own editable pipeline instead of a hard-coded enum.
create table public.statuses (
  id uuid primary key default gen_random_uuid(),
  entity_type text not null check (entity_type in ('project','task')),
  name text not null,
  color text not null default '#64748b',
  sort_order int not null default 0,
  is_closed boolean not null default false, -- "done-like" state (Completed/Cancelled)
  created_at timestamptz not null default now()
);

-- ----------------------------------------------------------------------------
-- 2. Customers
-- ----------------------------------------------------------------------------

create table public.customers (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  company_name text,
  phone text,
  email text,
  address text,
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- ----------------------------------------------------------------------------
-- 3. Projects
-- ----------------------------------------------------------------------------

create table public.projects (
  id uuid primary key default gen_random_uuid(),
  project_code text unique not null,
  project_name text not null,
  customer_id uuid references public.customers(id) on delete set null,
  project_manager_id uuid references public.employees(id) on delete set null,
  status text not null default 'Lead',
  po_number text,
  reference text,
  description text,
  start_date date,
  target_completion_date date,
  actual_completion_date date,
  next_action_date date, -- next milestone / inspection / billing date shown on dashboard+calendar
  progress_pct numeric not null default 0,

  -- Financials
  estimated_value numeric not null default 0,   -- contract / project value
  estimated_cost numeric not null default 0,
  labor_cost numeric not null default 0,
  material_cost numeric not null default 0,
  subcontractor_cost numeric not null default 0,
  other_cost numeric not null default 0,
  billed_amount numeric not null default 0,      -- amount billed/invoiced to date (optional, for contractors who track it here)

  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index projects_customer_idx on public.projects(customer_id);
create index projects_status_idx on public.projects(status);

create table public.project_phases (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  name text not null,
  sort_order int not null default 0,
  status text not null default 'Not Started',
  start_date date,
  end_date date,
  created_at timestamptz not null default now()
);

create index project_phases_project_idx on public.project_phases(project_id);

-- Billing / draw-schedule milestones (carried over from the Project Analyst
-- payment-plan engine, reframed as general project billing milestones).
create table public.project_billing_plans (
  project_id uuid primary key references public.projects(id) on delete cascade,
  plan jsonb not null default '{"categories":[],"rows":[]}'::jsonb,
  value_at_save numeric,
  updated_at timestamptz not null default now()
);

create table public.billing_plan_templates (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  installments jsonb not null default '[]'::jsonb,
  is_builtin boolean not null default false,
  created_at timestamptz not null default now()
);

-- ----------------------------------------------------------------------------
-- 4. Tasks — shared by project-specific tasks and standalone recurring
--    company tasks (project_id is null for the latter).
-- ----------------------------------------------------------------------------

create table public.tasks (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  description text,

  project_id uuid references public.projects(id) on delete cascade,
  phase_id uuid references public.project_phases(id) on delete set null,
  department_id uuid references public.departments(id) on delete set null, -- used mainly by standalone recurring tasks

  assigned_employee_id uuid references public.employees(id) on delete set null,
  reviewer_employee_id uuid references public.employees(id) on delete set null,

  priority text not null default 'medium' check (priority in ('low','medium','high','urgent')),
  status text not null default 'not_started' check (status in ('not_started','in_progress','in_review','completed','on_hold')),

  start_date date,
  due_date date,
  completion_date date,
  notes text,

  -- Recurrence: a template task has is_recurring = true and a recurrence_rule;
  -- each month/period a concrete instance row is generated with
  -- recurrence_parent_id pointing back at the template, preserving history
  -- rather than overwriting the previous period's row (mirrors MonthWise).
  is_recurring boolean not null default false,
  recurrence_rule jsonb, -- {"frequency":"monthly","day_of_month":5,"skip_weekends":true}
  recurrence_parent_id uuid references public.tasks(id) on delete cascade,
  period_label text, -- e.g. '2026-10' for a generated monthly instance

  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index tasks_project_idx on public.tasks(project_id);
create index tasks_department_idx on public.tasks(department_id);
create index tasks_assigned_idx on public.tasks(assigned_employee_id);
create index tasks_recurrence_parent_idx on public.tasks(recurrence_parent_id);
create index tasks_due_date_idx on public.tasks(due_date);

-- ----------------------------------------------------------------------------
-- 5. Notes, documents, activity log — generic, reusable across entity types
-- ----------------------------------------------------------------------------

create table public.notes (
  id uuid primary key default gen_random_uuid(),
  entity_type text not null check (entity_type in ('project','customer','task')),
  entity_id uuid not null,
  author text,
  body text not null,
  created_at timestamptz not null default now()
);

create index notes_entity_idx on public.notes(entity_type, entity_id);

create table public.documents (
  id uuid primary key default gen_random_uuid(),
  entity_type text not null check (entity_type in ('project','customer','task')),
  entity_id uuid not null,
  name text not null,
  url text not null,
  uploaded_by text,
  created_at timestamptz not null default now()
);

create index documents_entity_idx on public.documents(entity_type, entity_id);

create table public.activity_log (
  id uuid primary key default gen_random_uuid(),
  entity_type text not null check (entity_type in ('project','customer','task','employee')),
  entity_id uuid,
  action text not null, -- e.g. 'project_created','status_changed','task_completed','employee_assigned','document_uploaded'
  description text not null,
  actor text,
  created_at timestamptz not null default now()
);

create index activity_log_entity_idx on public.activity_log(entity_type, entity_id);
create index activity_log_created_idx on public.activity_log(created_at desc);

-- ----------------------------------------------------------------------------
-- 6. Row Level Security — any authenticated user of this project (i.e. you
--    and anyone you invite) can read/write everything. There's no public
--    anonymous access.
-- ----------------------------------------------------------------------------

do $$
declare
  t text;
begin
  for t in select unnest(array[
    'departments','employees','statuses','customers','projects','project_phases',
    'project_billing_plans','billing_plan_templates','tasks','notes','documents','activity_log'
  ])
  loop
    execute format('alter table public.%I enable row level security;', t);
    execute format(
      'create policy %I on public.%I for all using (auth.role() = ''authenticated'') with check (auth.role() = ''authenticated'');',
      t || '_authenticated_all', t
    );
  end loop;
end $$;

-- ----------------------------------------------------------------------------
-- 7. Seed data — default statuses, a couple of departments, and the three
--    built-in billing-plan templates carried over from Project Analyst.
-- ----------------------------------------------------------------------------

insert into public.statuses (entity_type, name, color, sort_order, is_closed) values
  ('project', 'Lead', '#6b7280', 0, false),
  ('project', 'Quoted', '#8b5cf6', 1, false),
  ('project', 'Approved', '#0ea5e9', 2, false),
  ('project', 'Scheduled', '#0284c7', 3, false),
  ('project', 'In Progress', '#2563eb', 4, false),
  ('project', 'On Hold', '#d97706', 5, false),
  ('project', 'Awaiting Materials', '#d97706', 6, false),
  ('project', 'Awaiting Customer', '#d97706', 7, false),
  ('project', 'Inspection', '#0d9488', 8, false),
  ('project', 'Completed', '#059669', 9, true),
  ('project', 'Cancelled', '#dc2626', 10, true);

insert into public.departments (name, color, sort_order) values
  ('Accounting', '#2563eb', 0),
  ('Operations', '#0d9488', 1),
  ('Management', '#8b5cf6', 2);

insert into public.billing_plan_templates (name, installments, is_builtin) values
  ('50 / 50 — Start / Completion', '[{"pct":50,"milestone":"start","label":"Deposit"},{"pct":50,"milestone":"end","label":"Final"}]'::jsonb, true),
  ('30 / 30 / 40 — Order / Start / Completion', '[{"pct":30,"milestone":"custom","label":"Material Order"},{"pct":30,"milestone":"start","label":"Job Start"},{"pct":40,"milestone":"end","label":"Final"}]'::jsonb, true),
  ('Thirds — Start / Midpoint / Completion', '[{"pct":34,"milestone":"start","label":"Start"},{"pct":33,"milestone":"custom","label":"Midpoint"},{"pct":33,"milestone":"end","label":"Final"}]'::jsonb, true);
