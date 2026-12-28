-- Secure Telegram guest profile lookup and private avatar storage.
create or replace function public.sbpf_telegram_guest_profile()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_uid uuid := auth.uid();
  v_session_id uuid := nullif(auth.jwt()->>'session_id','')::uuid;
  v_guest_id uuid;
begin
  if v_uid is null or v_session_id is null then
    raise exception 'LOGIN_REQUIRED' using errcode = '42501';
  end if;
  if not exists (
    select 1 from auth.sessions s
    where s.id = v_session_id and s.user_id = v_uid
  ) then
    raise exception 'ACTIVE_AUTH_SESSION_REQUIRED' using errcode = '42501';
  end if;
  select g.id into v_guest_id
  from public.sbpf_telegram_guest_accounts g
  where g.auth_user_id = v_uid;
  if v_guest_id is null then
    raise exception 'TELEGRAM_GUEST_ACCOUNT_REQUIRED' using errcode = '42501';
  end if;
  return jsonb_build_object('guest_id', v_guest_id);
end;
$function$;

revoke all on function public.sbpf_telegram_guest_profile() from public, anon;
grant execute on function public.sbpf_telegram_guest_profile() to authenticated;

create or replace function public.sbpf_is_telegram_guest(p_uid uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
  select p_uid is not null
    and p_uid = auth.uid()
    and exists (
      select 1 from public.sbpf_telegram_guest_accounts g
      where g.auth_user_id = p_uid
    );
$function$;

revoke all on function public.sbpf_is_telegram_guest(uuid) from public, anon;
grant execute on function public.sbpf_is_telegram_guest(uuid) to authenticated;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'sbpf-telegram-guest-avatars',
  'sbpf-telegram-guest-avatars',
  false,
  3145728,
  array['image/jpeg','image/png','image/webp']
)
on conflict (id) do update set
  public = false,
  file_size_limit = 3145728,
  allowed_mime_types = array['image/jpeg','image/png','image/webp'];

drop policy if exists "Telegram guest avatar read own" on storage.objects;
create policy "Telegram guest avatar read own"
on storage.objects for select to authenticated
using (
  bucket_id = 'sbpf-telegram-guest-avatars'
  and (storage.foldername(name))[1] = (select auth.uid())::text
  and public.sbpf_is_telegram_guest((select auth.uid()))
);

drop policy if exists "Telegram guest avatar insert own" on storage.objects;
create policy "Telegram guest avatar insert own"
on storage.objects for insert to authenticated
with check (
  bucket_id = 'sbpf-telegram-guest-avatars'
  and (storage.foldername(name))[1] = (select auth.uid())::text
  and public.sbpf_is_telegram_guest((select auth.uid()))
);

drop policy if exists "Telegram guest avatar update own" on storage.objects;
create policy "Telegram guest avatar update own"
on storage.objects for update to authenticated
using (
  bucket_id = 'sbpf-telegram-guest-avatars'
  and (storage.foldername(name))[1] = (select auth.uid())::text
  and public.sbpf_is_telegram_guest((select auth.uid()))
)
with check (
  bucket_id = 'sbpf-telegram-guest-avatars'
  and (storage.foldername(name))[1] = (select auth.uid())::text
  and public.sbpf_is_telegram_guest((select auth.uid()))
);
