-- Behavioral integration test for Telegram-only referral qualification and fractional rewards.
-- Runs inside the isolated PostgreSQL service created by telegram-rewards-validation.yml.
begin;

create temporary table referral_test_guests (
  level_no integer primary key,
  auth_id uuid not null,
  guest_id uuid not null
) on commit drop;

insert into referral_test_guests(level_no, auth_id, guest_id)
select n, gen_random_uuid(), gen_random_uuid()
from generate_series(1,6) n;

insert into auth.users(id)
select auth_id from referral_test_guests;

insert into public.sbpf_telegram_guest_accounts
  (id, telegram_user_id, auth_user_id, mobile, referral_code, pin_salt, pin_hash, created_at, updated_at)
select guest_id, 900000000000 + level_no, auth_id,
       '+9199000000' || lpad(level_no::text,2,'0'),
       'TST' || lpad(level_no::text, 9, '0'),
       'test-salt', 'test-hash', now(), now()
from referral_test_guests;

-- Link a five-level chain. Levels 1-4 are qualified; level 5 is deliberately not.
update public.sbpf_telegram_guest_accounts g
set referred_by_guest_id = parent.guest_id,
    first_day_qualified_at = case when child.level_no between 2 and 5 then now() else null end
from referral_test_guests child
join referral_test_guests parent on parent.level_no = child.level_no - 1
where g.id = child.guest_id;

-- The sixth account is the new referral member; it must qualify only after task approval.
insert into public.sbpf_reward_tasks(id, task_code, title, task_type, status, starts_at, ends_at, created_at)
values (gen_random_uuid(), 'TG-TEST-QUALIFY', 'Telegram qualification test', 'daily_task', 'published', now() - interval '1 day', null, now() - interval '1 day');

insert into public.sbpf_reward_submissions(task_id, member_profile_id, submission_date, status)
select t.id, g.auth_id, (now() at time zone 'Asia/Kolkata')::date, 'pending'
from public.sbpf_reward_tasks t
cross join referral_test_guests g
where g.level_no = 6;

update public.sbpf_reward_submissions
set status = 'approved',
    points_awarded = 0,
    reviewed_by = (select auth_id from referral_test_guests where level_no = 5),
    reviewed_at = now()
where member_profile_id = (select auth_id from referral_test_guests where level_no = 6);

do $$
declare
  v_count integer;
  v_level4_guest uuid;
  v_level4_auth uuid;
  v_session uuid := gen_random_uuid();
  v_snapshot jsonb;
begin
  if not exists (
    select 1 from public.sbpf_telegram_guest_accounts
    where auth_user_id = (select auth_id from referral_test_guests where level_no = 6)
      and first_day_qualified_at is not null
  ) then
    raise exception 'Guest was not qualified after all required tasks were approved';
  end if;

  select count(*) into v_count
  from public.sbpf_telegram_referral_rewards
  where qualified_guest_id = (select guest_id from referral_test_guests where level_no = 6);
  if v_count <> 4 then
    raise exception 'Expected exactly 4 qualified uplines to be rewarded; got %', v_count;
  end if;

  if exists (
    select 1 from public.sbpf_telegram_referral_rewards
    where beneficiary_guest_id = (select guest_id from referral_test_guests where level_no = 1)
  ) then
    raise exception 'Unqualified fifth-level upline received a referral reward';
  end if;

  if not exists (
    select 1 from public.sbpf_telegram_referral_rewards r
    join referral_test_guests g on g.guest_id = r.beneficiary_guest_id
    where g.level_no = 5 and r.level_number = 1 and r.coins = 50.00
  ) or not exists (
    select 1 from public.sbpf_telegram_referral_rewards r
    join referral_test_guests g on g.guest_id = r.beneficiary_guest_id
    where g.level_no = 2 and r.level_number = 4 and r.coins = 6.25
  ) then
    raise exception 'Referral reward values or level mapping are incorrect';
  end if;

  perform public.sbpf_telegram_guest_award_referral_chain(
    (select guest_id from referral_test_guests where level_no = 6)
  );
  select count(*) into v_count
  from public.sbpf_telegram_referral_rewards
  where qualified_guest_id = (select guest_id from referral_test_guests where level_no = 6);
  if v_count <> 4 then
    raise exception 'Repeated award call duplicated referral rewards';
  end if;

  select guest_id, auth_id into v_level4_guest, v_level4_auth
  from referral_test_guests where level_no = 2;
  insert into public.sbpf_reward_wallets(member_profile_id, wallet_status, pin_hash)
  values (v_level4_auth, 'active', 'test-pin-hash');

  insert into auth.sessions(id, user_id) values (v_session, v_level4_auth);
  perform set_config('request.jwt.claim.sub', v_level4_auth::text, true);
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_level4_auth, 'session_id', v_session)::text, true);

  v_snapshot := public.sbpf_telegram_guest_wallet_snapshot();
  if (v_snapshot->>'total_balance')::numeric <> 6.25 then
    raise exception 'Fractional referral coins missing from guest wallet snapshot: %', v_snapshot;
  end if;
end;
$$;

rollback;
