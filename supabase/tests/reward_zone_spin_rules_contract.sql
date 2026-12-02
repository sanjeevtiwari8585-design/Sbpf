-- Static contract checks for the approved SBPF Spin & Win rules.
-- Run only after applying 20261202162100_sbpf_spin_wheel_one_free_daily.sql
-- to a disposable/local test database or an approved Supabase development branch.

do $test$
declare
  v_definition text;
  v_constraint text;
  v_function regprocedure := 'public.sbpf_spin_wheel(smallint)'::regprocedure;
begin
  select pg_get_functiondef(v_function) into v_definition;

  if position('v_count >= 1' in v_definition) = 0 then
    raise exception 'Spin contract failed: more than one spin may be allowed in 24 hours';
  end if;
  if position('interval ''24 hours''' in v_definition) = 0 then
    raise exception 'Spin contract failed: 24-hour cooldown is missing';
  end if;
  if position('when v_roll < 2500 then 10' in v_definition) = 0
     or position('when v_roll < 5000 then 40' in v_definition) = 0
     or position('when v_roll < 7500 then 50' in v_definition) = 0
     or position('else 100' in v_definition) = 0 then
    raise exception 'Spin contract failed: four equal 25 percent prizes are not configured';
  end if;
  if position('interval ''3 hours''' in v_definition) > 0
     or position('v_count >= 8' in v_definition) > 0 then
    raise exception 'Spin contract failed: legacy cooldown or eight-spin limit remains';
  end if;
  if position('''spin_reward''' in v_definition) = 0
     or position('points_delta' in v_definition) = 0 then
    raise exception 'Spin contract failed: positive wallet reward ledger entry is missing';
  end if;

  select pg_get_constraintdef(c.oid)
    into v_constraint
  from pg_constraint c
  where c.conrelid = 'public.sbpf_reward_spins'::regclass
    and c.conname = 'sbpf_reward_spins_prize_coins_check';

  if v_constraint is null
     or position('10' in v_constraint) = 0
     or position('40' in v_constraint) = 0
     or position('50' in v_constraint) = 0
     or position('100' in v_constraint) = 0 then
    raise exception 'Spin contract failed: prize constraint does not allow all approved prizes';
  end if;

  if has_function_privilege('anon', v_function, 'EXECUTE') then
    raise exception 'Spin security failed: anon must not execute the spin RPC';
  end if;
  if not has_function_privilege('authenticated', v_function, 'EXECUTE') then
    raise exception 'Spin security failed: authenticated must retain spin RPC access';
  end if;

  raise notice 'SBPF Spin & Win one-free-spin/24-hour contract checks passed.';
end;
$test$;
