-- Atomically count failed Telegram PIN attempts so parallel requests cannot bypass lockout.
create or replace function public.tg_record_failed_pin_attempt(p_guest_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $fn$
declare
  v_attempts integer;
  v_locked_until timestamptz;
begin
  update public.tg_guest_accounts
  set failed_attempts = failed_attempts + 1,
      locked_until = case
        when failed_attempts + 1 >= 5 then now() + interval '15 minutes'
        else null
      end,
      updated_at = now()
  where id = p_guest_id
    and (locked_until is null or locked_until <= now())
  returning failed_attempts, locked_until into v_attempts, v_locked_until;

  if not found then
    select failed_attempts, locked_until
      into v_attempts, v_locked_until
    from public.tg_guest_accounts
    where id = p_guest_id;
    return jsonb_build_object(
      'locked', true,
      'failed_attempts', coalesce(v_attempts, 0),
      'locked_until', v_locked_until
    );
  end if;

  return jsonb_build_object(
    'locked', v_locked_until is not null,
    'failed_attempts', v_attempts,
    'locked_until', v_locked_until
  );
end;
$fn$;

revoke all on function public.tg_record_failed_pin_attempt(uuid) from public, anon, authenticated;
grant execute on function public.tg_record_failed_pin_attempt(uuid) to service_role;
