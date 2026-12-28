-- Telegram-only admin dashboard and review RPCs.
-- All task rewards are credited to the Telegram wallet ledger only.

-- Five-level Telegram referral payouts are credited only after the referred guest
-- completes every task in their first-day snapshot. The rates preserve the live policy.
create or replace function public.tg_award_referral_chain(p_qualified_guest_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $fn$
declare
  v_parent uuid;
  v_level integer := 1;
  v_inserted integer := 0;
  v_rates numeric(14,2)[] := array[50.00,25.00,12.50,6.25,3.00]::numeric(14,2)[];
begin
  select g.referred_by_guest_id into v_parent
  from public.tg_guest_accounts g where g.id=p_qualified_guest_id;

  while v_parent is not null and v_level <= 5 loop
    if exists (
      select 1 from public.tg_guest_accounts g
      where g.id=v_parent and g.first_day_qualified_at is not null
    ) then
      insert into public.tg_referral_rewards(
        qualified_guest_id,beneficiary_guest_id,level_number,coins
      ) values (
        p_qualified_guest_id,v_parent,v_level,v_rates[v_level]
      )
      on conflict (qualified_guest_id,level_number) do nothing;
      if found then v_inserted:=v_inserted+1; end if;
    end if;

    select g.referred_by_guest_id into v_parent
    from public.tg_guest_accounts g where g.id=v_parent;
    v_level:=v_level+1;
  end loop;
  return v_inserted;
end;
$fn$;

create or replace function public.tg_guest_qualification_award()
returns trigger
language plpgsql
security definer
set search_path = ''
as $fn$
begin
  if old.first_day_qualified_at is null and new.first_day_qualified_at is not null then
    perform public.tg_award_referral_chain(new.id);
  end if;
  return new;
end;
$fn$;

drop trigger if exists tg_guest_qualified_referral_award on public.tg_guest_accounts;
create trigger tg_guest_qualified_referral_award
after update of first_day_qualified_at on public.tg_guest_accounts
for each row
when (old.first_day_qualified_at is null and new.first_day_qualified_at is not null)
execute function public.tg_guest_qualification_award();

revoke all on function public.tg_award_referral_chain(uuid) from public,anon,authenticated;
revoke all on function public.tg_guest_qualification_award() from public,anon,authenticated;

create unique index if not exists tg_wallet_ledger_reference_once
on public.tg_wallet_ledger(guest_id, entry_type, reference_id)
where reference_id is not null;

create or replace function public.tg_admin_dashboard()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $fn$
declare v_result jsonb;
begin
  if auth.uid() is null or not exists (
    select 1 from public.tg_admins a
    where a.auth_user_id = auth.uid() and a.role in ('admin','reviewer')
  ) then
    raise exception 'ADMIN_ACCESS_REQUIRED' using errcode='42501';
  end if;

  select jsonb_build_object(
    'stats', jsonb_build_object(
      'guests',(select count(*) from public.tg_guest_accounts),
      'qualified',(select count(*) from public.tg_guest_accounts where first_day_qualified_at is not null),
      'pending_submissions',(select count(*) from public.tg_task_submissions where status='pending'),
      'referral_coins',(select coalesce(sum(coins),0) from public.tg_referral_rewards)
    ),
    'guests',(select coalesce(jsonb_agg(x order by x.created_at desc),'[]'::jsonb) from (
      select g.id,g.telegram_user_id,g.mobile,g.mobile_verified,g.referral_code,
        g.referred_by_guest_id,g.first_day_qualified_at,g.created_at,g.last_login_at,
        (select count(*) from public.tg_guest_accounts c where c.referred_by_guest_id=g.id) as direct_referrals
      from public.tg_guest_accounts g
    ) x),
    'tasks',(select coalesce(jsonb_agg(x order by x.created_at desc),'[]'::jsonb) from (
      select id,task_code,task_name,title,description,task_type,points_reward,video_url,
        evidence_required,status,starts_at,ends_at,created_at
      from public.tg_tasks
    ) x),
    'submissions',(select coalesce(jsonb_agg(x order by x.created_at asc),'[]'::jsonb) from (
      select s.id,s.task_id,s.guest_id,g.auth_user_id as member_profile_id,
        s.submission_date,s.proof_note,s.evidence_url,s.status,s.points_awarded,
        s.created_at,s.review_note,t.title as task_title,t.points_reward,
        g.mobile,g.telegram_user_id
      from public.tg_task_submissions s
      join public.tg_guest_accounts g on g.id=s.guest_id
      join public.tg_tasks t on t.id=s.task_id
    ) x),
    'referrals',(select coalesce(jsonb_agg(x order by x.created_at desc),'[]'::jsonb) from (
      select r.id,r.qualified_guest_id,r.beneficiary_guest_id,r.level_number,r.coins,r.created_at,
        q.mobile as qualified_mobile,b.mobile as beneficiary_mobile
      from public.tg_referral_rewards r
      join public.tg_guest_accounts q on q.id=r.qualified_guest_id
      join public.tg_guest_accounts b on b.id=r.beneficiary_guest_id
    ) x)
  ) into v_result;
  return v_result;
end;
$fn$;

create or replace function public.tg_admin_create_task(
  p_task_name text,
  p_title text,
  p_description text,
  p_task_type text,
  p_points_reward integer,
  p_video_url text default null,
  p_evidence_required boolean default true,
  p_starts_at timestamptz default now(),
  p_ends_at timestamptz default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $fn$
declare
  v_id uuid;
  v_reward integer := p_points_reward;
  v_link text := nullif(trim(coalesce(p_video_url,'')),'');
begin
  if auth.uid() is null or not exists (
    select 1 from public.tg_admins a
    where a.auth_user_id = auth.uid() and a.role = 'admin'
  ) then
    raise exception 'ADMIN_ACCESS_REQUIRED' using errcode='42501';
  end if;
  if length(trim(coalesce(p_task_name,''))) not between 2 and 100 then
    raise exception 'INVALID_TASK_NAME';
  end if;
  if length(trim(coalesce(p_title,''))) not between 3 and 160 then
    raise exception 'INVALID_TASK_TITLE';
  end if;
  if p_task_type not in (
    'video_watch','spin_wheel','google_review','social_sub_follow','post_share',
    'daily_task','daily_checkin','referral','campaign_participation','volunteer_service'
  ) then
    raise exception 'INVALID_TELEGRAM_REWARD_CATEGORY';
  end if;
  if p_task_type='video_watch' then v_reward:=10; end if;
  if v_reward < 1 or v_reward > 10000 then raise exception 'INVALID_TASK_REWARD'; end if;
  if v_link is not null and v_link !~* '^https?://' then raise exception 'INVALID_TASK_LINK'; end if;
  if p_ends_at is not null and p_ends_at <= coalesce(p_starts_at,now()) then
    raise exception 'INVALID_TASK_DATE_RANGE';
  end if;
  insert into public.tg_tasks(
    task_code,task_name,title,description,task_type,points_reward,
    max_claims_per_member,video_url,evidence_required,status,starts_at,ends_at,created_by
  ) values (
    'TG-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,12)),
    trim(p_task_name),trim(p_title),coalesce(p_description,''),p_task_type,v_reward,
    1,v_link,coalesce(p_evidence_required,true),'draft',coalesce(p_starts_at,now()),p_ends_at,auth.uid()
  ) returning id into v_id;
  return v_id;
end;
$fn$;

create or replace function public.tg_admin_set_task_status(p_task_id uuid,p_status text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $fn$
begin
  if auth.uid() is null or not exists (
    select 1 from public.tg_admins a
    where a.auth_user_id = auth.uid() and a.role = 'admin'
  ) then
    raise exception 'ADMIN_ACCESS_REQUIRED' using errcode='42501';
  end if;
  if p_status not in ('draft','published','paused','archived') then
    raise exception 'INVALID_TASK_STATUS';
  end if;
  update public.tg_tasks set status=p_status,updated_at=now() where id=p_task_id;
  if not found then raise exception 'TASK_NOT_FOUND'; end if;
  return true;
end;
$fn$;

create or replace function public.tg_admin_review_submission(
  p_submission_id uuid,p_decision text,p_note text default null
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $fn$
declare
  v_submission public.tg_task_submissions%rowtype;
  v_reward integer;
begin
  if auth.uid() is null or not exists (
    select 1 from public.tg_admins a
    where a.auth_user_id = auth.uid() and a.role in ('admin','reviewer')
  ) then
    raise exception 'ADMIN_ACCESS_REQUIRED' using errcode='42501';
  end if;
  if p_decision not in ('approved','rejected') then raise exception 'INVALID_REVIEW_DECISION'; end if;

  select s.* into v_submission
  from public.tg_task_submissions s
  join public.tg_tasks t on t.id=s.task_id
  where s.id=p_submission_id
  for update of s;
  if not found then raise exception 'TELEGRAM_SUBMISSION_NOT_FOUND'; end if;
  if v_submission.status <> 'pending' then raise exception 'SUBMISSION_ALREADY_REVIEWED'; end if;

  select t.points_reward into v_reward from public.tg_tasks t where t.id=v_submission.task_id;
  update public.tg_task_submissions
  set status=p_decision,
      points_awarded=case when p_decision='approved' then v_reward else 0 end,
      reviewed_by=auth.uid(),reviewed_at=now(),
      review_note=nullif(trim(coalesce(p_note,'')),'')
  where id=p_submission_id;

  if p_decision='approved' and v_reward > 0 then
    insert into public.tg_wallet_ledger(
      guest_id,entry_type,reference_id,points_delta,description,created_by
    ) values (
      v_submission.guest_id,'task_reward',v_submission.id,v_reward,
      'Approved task reward',auth.uid()
    )
    on conflict (guest_id,entry_type,reference_id)
      where reference_id is not null do nothing;
  end if;
  return true;
end;
$fn$;

revoke all on function public.tg_admin_dashboard() from public,anon;
revoke all on function public.tg_admin_create_task(text,text,text,text,integer,text,boolean,timestamptz,timestamptz) from public,anon;
revoke all on function public.tg_admin_set_task_status(uuid,text) from public,anon;
revoke all on function public.tg_admin_review_submission(uuid,text,text) from public,anon;
grant execute on function public.tg_admin_dashboard() to authenticated;
grant execute on function public.tg_admin_create_task(text,text,text,text,integer,text,boolean,timestamptz,timestamptz) to authenticated;
grant execute on function public.tg_admin_set_task_status(uuid,text) to authenticated;
grant execute on function public.tg_admin_review_submission(uuid,text,text) to authenticated;
