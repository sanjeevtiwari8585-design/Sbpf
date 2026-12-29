-- Telegram task link-open auto-credit. Server-side only; no client ledger writes.
create or replace function public.sbpf_telegram_guest_open_task(p_task_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_uid uuid := auth.uid();
  v_task public.sbpf_reward_tasks%rowtype;
  v_submission_id uuid;
  v_count integer;
  v_limit integer;
begin
  if v_uid is null or not exists (
    select 1 from public.sbpf_telegram_guest_accounts g where g.auth_user_id = v_uid
  ) then
    raise exception 'TELEGRAM_GUEST_LOGIN_REQUIRED' using errcode = '42501';
  end if;

  select * into v_task
  from public.sbpf_reward_tasks t
  where t.id = p_task_id
    and t.task_code like 'TG-%'
    and t.status = 'published'
    and coalesce(t.starts_at, t.created_at) <= now()
    and (t.ends_at is null or t.ends_at > now())
    and nullif(trim(coalesce(t.video_url, '')), '') is not null
    and t.video_url ~* '^https?://'
  for update;

  if not found then
    raise exception 'TASK_NOT_AVAILABLE';
  end if;

  v_limit := greatest(coalesce(v_task.daily_limit, v_task.max_claims_per_member, 1), 1);

  select count(*) into v_count
  from public.sbpf_reward_submissions s
  where s.task_id = p_task_id
    and s.member_profile_id = v_uid
    and (
      (v_task.daily_limit is not null and s.submission_date = (now() at time zone 'Asia/Kolkata')::date)
      or
      (v_task.daily_limit is null)
    );

  if v_count >= v_limit then
    raise exception 'TASK_CLAIM_LIMIT_REACHED';
  end if;

  insert into public.sbpf_reward_submissions (
    task_id, member_profile_id, submission_date, proof_note, evidence_url, status, points_awarded
  ) values (
    p_task_id, v_uid, (now() at time zone 'Asia/Kolkata')::date,
    'Task link opened by guest', null, 'pending', 0
  ) returning id into v_submission_id;

  -- Existing approval triggers are UPDATE triggers; transition through approved
  -- so the established ledger and referral qualification logic remains authoritative.
  update public.sbpf_reward_submissions
  set status = 'approved', points_awarded = v_task.points_reward,
      review_note = 'Auto-credited when the published task link was opened'
  where id = v_submission_id;

  return jsonb_build_object(
    'credited', true,
    'submission_id', v_submission_id,
    'points_awarded', v_task.points_reward
  );
end;
$function$;

revoke all on function public.sbpf_telegram_guest_open_task(uuid) from public;
grant execute on function public.sbpf_telegram_guest_open_task(uuid) to authenticated;
