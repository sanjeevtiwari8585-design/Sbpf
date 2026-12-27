-- Expand Telegram-only task categories for the Rewards Admin Dashboard.
-- Uses the existing task_type field; no main SBPF wallet or referral tables are changed.
begin;

create or replace function public.sbpf_telegram_admin_create_task(
  p_title text,p_description text,p_task_type text,p_points_reward integer,
  p_video_url text default null,p_evidence_required boolean default true,
  p_starts_at timestamptz default now(),p_ends_at timestamptz default null
) returns uuid
language plpgsql security definer set search_path = ''
as $$
declare v_id uuid;
begin
  if auth.uid() is null or not public.is_telegram_admin() then
    raise exception 'ADMIN_ACCESS_REQUIRED' using errcode='42501';
  end if;
  if length(trim(coalesce(p_title,''))) not between 3 and 140 then
    raise exception 'INVALID_TASK_TITLE';
  end if;
  if p_task_type not in (
    'video_watch','spin_wheel','google_review','social_sub_follow','post_share',
    'daily_task','daily_checkin','referral','campaign_participation','volunteer_service'
  ) then raise exception 'INVALID_TELEGRAM_REWARD_CATEGORY'; end if;
  if p_points_reward < 1 or p_points_reward > 10000 then
    raise exception 'INVALID_TASK_REWARD';
  end if;
  if p_ends_at is not null and p_ends_at <= coalesce(p_starts_at,now()) then
    raise exception 'INVALID_TASK_DATE_RANGE';
  end if;
  insert into public.sbpf_reward_tasks(
    task_code,title,description,task_type,points_reward,max_claims_per_member,
    video_url,evidence_required,status,starts_at,ends_at,created_by
  )
  values (
    'TG-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,12)),
    trim(p_title),coalesce(p_description,''),p_task_type,p_points_reward,1,
    nullif(trim(coalesce(p_video_url,'')),''),coalesce(p_evidence_required,true),
    'draft',coalesce(p_starts_at,now()),p_ends_at,auth.uid()
  )
  returning id into v_id;
  return v_id;
end;
$$;

revoke all on function public.sbpf_telegram_admin_create_task(text,text,text,integer,text,boolean,timestamptz,timestamptz) from public,anon;
grant execute on function public.sbpf_telegram_admin_create_task(text,text,text,integer,text,boolean,timestamptz,timestamptz) to authenticated;

commit;
