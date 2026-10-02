# Fieldova Systems

**Contractor Management Platform** — manage your customers, projects, people and work in one place.

A single-file web app (`index.html`) built for contractors and field-service businesses (roofers, plumbers, electricians, HVAC, fencing, painters, general contractors, flooring, remodeling, landscaping, and more). No build step — open it in a browser or host it as a static file.

## Core workflow

```
Customer → Project → Phase → Task → Employee → Completion
```

Tasks can also exist outside a project, as standalone recurring company tasks (accounting, operations, management) grouped by department:

```
Company → Department → Recurring Task → Employee → Completion
```

## Modules

- **Dashboard** — project, task, and financial overview plus recent activity
- **Projects** — full project workspace: Overview, Tasks, Timeline (phases), Team, Financials, Documents, Notes, Activity
- **Customers** — customer directory with linked projects, notes, and documents
- **Tasks** — unified task list for both project tasks and standalone recurring company tasks
- **Calendar** — month / week / day / list views combining project dates, task due dates, and recurring tasks
- **Team** — employee directory with workload, assignments, and completion stats
- **Reports** — project, task, and financial reports with charts and Excel export
- **Settings** — customizable project statuses, departments, billing-plan templates, and data management

## One-time setup

This app is backed by Supabase (Postgres + Auth). Before first use:

1. Open your Supabase project's **SQL Editor**.
2. Run `setup.sql` from this repo. It creates the full schema (customers, projects, phases, tasks, employees, departments, billing plans, documents, notes, activity log) with Row Level Security enabled, and seeds default project statuses, departments, and billing-plan templates.
   - ⚠️ This script drops any existing tables first — only run it once, when you're ready to start fresh.
3. Open `index.html`, create an account on the Sign In screen, and you're in.

The Supabase connection (URL + anon key) is already set in `index.html` near the top of the `<script>` block — update `SUPABASE_URL` / `SUPABASE_ANON_KEY` there if you ever point this app at a different Supabase project.
