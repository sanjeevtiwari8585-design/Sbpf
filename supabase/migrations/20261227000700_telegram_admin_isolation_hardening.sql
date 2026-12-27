-- Telegram admin isolation hardening: only TG-prefixed tasks count toward qualification or can be reviewed.
begin;

create or replace function public.sbpf_telegram_guest_try_qualify(p_guest_id uuid)
returns boolean language plpgsql security definer set search_path = ''
as $$
declare
  v_guest public.sbpf_telegram_guest_accounts%rowtype;
  v_required integer;
  v_approved integer;
begin
  select * into v_guest from public.sbpf_telegram_guest_accounts where id=p_guest_id for update;
  if not found or v_guest.first_day_qualified_at is not null then
    return coalesce(v_guest.first_day_qualified_at is not null,false);
  end if;
  select count(*) into v_required
  from public.sbpf_reward_tasks t
  where t.task_code like 'TG-%' and t.status='published'
    and coalesce(t.starts_at,t.created_at)<=v_guest.created_at
    and (t.ends_at is null or t.ends_at>=v_guest.created_at);
  if v_required=0 then return false; end if;
  select count(distinct s.task_id) into v_approved
  from public.sbpf_reward_submissions s
  join public.sbpf_reward_tasks t on t.id=s.task_id
  where s.member_profile_id=v_guest.auth_user_id
    and s.submission_date=(v_guest.created_at at time zone 'Asia/Kolkata')::date
    and s.status='approved' and t.task_code like 'TG-%' and t.status='published'
    and coalesce(t.starts_at,t.created_at)<=v_guest.created_at
    and (t.ends_at is null or t.ends_at>=v_guest.created_at);
  if v_approved<v_required then return false; end if;
  update public.sbpf_telegram_guest_accounts set first_day_qualified_at=now(),updated_at=now()
  where id=p_guest_id and first_day_qualified_at is null;
  return true;
end;
$$;

create or replace function public.sbpf_telegram_referral_status()
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid:=auth.uid();
  v_guest public.sbpf_telegram_guest_accounts%rowtype;
  v_required integer;
  v_approved integer;
  v_rewards numeric(12,2);
  v_team jsonb;
begin
  if v_uid is null then raise exception 'LOGIN_REQUIRED' using errcode='42501'; end if;
  select * into v_guest from public.sbpf_telegram_guest_accounts where auth_user_id=v_uid;
  if not found then raise exception 'TELEGRAM_GUEST_ACCOUNT_REQUIRED' using errcode='42501'; end if;
  select count(*) into v_required from public.sbpf_reward_tasks t
  where t.task_code like 'TG-%' and t.status='published'
    and coalesce(t.starts_at,t.created_at)<=now() and (t.ends_at is null or t.ends_at>=now());
  select count(distinct s.task_id) into v_approved
  from public.sbpf_reward_submissions s join public.sbpf_reward_tasks t on t.id=s.task_id
  where s.member_profile_id=v_uid and s.submission_date=(now() at time zone 'Asia/Kolkata')::date
    and s.status='approved' and t.task_code like 'TG-%' and t.status='published'
    and coalesce(t.starts_at,t.created_at)<=now() and (t.ends_at is null or t.ends_at>=now());
  select coalesce(sum(coins),0) into v_rewards from public.sbpf_telegram_referral_rewards where beneficiary_guest_id=v_guest.id;
  select coalesce(jsonb_agg(jsonb_build_object('level',x.level_number,'members',x.member_count) order by x.level_number),'[]'::jsonb)
  into v_team from (
    with recursive tree(id,level_number) as (
      select g.id,1 from public.sbpf_telegram_guest_accounts g where g.referred_by_guest_id=v_guest.id
      union all
      select child.id,tree.level_number+1 from tree
      join public.sbpf_telegram_guest_accounts child on child.referred_by_guest_id=tree.id
      where tree.level_number<5
    ) select level_number,count(*)::integer member_count from tree group by level_number
  ) x;
  return jsonb_build_object('referral_code',v_guest.referral_code,
    'eligible',v_guest.first_day_qualified_at is not null,'qualified_at',v_guest.first_day_qualified_at,
    'required_tasks',v_required,'approved_tasks',v_approved,'referral_coins',v_rewards,'team',v_team);
end;
$$;

create or replace function public.sbpf_telegram_admin_dashboard()
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_result jsonb;
begin
  if auth.uid() is null or not public.is_telegram_admin() then
    raise exception 'ADMIN_ACCESS_REQUIRED' using errcode='42501';
  end if;
  select jsonb_build_object(
    'stats',jsonb_build_object(
      'guests',(select count(*) from public.sbpf_telegram_guest_accounts),
      'qualified',(select count(*) from public.sbpf_telegram_guest_accounts where first_day_qualified_at is not null),
      'pending_submissions',(select count(*) from public.sbpf_reward_submissions s
        join public.sbpf_telegram_guest_accounts g on g.auth_user_id=s.member_profile_id
        join public.sbpf_reward_tasks t on t.id=s.task_id
        where s.status='pending' and t.task_code like 'TG-%'),
      'referral_coins',(select coalesce(sum(coins),0) from public.sbpf_telegram_referral_rewards)
    ),
    'guests',(select coalesce(jsonb_agg(x order by x.created_at desc),'[]'::jsonb) from (
      select g.id,g.auth_user_id,g.telegram_user_id,g.mobile,g.mobile_verified,g.referral_code,g.referred_by_guest_id,
        g.first_day_qualified_at,g.created_at,g.last_login_at,
        (select count(*) from public.sbpf_telegram_guest_accounts c where c.referred_by_guest_id=g.id) direct_referrals
      from public.sbpf_telegram_guest_accounts g
    ) x),
    'tasks',(select coalesce(jsonb_agg(x order by x.created_at desc),'[]'::jsonb) from (
      select id,task_code,title,description,task_type,points_reward,evidence_required,status,starts_at,ends_at,created_at,video_url
      from public.sbpf_reward_tasks where task_code like 'TG-%'
    ) x),
    'submissions',(select coalesce(jsonb_agg(x order by x.created_at asc),'[]'::jsonb) from (
      select s.id,s.task_id,s.member_profile_id,s.submission_date,s.proof_note,s.evidence_url,s.status,
        s.points_awarded,s.created_at,s.review_note,t.title task_title,t.points_reward,g.mobile,g.telegram_user_id
      from public.sbpf_reward_submissions s
      join public.sbpf_telegram_guest_accounts g on g.auth_user_id=s.member_profile_id
      join public.sbpf_reward_tasks t on t.id=s.task_id
      where t.task_code like 'TG-%'
    ) x),
    'referrals',(select coalesce(jsonb_agg(x order by x.created_at desc),'[]'::jsonb) from (
      select r.id,r.qualified_guest_id,r.beneficiary_guest_id,r.level_number,r.coins,r.created_at,
        q.mobile qualified_mobile,b.mobile beneficiary_mobile
      from public.sbpf_telegram_referral_rewards r
      join public.sbpf_telegram_guest_accounts q on q.id=r.qualified_guest_id
      join public.sbpf_telegram_guest_accounts b on b.id=r.beneficiary_guest_id
    ) x)
  ) into v_result;
  return v_result;
end;
$$;

create or replace function public.sbpf_telegram_admin_review_submission(
  p_submission_id uuid,p_decision text,p_note text default null
) returns boolean language plpgsql security definer set search_path = ''
as $$
declare v_submission public.sbpf_reward_submissions%rowtype;
begin
  if auth.uid() is null or not public.is_telegram_admin() then raise exception 'ADMIN_ACCESS_REQUIRED' using errcode='42501'; end if;
  if p_decision not in ('approved','rejected') then raise exception 'INVALID_REVIEW_DECISION'; end if;
  select s.* into v_submission from public.sbpf_reward_submissions s
  join public.sbpf_telegram_guest_accounts g on g.auth_user_id=s.member_profile_id
  join public.sbpf_reward_tasks t on t.id=s.task_id
  where s.id=p_submission_id and t.task_code like 'TG-%'
  for update of s;
  if not found then raise exception 'TELEGRAM_SUBMISSION_NOT_FOUND'; end if;
  if v_submission.status<>'pending' then raise exception 'SUBMISSION_ALREADY_REVIEWED'; end if;
  update public.sbpf_reward_submissions
  set status=p_decision,
    points_awarded=case when p_decision='approved' then
      (select points_reward from public.sbpf_reward_tasks where id=v_submission.task_id and task_code like 'TG-%') else 0 end,
    reviewed_by=auth.uid(),reviewed_at=now(),review_note=nullif(trim(coalesce(p_note,'')),'')
  where id=p_submission_id;
  return true;
end;
$$;

revoke all on function public.sbpf_telegram_guest_try_qualify(uuid) from public,anon,authenticated;
revoke all on function public.sbpf_telegram_referral_status() from public,anon;
grant execute on function public.sbpf_telegram_referral_status() to authenticated;
revoke all on function public.sbpf_telegram_admin_dashboard() from public,anon;
revoke all on function public.sbpf_telegram_admin_review_submission(uuid,text,text) from public,anon;
grant execute on function public.sbpf_telegram_admin_dashboard() to authenticated;
grant execute on function public.sbpf_telegram_admin_review_submission(uuid,text,text) to authenticated;

commit;
