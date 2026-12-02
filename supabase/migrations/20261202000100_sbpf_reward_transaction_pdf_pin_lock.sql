-- Reward Zone: independent transaction-PDF PIN lock and Main Admin unlock.
-- This migration is staged on a feature branch only; it is NOT applied to production.
begin;

create table if not exists public.sbpf_reward_pdf_download_locks (
  member_profile_id uuid primary key references auth.users(id) on delete cascade,
  failed_attempts integer not null default 0 check (failed_attempts between 0 and 3),
  is_locked boolean not null default false,
  locked_at timestamptz,
  unlocked_at timestamptz,
  unlocked_by uuid references auth.users(id),
  updated_at timestamptz not null default now()
);

alter table public.sbpf_reward_pdf_download_locks enable row level security;
revoke all on public.sbpf_reward_pdf_download_locks from anon, authenticated;
revoke all on public.sbpf_reward_pdf_download_locks from public;

create or replace function public.sbpf_reward_verify_pdf_pin(p_pin text)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_uid uuid := auth.uid();
  v_member public.members%rowtype;
  v_wallet public.sbpf_reward_wallets%rowtype;
  v_lock public.sbpf_reward_pdf_download_locks%rowtype;
  v_failed integer;
  v_ledger jsonb;
  v_ledger_balance bigint;
  v_reserved bigint;
  v_available bigint;
begin
  if v_uid is null or not public.sbpf_member_session_is_active() then
    raise exception 'ACTIVE_MEMBER_SESSION_REQUIRED' using errcode='42501';
  end if;
  if p_pin is null or p_pin !~ '^[0-9]{4}$' then
    raise exception 'PIN_MUST_BE_4_DIGITS' using errcode='22023';
  end if;

  select * into v_member
  from public.members m
  where m.user_id=v_uid
    and m.status='active'
    and m.membership_status='active'
    and m.payment_status='paid'
    and m.kyc_status='verified'
    and (m.membership_start_date is null or m.membership_start_date <= (now() at time zone 'Asia/Kolkata')::date)
    and (m.membership_end_date is null or m.membership_end_date >= (now() at time zone 'Asia/Kolkata')::date)
  limit 1;
  if not found then raise exception 'VERIFIED_ACTIVE_MEMBER_REQUIRED'; end if;

  if not exists (
    select 1 from public.member_annual_verifications av
    where av.member_row_id=v_member.id
      and av.verification_year=extract(year from (now() at time zone 'Asia/Kolkata'))::integer
      and av.status='verified'
      and (av.valid_until is null or av.valid_until >= (now() at time zone 'Asia/Kolkata')::date)
  ) then raise exception 'ANNUAL_VERIFICATION_REQUIRED'; end if;

  if not exists (
    select 1 from public.member_service_access msa
    where msa.member_row_id=v_member.id
      and msa.service_code='rewards_zone'
      and msa.access_status='active'
      and (msa.expires_at is null or msa.expires_at>now())
  ) then raise exception 'REWARDS_ZONE_ACCESS_REQUIRED'; end if;

  select * into v_wallet
  from public.sbpf_reward_wallets w
  where w.member_profile_id=v_uid
  for update;
  if not found or v_wallet.wallet_status <> 'active' or v_wallet.pin_hash is null then
    raise exception 'ACTIVE_PINNED_WALLET_REQUIRED';
  end if;
  if v_wallet.pin_locked_until is not null and v_wallet.pin_locked_until>now() then
    raise exception 'WALLET_PIN_TEMPORARILY_LOCKED';
  end if;

  insert into public.sbpf_reward_pdf_download_locks(member_profile_id)
  values(v_uid) on conflict(member_profile_id) do nothing;
  select * into v_lock
  from public.sbpf_reward_pdf_download_locks
  where member_profile_id=v_uid
  for update;
  if v_lock.is_locked then
    return jsonb_build_object('success',false,'locked',true,'code','PDF_DOWNLOAD_LOCKED');
  end if;

  if extensions.crypt(p_pin,v_wallet.pin_hash) <> v_wallet.pin_hash then
    v_failed := least(v_lock.failed_attempts+1,3);
    update public.sbpf_reward_pdf_download_locks
      set failed_attempts=v_failed,
          is_locked=(v_failed>=3),
          locked_at=case when v_failed>=3 then coalesce(locked_at,now()) else locked_at end,
          updated_at=now()
    where member_profile_id=v_uid;
    return jsonb_build_object(
      'success',false,'locked',(v_failed>=3),
      'remaining_attempts',greatest(3-v_failed,0),
      'code',case when v_failed>=3 then 'PDF_DOWNLOAD_LOCKED' else 'INVALID_WALLET_PIN' end
    );
  end if;

  update public.sbpf_reward_pdf_download_locks
    set failed_attempts=0,updated_at=now()
  where member_profile_id=v_uid;

  select coalesce(sum(l.points_delta),0)::bigint into v_ledger_balance
  from public.sbpf_reward_wallet_ledger l
  where l.member_profile_id=v_uid;

  select
    coalesce((select sum(t.amount) from public.sbpf_reward_wallet_transfers t
      where t.sender_profile_id=v_uid and t.status='pending'),0)
    + coalesce((select sum(r.points_requested) from public.sbpf_reward_redemptions r
      where r.member_profile_id=v_uid and r.status in ('pending','approved')),0)
    + coalesce((select sum(o.coins_cost) from public.sbpf_reward_product_orders o
      where o.member_profile_id=v_uid and o.status='pending'),0)
  into v_reserved;
  v_available := v_ledger_balance - coalesce(v_reserved,0);

  select coalesce(jsonb_agg(jsonb_build_object(
    'transaction_id',q.id,
    'transaction_date',q.created_at,
    'reference_id',q.reference_id,
    'entry_type',q.entry_type,
    'description',q.description,
    'coin_change',q.points_delta,
    'ledger_running_balance',q.running_balance
  ) order by q.created_at,q.id),'[]'::jsonb)
  into v_ledger
  from (
    select l.id,l.created_at,l.reference_id,l.entry_type,l.description,l.points_delta,
      sum(l.points_delta) over(order by l.created_at,l.id rows between unbounded preceding and current row)::bigint as running_balance
    from public.sbpf_reward_wallet_ledger l
    where l.member_profile_id=v_uid
  ) q;

  return jsonb_build_object(
    'success',true,
    'locked',false,
    'member_id',v_member.member_id,
    'member_name',v_member.full_name,
    'generated_at',now(),
    'transaction_count',jsonb_array_length(v_ledger),
    'ledger_balance',v_ledger_balance,
    'reserved_coins',coalesce(v_reserved,0),
    'available_balance',v_available,
    'transactions',v_ledger
  );
end;
$function$;

create or replace function public.sbpf_admin_unlock_reward_pdf_download(p_member_profile_id uuid,p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_lock public.sbpf_reward_pdf_download_locks%rowtype;
begin
  if auth.uid() is null or not exists (
    select 1
    from public.sbpf_admin_user_roles ur
    where ur.user_id=auth.uid()
      and ur.role_key='super_admin'
      and ur.is_active=true
      and (ur.expires_at is null or ur.expires_at>now())
  ) then
    raise exception 'MAIN_ADMIN_ONLY' using errcode='42501';
  end if;
  if p_member_profile_id is null then
    raise exception 'MEMBER_PROFILE_REQUIRED' using errcode='22023';
  end if;
  if p_note is not null and length(btrim(p_note))>500 then
    raise exception 'NOTE_TOO_LONG' using errcode='22023';
  end if;

  insert into public.sbpf_reward_pdf_download_locks(member_profile_id)
  values(p_member_profile_id) on conflict(member_profile_id) do nothing;
  select * into v_lock
  from public.sbpf_reward_pdf_download_locks
  where member_profile_id=p_member_profile_id
  for update;

  update public.sbpf_reward_pdf_download_locks
    set failed_attempts=0,is_locked=false,locked_at=null,
        unlocked_at=now(),unlocked_by=auth.uid(),updated_at=now()
  where member_profile_id=p_member_profile_id;

  insert into public.sbpf_audit_log(action,module_key,actor_user_id,entity_type,entity_id,metadata,created_at)
  values(
    'reward_pdf_download_unlocked','reward_zone',auth.uid(),
    'member_profile',p_member_profile_id::text,
    jsonb_build_object('note',nullif(btrim(p_note),''),'previously_locked',v_lock.is_locked),
    now()
  );

  return jsonb_build_object('success',true,'member_profile_id',p_member_profile_id,'unlocked',true);
end;
$function$;


create or replace function public.sbpf_admin_reward_pdf_download_lock_queue()
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare v_rows jsonb;
begin
  if auth.uid() is null or not exists (
    select 1 from public.sbpf_admin_user_roles ur
    where ur.user_id=auth.uid()
      and ur.role_key='super_admin'
      and ur.is_active=true
      and (ur.expires_at is null or ur.expires_at>now())
  ) then
    raise exception 'MAIN_ADMIN_ONLY' using errcode='42501';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'member_profile_id',l.member_profile_id,
    'member_id',m.member_id,
    'member_name',m.full_name,
    'failed_attempts',l.failed_attempts,
    'locked_at',l.locked_at
  ) order by l.locked_at desc),'[]'::jsonb)
  into v_rows
  from public.sbpf_reward_pdf_download_locks l
  join public.members m on m.user_id=l.member_profile_id
  where l.is_locked=true;
  return v_rows;
end;
$function$;

revoke all on function public.sbpf_admin_reward_pdf_download_lock_queue() from public,anon;
grant execute on function public.sbpf_admin_reward_pdf_download_lock_queue() to authenticated;

revoke all on function public.sbpf_reward_verify_pdf_pin(text) from public,anon;
revoke all on function public.sbpf_admin_unlock_reward_pdf_download(uuid,text) from public,anon;
grant execute on function public.sbpf_reward_verify_pdf_pin(text) to authenticated;
grant execute on function public.sbpf_admin_unlock_reward_pdf_download(uuid,text) to authenticated;

commit;
