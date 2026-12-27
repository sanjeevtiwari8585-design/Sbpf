-- Telegram-only Admin Panel RPCs. Isolated from the main SBPF admin role.
begin;

create table if not exists public.sbpf_telegram_admins (
  user_id uuid primary key references auth.users(id) on delete cascade,
  role text not null default 'telegram_admin' check (role = 'telegram_admin'),
  created_at timestamptz not null default now()
);

alter table public.sbpf_telegram_admins enable row level security;
revoke all on table public.sbpf_telegram_admins from public, anon, authenticated;

create or replace function public.is_telegram_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.sbpf_telegram_admins a
    where a.user_id = auth.uid() and a.role = 'telegram_admin'
  );
$$;
revoke all on function public.is_telegram_admin() from public, anon;
grant execute on function public.is_telegram_admin() to authenticated;

-- Telegram-only Admin Panel RPCs. All reads/writes are isolated to Telegram guest accounts.
begin;

create or replace function public.sbpf_telegram_admin_dashboard()
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_result jsonb;
begin
  if auth.uid() is null or not public.is_telegram_admin() then
    raise exception 'ADMIN_ACCESS_REQUIRED' using errcode='42501';
  end if;
  select jsonb_build_object(
    'stats', jsonb_build_object(
      'guests',(select count(*) from public.sbpf_telegram_guest_accounts),
      'qualified',(select count(*) from public.sbpf_telegram_guest_accounts where first_day_qualified_at is not null),
      'pending_submissions',(select count(*) from public.sbpf_reward_submissions s join public.sbpf_telegram_guest_accounts g on g.auth_user_id=s.member_profile_id where s.status='pending'),
      'referral_coins',(select coalesce(sum(coins),0) from public.sbpf_telegram_referral_rewards)
    ),
    'guests',(select coalesce(jsonb_agg(x order by x.created_at desc),'[]'::jsonb) from (
      select g.id,g.telegram_user_id,g.mobile,g.mobile_verified,g.referral_code,g.referred_by_guest_id,
        g.first_day_qualified_at,g.created_at,g.last_login_at,
        (select count(*) from public.sbpf_telegram_guest_accounts c where c.referred_by_guest_id=g.id) as direct_referrals
      from public.sbpf_telegram_guest_accounts g
    ) x),
    'tasks',(select coalesce(jsonb_agg(x order by x.created_at desc),'[]'::jsonb) from (
      select id,task_code,title,description,task_type,points_reward,evidence_required,status,starts_at,ends_at,created_at
      from public.sbpf_reward_tasks where task_code like 'TG-%'
    ) x),
    'submissions',(select coalesce(jsonb_agg(x order by x.created_at asc),'[]'::jsonb) from (
      select s.id,s.task_id,s.member_profile_id,s.submission_date,s.proof_note,s.evidence_url,s.status,
        s.points_awarded,s.created_at,s.review_note,t.title as task_title,t.points_reward,
        g.mobile,g.telegram_user_id
      from public.sbpf_reward_submissions s
      join public.sbpf_telegram_guest_accounts g on g.auth_user_id=s.member_profile_id
      join public.sbpf_reward_tasks t on t.id=s.task_id
    ) x),
    'referrals',(select coalesce(jsonb_agg(x order by x.created_at desc),'[]'::jsonb) from (
      select r.id,r.qualified_guest_id,r.beneficiary_guest_id,r.level_number,r.coins,r.created_at,
        q.mobile as qualified_mobile,b.mobile as beneficiary_mobile
      from public.sbpf_telegram_referral_rewards r
      join public.sbpf_telegram_guest_accounts q on q.id=r.qualified_guest_id
      join public.sbpf_telegram_guest_accounts b on b.id=r.beneficiary_guest_id
    ) x)
  ) into v_result;
  return v_result;
end;
$$;

create or replace function public.sbpf_telegram_admin_create_task(
  p_title text,p_description text,p_task_type text,p_points_reward integer,
  p_video_url text default null,p_evidence_required boolean default true,
  p_starts_at timestamptz default now(),p_ends_at timestamptz default null
) returns uuid language plpgsql security definer set search_path = ''
as $$
declare v_id uuid;
begin
  if auth.uid() is null or not public.is_telegram_admin() then raise exception 'ADMIN_ACCESS_REQUIRED' using errcode='42501'; end if;
  if length(trim(coalesce(p_title,''))) not between 3 and 140 then raise exception 'INVALID_TASK_TITLE'; end if;
  if p_task_type not in ('video_watch','daily_task','team_service') then raise exception 'INVALID_TASK_TYPE'; end if;
  if p_points_reward < 1 or p_points_reward > 10000 then raise exception 'INVALID_TASK_REWARD'; end if;
  insert into public.sbpf_reward_tasks(task_code,title,description,task_type,points_reward,max_claims_per_member,video_url,evidence_required,status,starts_at,ends_at,created_by)
  values ('TG-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,12)),trim(p_title),coalesce(p_description,''),p_task_type,p_points_reward,1,nullif(trim(coalesce(p_video_url,'')),''),coalesce(p_evidence_required,true),'draft',p_starts_at,p_ends_at,auth.uid())
  returning id into v_id;
  return v_id;
end;
$$;

create or replace function public.sbpf_telegram_admin_set_task_status(p_task_id uuid,p_status text)
returns boolean language plpgsql security definer set search_path = ''
as $$
begin
  if auth.uid() is null or not public.is_telegram_admin() then raise exception 'ADMIN_ACCESS_REQUIRED' using errcode='42501'; end if;
  if p_status not in ('draft','published','paused','archived') then raise exception 'INVALID_TASK_STATUS'; end if;
  update public.sbpf_reward_tasks set status=p_status,updated_at=now() where id=p_task_id and task_code like 'TG-%';
  if not found then raise exception 'TASK_NOT_FOUND'; end if;
  return true;
end;
$$;

create or replace function public.sbpf_telegram_admin_review_submission(
  p_submission_id uuid,p_decision text,p_note text default null
) returns boolean language plpgsql security definer set search_path = ''
as $$
declare v_submission public.sbpf_reward_submissions%rowtype; v_guest_id uuid;
begin
  if auth.uid() is null or not public.is_telegram_admin() then raise exception 'ADMIN_ACCESS_REQUIRED' using errcode='42501'; end if;
  if p_decision not in ('approved','rejected') then raise exception 'INVALID_REVIEW_DECISION'; end if;
  select s.* into v_submission from public.sbpf_reward_submissions s
  join public.sbpf_telegram_guest_accounts g on g.auth_user_id=s.member_profile_id
  where s.id=p_submission_id for update of s;
  if not found then raise exception 'TELEGRAM_SUBMISSION_NOT_FOUND'; end if;
  if v_submission.status <> 'pending' then raise exception 'SUBMISSION_ALREADY_REVIEWED'; end if;
  update public.sbpf_reward_submissions
  set status=p_decision,points_awarded=case when p_decision='approved' then
      (select points_reward from public.sbpf_reward_tasks where id=v_submission.task_id) else 0 end,
      reviewed_by=auth.uid(),reviewed_at=now(),review_note=nullif(trim(coalesce(p_note,'')),'')
  where id=p_submission_id;
  return true;
end;
$$;

revoke all on function public.sbpf_telegram_admin_dashboard() from public,anon;
revoke all on function public.sbpf_telegram_admin_create_task(text,text,text,integer,text,boolean,timestamptz,timestamptz) from public,anon;
revoke all on function public.sbpf_telegram_admin_set_task_status(uuid,text) from public,anon;
revoke all on function public.sbpf_telegram_admin_review_submission(uuid,text,text) from public,anon;
grant execute on function public.sbpf_telegram_admin_dashboard() to authenticated;
grant execute on function public.sbpf_telegram_admin_create_task(text,text,text,integer,text,boolean,timestamptz,timestamptz) to authenticated;
grant execute on function public.sbpf_telegram_admin_set_task_status(uuid,text) to authenticated;
grant execute on function public.sbpf_telegram_admin_review_submission(uuid,text,text) to authenticated;
commit;
