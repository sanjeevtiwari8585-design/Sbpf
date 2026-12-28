-- Enforce one active/approved claim per Telegram guest and task.
-- Rejected submissions may be retried; historical rows remain available for audit.
create unique index if not exists tg_task_submissions_one_active_claim
  on public.tg_task_submissions(task_id, guest_id)
  where status in ('pending','approved');

comment on index public.tg_task_submissions_one_active_claim is
  'Prevents duplicate active or approved Telegram task claims; rejected claims may be resubmitted.';
