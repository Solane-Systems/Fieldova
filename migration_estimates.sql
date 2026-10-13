-- ============================================================================
-- Fieldova Systems — Estimates feature migration
--
-- Adds the project_estimate_items table used by the new "Estimate" tab in
-- each project's workspace. This is ADDITIVE ONLY — it does not touch or
-- delete anything from setup.sql's schema or your existing data. Safe to
-- run on a project that's already in use.
--
-- Run this once in the Supabase Dashboard: SQL Editor -> New Query -> paste
-- -> Run.
-- ============================================================================

create table if not exists public.project_estimate_items (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  description text not null,
  qty numeric not null default 1,
  unit_price numeric not null default 0,
  sort_order int not null default 0,
  created_at timestamptz not null default now()
);

-- item_type distinguishes the original quoted estimate from change orders
-- (scope/price changes added after the project starts). Added via ALTER so
-- this migration stays safe to re-run even if the table already exists.
alter table public.project_estimate_items
  add column if not exists item_type text not null default 'estimate';

do $$
begin
  if not exists (
    select 1 from pg_constraint where conname = 'project_estimate_items_item_type_check'
  ) then
    alter table public.project_estimate_items
      add constraint project_estimate_items_item_type_check check (item_type in ('estimate', 'change_order'));
  end if;
end $$;

create index if not exists project_estimate_items_project_idx on public.project_estimate_items(project_id);

alter table public.project_estimate_items enable row level security;

drop policy if exists project_estimate_items_authenticated_all on public.project_estimate_items;
create policy project_estimate_items_authenticated_all on public.project_estimate_items
  for all using (auth.role() = 'authenticated') with check (auth.role() = 'authenticated');
