-- Guest-only wallet read surface. Does not weaken or replace member wallet RPC.
-- Requires a valid Supabase Auth session AND a server-created Telegram guest identity.
create or replace function public.sbpf_telegram_guest_wallet_snapshot()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_uid uuid := auth.uid();
  v_session_id uuid := nullif(auth.jwt()->>'session_id','')::uuid;
  v_wallet public.sbpf_reward_wallets%rowtype;
  v_balance bigint;
  v_reserved bigint;
  v_ledger jsonb;
begin
  if v_uid is null or v_session_id is null then
    raise exception 'LOGIN_REQUIRED' using errcode = '42501';
  end if;
  if not exists (select 1 from auth.sessions s where s.id = v_session_id and s.user_id = v_uid) then
    raise exception 'ACTIVE_AUTH_SESSION_REQUIRED' using errcode = '42501';
  end if;
  if not exists (select 1 from public.sbpf_telegram_guest_accounts g where g.auth_user_id = v_uid) then
    raise exception 'TELEGRAM_GUEST_ACCOUNT_REQUIRED' using errcode = '42501';
  end if;

  select * into v_wallet from public.sbpf_reward_wallets where member_profile_id = v_uid;
  if not found then
    return jsonb_build_object('wallet_created', false, 'balance', 0, 'total_balance', 0,
      'reserved_balance', 0, 'wallet_status', 'not_created', 'ledger', '[]'::jsonb);
  end if;

  select coalesce(sum(l.points_delta), 0)::bigint into v_balance
  from public.sbpf_reward_wallet_ledger l where l.member_profile_id = v_uid;

  select
    coalesce((select sum(t.amount) from public.sbpf_reward_wallet_transfers t
      where t.sender_profile_id = v_uid and t.status = 'pending'), 0)
    + coalesce((select sum(r.points_requested) from public.sbpf_reward_redemptions r
      where r.member_profile_id = v_uid and r.status = 'pending'), 0)
    + coalesce((select sum(o.coins_cost) from public.sbpf_reward_product_orders o
      where o.member_profile_id = v_uid and o.status = 'pending'), 0)
  into v_reserved;

  select coalesce(jsonb_agg(jsonb_build_object(
    'entry_type', q.entry_type, 'points_delta', q.points_delta,
    'description', q.description, 'created_at', q.created_at
  ) order by q.created_at desc), '[]'::jsonb)
  into v_ledger
  from (
    select l.entry_type, l.points_delta, l.description, l.created_at
    from public.sbpf_reward_wallet_ledger l
    where l.member_profile_id = v_uid order by l.created_at desc limit 8
  ) q;

  return jsonb_build_object(
    'wallet_created', true, 'wallet_status', v_wallet.wallet_status,
    'balance', greatest(0, v_balance - v_reserved), 'total_balance', v_balance,
    'reserved_balance', v_reserved, 'pin_set', v_wallet.pin_hash is not null,
    'ledger', v_ledger
  );
end;
$function$;

revoke all on function public.sbpf_telegram_guest_wallet_snapshot() from public, anon;
grant execute on function public.sbpf_telegram_guest_wallet_snapshot() to authenticated;
