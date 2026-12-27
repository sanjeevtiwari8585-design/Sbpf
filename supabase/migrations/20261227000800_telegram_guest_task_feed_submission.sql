begin;
create or replace function public.sbpf_telegram_guest_list_tasks()
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_result jsonb;
begin
 if v_uid is null or not exists(select 1 from public.sbpf_telegram_guest_accounts g where g.auth_user_id=v_uid) then
  raise exception 'TELEGRAM_GUEST_LOGIN_REQUIRED' using errcode='42501';
 end if;
 select coalesce(jsonb_agg(jsonb_build_object(
  'id',t.id,'task_code',t.task_code,'title',t.title,'description',t.description,
  'task_type',t.task_type,'points_reward',t.points_reward,'video_url',t.video_url,
  'evidence_required',t.evidence_required,'status',t.status,
  'my_submissions',(select coalesce(jsonb_agg(jsonb_build_object('id',s.id,'status',s.status,'proof_note',s.proof_note,'created_at',s.created_at,'review_note',s.review_note) order by s.created_at desc),'[]'::jsonb)
    from public.sbpf_reward_submissions s where s.task_id=t.id and s.member_profile_id=v_uid)
 ) order by t.created_at desc),'[]'::jsonb) into v_result
 from public.sbpf_reward_tasks t
 where t.task_code like 'TG-%' and t.status='published'
  and coalesce(t.starts_at,t.created_at)<=now() and (t.ends_at is null or t.ends_at>now());
 return v_result;
end $$;

create or replace function public.sbpf_telegram_guest_submit_task(
 p_task_id uuid,p_proof_note text,p_evidence_url text default null
) returns uuid language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_task public.sbpf_reward_tasks%rowtype; v_id uuid; v_count integer;
begin
 if v_uid is null or not exists(select 1 from public.sbpf_telegram_guest_accounts g where g.auth_user_id=v_uid) then
  raise exception 'TELEGRAM_GUEST_LOGIN_REQUIRED' using errcode='42501';
 end if;
 select * into v_task from public.sbpf_reward_tasks t where t.id=p_task_id and t.task_code like 'TG-%'
  and t.status='published' and coalesce(t.starts_at,t.created_at)<=now() and (t.ends_at is null or t.ends_at>now()) for update;
 if not found then raise exception 'TASK_NOT_AVAILABLE'; end if;
 if length(trim(coalesce(p_proof_note,'')))<3 then raise exception 'PROOF_NOTE_REQUIRED'; end if;
 if v_task.evidence_required and nullif(trim(coalesce(p_evidence_url,'')),'') is null then
  raise exception 'EVIDENCE_URL_REQUIRED';
 end if;
 if p_evidence_url is not null and p_evidence_url !~* '^https?://' then raise exception 'INVALID_EVIDENCE_URL'; end if;
 select count(*) into v_count from public.sbpf_reward_submissions s
 where s.task_id=p_task_id and s.member_profile_id=v_uid
 and (v_task.daily_limit is null or s.submission_date=(now() at time zone 'Asia/Kolkata')::date);
 if v_count>=coalesce(v_task.daily_limit,v_task.max_claims_per_member) then raise exception 'TASK_CLAIM_LIMIT_REACHED'; end if;
 insert into public.sbpf_reward_submissions(task_id,member_profile_id,submission_date,proof_note,evidence_url,status,points_awarded)
 values(p_task_id,v_uid,(now() at time zone 'Asia/Kolkata')::date,trim(p_proof_note),nullif(trim(coalesce(p_evidence_url,'')),''),'pending',0)
 returning id into v_id;
 return v_id;
end $$;
revoke all on function public.sbpf_telegram_guest_list_tasks() from public,anon;
revoke all on function public.sbpf_telegram_guest_submit_task(uuid,text,text) from public,anon;
grant execute on function public.sbpf_telegram_guest_list_tasks() to authenticated;
grant execute on function public.sbpf_telegram_guest_submit_task(uuid,text,text) to authenticated;
commit;