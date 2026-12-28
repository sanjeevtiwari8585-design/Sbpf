# Telegram Rewards — Independent Data Cutover Runbook

## Current production state (2026-12-28)

The additive Telegram data migrations are applied to the existing SBPF Main Supabase project, and the new `tg-telegram-guest-auth` Edge Function is deployed and ACTIVE (version 2, gateway JWT verification disabled because the function performs its own mobile/PIN authentication).

The live Mini App has **not** been switched yet. It must continue using its previous production frontend until the new secret configuration and end-to-end guest/admin checks are completed. The legacy `sbpf-telegram-guest-auth` function remains ACTIVE and unchanged.

Latest read-only production audit:
- 2 Telegram guest accounts in the new `tg_*` namespace
- 1 Telegram admin
- 1 published Telegram task
- 2 new Telegram wallet rows
- 0 Telegram wallet-ledger rows (no balances were copied)
- 2 retained legacy Telegram ID links (not used for the new login)
- 0 mobile-verified flags (mobile is an identifier only; no OTP verification)

Do not remove or alter legacy objects during staged migration. New Telegram wallets are independent and start with zero balance. No SBPF member wallet or ledger balance was copied.

## Isolation boundary

This design intentionally remains inside the existing SBPF Supabase project. Telegram data and wallet operations use Telegram-only tables, RPCs, Edge Function paths and RLS. They do not read or write SBPF member or Rewards wallet tables. Shared Supabase Auth, project URL and project credentials remain shared infrastructure by design. Do not create or migrate to another Supabase project or Organization.

## Staged implementation

1. `20261228143200_telegram_independent_wallet_foundation_v2.sql`
   - Creates Telegram-only guest, admin, category, task, submission, referral, wallet and ledger tables.
   - Adds Telegram-only profile, task-list, wallet-snapshot and referral-status RPCs.
   - Adds RLS and private avatar storage.
   - Does not modify legacy tables or functions.

2. `20261228143300_telegram_guest_data_backfill_v2.sql`
   - Copies existing Telegram guest identities, the Telegram admin, Telegram-facing categories and TG tasks.
   - Does not copy SBPF wallet or ledger rows.

3. `supabase/functions/tg-telegram-guest-auth/index.ts`
   - Deployed to Production as ACTIVE version 2.
   - Accepts mobile number and 4-digit PIN only; no Telegram initData, Telegram ID verification, OTP or Magic Link.
   - Existing accounts are looked up by canonical mobile number; new accounts are created without a Telegram user ID.
   - Uses PBKDF2 PIN hashing and an atomic five-attempt/15-minute failed-PIN lockout.

4. `20261228143400_telegram_admin_rpcs_v2.sql`
   - Adds Telegram-only admin dashboard, task creation/status and submission review RPCs.
   - Approved task points are credited only to `tg_wallet_ledger`.
   - Five-level referral rewards are issued only after first-day qualification.

5. `20261228143500_telegram_admin_read_role_hardening.sql`
   - Restricts category/task/submission reads to guests and authorized admin/reviewer roles.

6. `20261228143600_telegram_mobile_pin_login.sql`
   - Makes the legacy Telegram ID nullable and canonicalizes existing Indian mobile numbers to the 10-digit login format.

7. `20261228143700_telegram_avatar_owner_write_policies.sql`
   - Allows an authenticated guest to upload/replace only the avatar in their own UID folder in the private Telegram avatar bucket.
   - Does not grant public access or cross-guest file access.

8. `20261228143800_telegram_atomic_pin_lockout.sql`
   - Moves failed-PIN counting into an atomic database function so concurrent requests cannot race past the five-attempt, 15-minute lockout.
   - The RPC is executable only by the Supabase service role.

9. `20261228143900_telegram_anon_table_grants_hardening.sql`
   - Revokes direct table privileges from `anon` and `PUBLIC` on all `tg_*` tables while retaining authenticated access governed by Telegram RLS.

10. `telegram-rewards/index.html`
   - PR branch frontend uses the new mobile + PIN endpoint, Telegram-only RPCs, category table and avatar bucket.
   - Not yet published to the live Mini App URL.

11. `telegram-admin/index.html`
   - PR branch admin frontend uses Telegram-only admin RPCs.
   - Not yet published to the live Admin Mini App URL.

## Validation completed

- GitHub Actions run 52342983179: database contract job passed, including Telegram isolation, referral behavior, role/RLS checks, avatar storage policies, atomic PIN lockout and migration repeatability.
- GitHub Actions run 52342983179: Deno type-check, mobile/PIN tests and static security checks passed.
- Production migration application succeeded for all seven migrations, including private avatar upload/update policies and atomic PIN lockout.
- Read-only production audit confirms the Telegram avatar bucket remains private and owner-scoped INSERT, SELECT and UPDATE policies are present.
- Production read-only audit confirms the new Telegram guest/admin/task/wallet records.
- Production audit found inherited `anon` table SELECT grants on Telegram tables; an additive hardening migration has now revoked those grants and includes a post-migration assertion.
- New Edge Function deployment is ACTIVE version 2 with atomic PIN lockout RPC integration; its deployed SHA-256 is recorded in the release evidence.
- Live production SQL audit: 2 guest accounts, 2 Telegram wallet rows, 0 Telegram ledger rows, 1 Telegram admin, 1 published task, 0 mobile-verified accounts and 0 qualified guests.
- Atomic lockout RPC exists; authenticated role cannot execute it and service_role can.
- Live RLS policy audit shows guest-owned account, wallet, ledger and referral reads, guest-owned pending submission inserts, and admin/reviewer read paths.
- Legacy auth Edge Function remains ACTIVE and unchanged.

## Remaining release gates

Do not switch the production Mini App until all are true:
- Confirm server-side `TG_GUEST_AUTH_SECRET` (at least 32 random characters) is present without exposing its value.
- Invoke the deployed auth function with a malformed test request and confirm it reaches request validation rather than returning a missing-secret configuration error; then perform controlled existing-account and new-account login tests.
- Verify new guest login, zero-balance wallet creation, profile, task list, task submission and logout/session restoration.
- Verify Admin dashboard, task creation/status and submission review using the isolated admin role.
- Verify referral sharing stays locked until all required first-day tasks are approved, and referral payouts occur only after qualification.
- Verify RLS prevents cross-guest reads and the Telegram wallet snapshot reads only Telegram ledger/reward rows.
- Confirm the production hosting target and rollback deployment before publishing the new guest/admin HTML.

## Controlled release sequence

1. The eight production migrations are applied in timestamp order: 20261228143200, 20261228143300, 20261228143400, 20261228143500, 20261228143600, 20261228143700, 20261228143800 and 20261228143900.
2. Verify the new `tg_*` counts and confirm no SBPF wallet/ledger rows were copied.
3. Configure server-side `TG_GUEST_AUTH_SECRET` (at least 32 random characters) for `tg-telegram-guest-auth`. Do not place it in frontend code or chat. `TELEGRAM_BOT_TOKEN` is not required by this mobile/PIN endpoint.
4. Run the function and full guest/admin end-to-end tests.
5. Publish the guest and admin frontend build only after all gates pass.
6. Verify login, profile, tasks, referral eligibility, payout and wallet from the Telegram Mini App.
7. Keep legacy functions/tables until the new path has been stable and explicitly approved for cleanup.

## Rollback

- Restore the previous frontend build that calls the legacy endpoints.
- Leave legacy `sbpf-telegram-guest-auth`, tables and RPCs untouched.
- Do not drop the new Telegram tables during rollback; they are additive.
- Never copy a Telegram wallet balance into an SBPF member wallet or vice versa.
