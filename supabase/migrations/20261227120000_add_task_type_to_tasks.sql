-- Introduce an explicit, backwards-compatible task classification.
-- Existing tasks are classified as general_transport; no historical rows are rewritten.
alter table public.tasks
  add column if not exists task_type text not null default 'general_transport';

alter table public.tasks
  drop constraint if exists tasks_task_type_check;

alter table public.tasks
  add constraint tasks_task_type_check
  check (task_type in (
    'cargo_delivery',
    'pickup',
    'multi_stop_delivery',
    'branch_transfer',
    'maintenance',
    'inspection',
    'vehicle_transfer',
    'general_transport',
    'other'
  ));

comment on column public.tasks.task_type is
  'Operational task category used to select the correct task-specific completion workflow.';
