-- Tighten Telegram read access by explicit admin/reviewer role.
-- Support accounts may not use broad admin data visibility through PostgREST table reads.
drop policy if exists tg_category_read_enabled on public.tg_categories;
create policy tg_category_read_enabled on public.tg_categories
for select to authenticated using (
  is_enabled or exists (
    select 1 from public.tg_admins a
    where a.auth_user_id = (select auth.uid())
      and a.role in ('admin','reviewer')
  )
);

drop policy if exists tg_task_read_published on public.tg_tasks;
create policy tg_task_read_published on public.tg_tasks
for select to authenticated using (
  (
    status = 'published'
    and coalesce(starts_at, created_at) <= now()
    and (ends_at is null or ends_at > now())
  )
  or exists (
    select 1 from public.tg_admins a
    where a.auth_user_id = (select auth.uid())
      and a.role in ('admin','reviewer')
  )
);

drop policy if exists tg_submission_self_read on public.tg_task_submissions;
create policy tg_submission_self_read on public.tg_task_submissions
for select to authenticated using (
  exists (
    select 1 from public.tg_guest_accounts g
    where g.id = guest_id and g.auth_user_id = (select auth.uid())
  )
  or exists (
    select 1 from public.tg_admins a
    where a.auth_user_id = (select auth.uid())
      and a.role in ('admin','reviewer')
  )
);
