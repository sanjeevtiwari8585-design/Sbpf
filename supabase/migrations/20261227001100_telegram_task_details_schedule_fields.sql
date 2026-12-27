-- Add separate Task Name, Title, Link, Description and schedule fields for Telegram tasks.
begin;
alter table public.sbpf_reward_tasks add column if not exists task_name text;
update public.sbpf_reward_tasks set task_name=title where task_code like 'TG-%' and task_name is null;
alter table public.sbpf_reward_tasks alter column task_name set default '';

create or replace function public.sbpf_telegram_admin_create_task(
  p_task_name text,p_title text,p_description text,p_task_type text,p_points_reward integer,
  p_video_url text default null,p_evidence_required boolean default true,
  p_starts_at timestamptz default now(),p_ends_at timestamptz default null
) returns uuid language plpgsql security definer set search_path=''
as $$
declare v_id uuid; v_reward integer:=p_points_reward; v_link text:=nullif(trim(coalesce(p_video_url,'')),'');
begin
 if auth.uid() is null or not public.is_telegram_admin() then raise exception 'ADMIN_ACCESS_REQUIRED' using errcode='42501'; end if;
 if length(trim(coalesce(p_task_name,''))) not between 2 and 100 then raise exception 'INVALID_TASK_NAME'; end if;
 if length(trim(coalesce(p_title,''))) not between 3 and 160 then raise exception 'INVALID_TASK_TITLE'; end if;
 if p_task_type not in ('video_watch','spin_wheel','google_review','social_sub_follow','post_share','daily_task','daily_checkin','referral','campaign_participation','volunteer_service') then raise exception 'INVALID_TELEGRAM_REWARD_CATEGORY'; end if;
 if p_task_type='video_watch' then v_reward:=10; end if;
 if v_reward<1 or v_reward>10000 then raise exception 'INVALID_TASK_REWARD'; end if;
 if v_link is not null and v_link !~* '^https?://' then raise exception 'INVALID_TASK_LINK'; end if;
 if p_ends_at is not null and p_ends_at<=coalesce(p_starts_at,now()) then raise exception 'INVALID_TASK_DATE_RANGE'; end if;
 insert into public.sbpf_reward_tasks(task_code,task_name,title,description,task_type,points_reward,max_claims_per_member,video_url,evidence_required,status,starts_at,ends_at,created_by)
 values('TG-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,12)),trim(p_task_name),trim(p_title),coalesce(p_description,''),p_task_type,v_reward,1,v_link,coalesce(p_evidence_required,true),'draft',coalesce(p_starts_at,now()),p_ends_at,auth.uid())
 returning id into v_id;
 return v_id;
end;
$$;
revoke all on function public.sbpf_telegram_admin_create_task(text,text,text,text,integer,text,boolean,timestamptz,timestamptz) from public,anon;
grant execute on function public.sbpf_telegram_admin_create_task(text,text,text,text,integer,text,boolean,timestamptz,timestamptz) to authenticated;

create or replace function public.sbpf_telegram_admin_dashboard()
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_result jsonb;
begin
 if auth.uid() is null or not public.is_telegram_admin() then raise exception 'ADMIN_ACCESS_REQUIRED' using errcode='42501'; end if;
 select jsonb_build_object(
  'stats',jsonb_build_object('guests',(select count(*) from public.sbpf_telegram_guest_accounts),'qualified',(select count(*) from public.sbpf_telegram_guest_accounts where first_day_qualified_at is not null),'pending_submissions',(select count(*) from public.sbpf_reward_submissions s join public.sbpf_telegram_guest_accounts g on g.auth_user_id=s.member_profile_id where s.status='pending'),'referral_coins',(select coalesce(sum(coins),0) from public.sbpf_telegram_referral_rewards)),
  'guests',(select coalesce(jsonb_agg(x order by x.created_at desc),'[]'::jsonb) from (select g.id,g.telegram_user_id,g.mobile,g.mobile_verified,g.referral_code,g.referred_by_guest_id,g.first_day_qualified_at,g.created_at,g.last_login_at,(select count(*) from public.sbpf_telegram_guest_accounts c where c.referred_by_guest_id=g.id) direct_referrals from public.sbpf_telegram_guest_accounts g)x),
  'tasks',(select coalesce(jsonb_agg(x order by x.created_at desc),'[]'::jsonb) from (select id,task_code,task_name,title,description,task_type,points_reward,video_url,evidence_required,status,starts_at,ends_at,created_at from public.sbpf_reward_tasks where task_code like 'TG-%')x),
  'submissions',(select coalesce(jsonb_agg(x order by x.created_at asc),'[]'::jsonb) from (select s.id,s.task_id,s.member_profile_id,s.submission_date,s.proof_note,s.evidence_url,s.status,s.points_awarded,s.created_at,s.review_note,t.title task_title,t.points_reward,g.mobile,g.telegram_user_id from public.sbpf_reward_submissions s join public.sbpf_telegram_guest_accounts g on g.auth_user_id=s.member_profile_id join public.sbpf_reward_tasks t on t.id=s.task_id)x),
  'referrals',(select coalesce(jsonb_agg(x order by x.created_at desc),'[]'::jsonb) from (select r.id,r.qualified_guest_id,r.beneficiary_guest_id,r.level_number,r.coins,r.created_at,q.mobile qualified_mobile,b.mobile beneficiary_mobile from public.sbpf_telegram_referral_rewards r join public.sbpf_telegram_guest_accounts q on q.id=r.qualified_guest_id join public.sbpf_telegram_guest_accounts b on b.id=r.beneficiary_guest_id)x)
 ) into v_result;
 return v_result;
end;
$$;
revoke all on function public.sbpf_telegram_admin_dashboard() from public,anon;
grant execute on function public.sbpf_telegram_admin_dashboard() to authenticated;

create or replace function public.sbpf_telegram_guest_list_tasks()
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_result jsonb;
begin
 if v_uid is null or not exists(select 1 from public.sbpf_telegram_guest_accounts g where g.auth_user_id=v_uid) then raise exception 'TELEGRAM_GUEST_LOGIN_REQUIRED' using errcode='42501'; end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',t.id,'task_code',t.task_code,'task_name',t.task_name,'title',t.title,'description',t.description,'task_type',t.task_type,'points_reward',t.points_reward,'video_url',t.video_url,'evidence_required',t.evidence_required,'status',t.status,'starts_at',t.starts_at,'ends_at',t.ends_at,'my_submissions',(select coalesce(jsonb_agg(jsonb_build_object('id',s.id,'status',s.status,'proof_note',s.proof_note,'created_at',s.created_at,'review_note',s.review_note) order by s.created_at desc),'[]'::jsonb) from public.sbpf_reward_submissions s where s.task_id=t.id and s.member_profile_id=v_uid)) order by t.created_at desc),'[]'::jsonb) into v_result
 from public.sbpf_reward_tasks t where t.task_code like 'TG-%' and t.status='published' and coalesce(t.starts_at,t.created_at)<=now() and (t.ends_at is null or t.ends_at>now());
 return v_result;
end;
$$;
revoke all on function public.sbpf_telegram_guest_list_tasks() from public,anon;
grant execute on function public.sbpf_telegram_guest_list_tasks() to authenticated;
commit;