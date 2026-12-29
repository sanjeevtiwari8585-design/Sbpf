begin;
create or replace function public.sbpf_telegram_admin_update_task(
  p_task_id uuid,
  p_task_name text,
  p_title text,
  p_description text,
  p_task_type text,
  p_points_reward integer,
  p_video_url text default null,
  p_evidence_required boolean default true,
  p_starts_at timestamptz default now(),
  p_ends_at timestamptz default null
) returns boolean
language plpgsql security definer set search_path=''
as $$
declare
  v_link text := nullif(trim(coalesce(p_video_url,'')),'');
  v_reward integer := p_points_reward;
begin
  if auth.uid() is null or not public.is_telegram_admin() then
    raise exception 'ADMIN_ACCESS_REQUIRED' using errcode='42501';
  end if;
  if not exists (
    select 1 from public.sbpf_reward_tasks
    where id=p_task_id and task_code like 'TG-%'
  ) then raise exception 'TELEGRAM_TASK_NOT_FOUND'; end if;
  if length(trim(coalesce(p_task_name,''))) not between 2 and 100 then raise exception 'INVALID_TASK_NAME'; end if;
  if length(trim(coalesce(p_title,''))) not between 3 and 160 then raise exception 'INVALID_TASK_TITLE'; end if;
  if p_task_type not in ('video_watch','spin_wheel','google_review','social_sub_follow','post_share','daily_task','daily_checkin','referral','campaign_participation','volunteer_service') then
    raise exception 'INVALID_TELEGRAM_REWARD_CATEGORY';
  end if;
  if p_task_type='video_watch' then v_reward:=10; end if;
  if v_reward<1 or v_reward>10000 then raise exception 'INVALID_TASK_REWARD'; end if;
  if v_link is not null and v_link !~* '^https?://' then raise exception 'INVALID_TASK_LINK'; end if;
  if p_ends_at is not null and p_ends_at<=coalesce(p_starts_at,now()) then raise exception 'INVALID_TASK_DATE_RANGE'; end if;

  update public.sbpf_reward_tasks
  set task_name=trim(p_task_name),
      title=trim(p_title),
      description=coalesce(trim(p_description),''),
      task_type=p_task_type,
      points_reward=v_reward,
      video_url=v_link,
      evidence_required=coalesce(p_evidence_required,true),
      starts_at=coalesce(p_starts_at,now()),
      ends_at=p_ends_at,
      updated_at=now()
  where id=p_task_id and task_code like 'TG-%';
  return found;
end;
$$;
revoke all on function public.sbpf_telegram_admin_update_task(uuid,text,text,text,text,integer,text,boolean,timestamptz,timestamptz) from public,anon;
grant execute on function public.sbpf_telegram_admin_update_task(uuid,text,text,text,text,integer,text,boolean,timestamptz,timestamptz) to authenticated;
commit;