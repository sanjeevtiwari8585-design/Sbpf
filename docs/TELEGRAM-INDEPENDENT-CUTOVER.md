# Telegram Rewards — Independent Data Cutover Runbook

## Current production state

The live Mini App is still using the legacy sbpf-telegram-guest-auth endpoint and legacy sbpf_telegram_* / sbpf_reward_* tables. Do not remove or alter those objects during the staged migration.

The audited production snapshot on 2026-12-28:
- 2 Telegram guest accounts
- 1 Telegram admin
- 1 published Telegram task
- 0 Telegram task submissions
- 0 Telegram referral reward rows
- 2 guest-linked SBPF wallet rows
- 0 guest-linked SBPF wallet-ledger rows

The existing shared SBPF wallet balance is not copied into the new Telegram wallet. New Telegram wallets are initialized at zero. Legacy tables and functions remain intact for rollback.

## Isolation boundary

This PR is a safe logical separation inside the currently used SBPF Supabase project: Telegram gets its own tables, RPCs, guest identities, admin access and wallet ledger. It does not read or write SBPF member/wallet tables after cutover.

This design intentionally remains inside the existing SBPF Supabase project, as directed. Telegram data and wallet operations are logically isolated with Telegram-only tables, RPCs, Edge Function paths and RLS; they do not read or write SBPF member or Rewards wallet tables after cutover. Shared project infrastructure (Supabase Auth, project URL and project keys) remains shared by design. Do not create or migrate to another Supabase project or Organization.

## Staged implementation

1. 20261228143200_telegram_independent_wallet_foundation_v2.sql
   - Creates Telegram-only guest, admin, category, task, submission, referral, wallet and ledger tables.
   - Adds Telegram-only profile, task-list, wallet-snapshot and referral-status RPCs.
   - Adds RLS and private avatar storage.
   - Does not modify legacy tables or functions.

2. 20261228143300_telegram_guest_data_backfill_v2.sql
   - Copies the two existing Telegram guest identities and the existing Telegram admin into the new tables.
   - Copies Telegram-facing categories and TG-% tasks.
   - Does not copy SBPF wallet or ledger rows.

3. supabase/functions/tg-telegram-guest-auth/index.ts
   - New guest auth endpoint accepts only mobile number and 4-digit PIN.
   - Does not require Telegram initData, Telegram ID, OTP or Magic Link.
   - Looks up existing accounts by unique mobile number; new accounts are created without a Telegram user ID.
   - Keeps PBKDF2 PIN hashing, failed-attempt lockout and Telegram-only wallet isolation.

4. 20261228143400_telegram_admin_rpcs_v2.sql
   - Adds Telegram-only admin dashboard, task creation/status and submission review RPCs.
   - Approved task points are credited only to tg_wallet_ledger.
   - Five-level referral rewards are issued only after the referred guest completes all first-day tasks; payout rates remain 50, 25, 12.50, 6.25 and 3 coins.

5. 20261228143500_telegram_admin_read_role_hardening.sql
   - Restricts category/task/submission reads to guests and authorized admin/reviewer roles; support cannot use broad reviewer reads.

6. 20261228143600_telegram_mobile_pin_login.sql
   - Makes the legacy Telegram ID nullable and canonicalizes existing Indian mobile numbers to the 10-digit login format.

7. telegram-rewards/index.html
   - Staged guest frontend switches to the new mobile + PIN login endpoint, Telegram-only RPCs, category table and avatar bucket.

8. telegram-admin/index.html
   - Staged admin frontend switches to Telegram-only admin RPCs.

## Production cutover gates

Do not apply this PR to production until all are true:
- GitHub Actions database contract and Deno static checks pass.
- All five migrations pass on a disposable PostgreSQL/Supabase database in timestamp order.
- Existing guest accounts can log in using mobile number and 4-digit PIN, without Telegram initData or Telegram ID verification.
- A fresh Telegram account can register and receive a zero-balance Telegram wallet.
- A test task submission remains pending until an admin approves it.
- Referral sharing stays disabled until every required first-day task is approved.
- A referred user is not credited until their first-day qualification rule is satisfied.
- Wallet snapshot reads only Telegram ledger and Telegram referral rewards.
- RLS tests prove one guest cannot read another guest's data.

## Controlled release sequence

1. Apply all five additive Telegram migrations in timestamp order: 20261228143200, 20261228143300, 20261228143400, 20261228143500 and 20261228143600.
2. Verify counts in tg_guest_accounts, tg_admins, tg_categories, tg_tasks and confirm no SBPF wallet/ledger rows were copied.
3. Verify the copied admin can open the isolated Telegram Admin dashboard.
4. Configure server-side TG_GUEST_AUTH_SECRET (at least 32 random characters) for tg-telegram-guest-auth, then deploy it with gateway JWT verification disabled. TELEGRAM_BOT_TOKEN is not required by the mobile/PIN login endpoint. Never place server secrets in frontend code. The guest auth secret is used only to derive an internal Supabase password after the mobile/PIN check.
5. Test the new auth endpoint and all Telegram-only guest/admin RPCs.
6. Publish the frontend build that calls the new endpoint and RPCs.
7. Verify login, profile, tasks, referral eligibility, five-level payout and wallet from inside Telegram.
8. Keep the old functions/tables until the new path has been stable and explicitly approved for cleanup.

## Rollback

- Restore the previous frontend build that calls the legacy endpoints.
- Leave legacy sbpf-telegram-guest-auth, tables and RPCs untouched.
- Do not drop the new Telegram tables during rollback; they are additive and can be investigated safely.
- Never copy a Telegram wallet balance into an SBPF member wallet or vice versa.