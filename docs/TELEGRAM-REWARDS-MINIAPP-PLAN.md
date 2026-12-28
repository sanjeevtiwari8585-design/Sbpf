# SBPF Rewards Telegram Mini App — Integration Plan

## Goal
Expose the existing SBPF Rewards Zone inside Telegram as a Telegram Mini App. This is an integration project, not a second rewards platform.

## Existing production components confirmed
- Supabase project: `dxowhzghrdghfzoggorx`
- Existing public site repository: `sanjeevtiwari8585-design/Sbpf`
- Existing member authentication/session model is Supabase Auth; the current rewards page reads the existing `sbpf_access_token` from localStorage.
- Existing Rewards UI: `rewards.html`; video earning UI: `watch-earn.html`.
- Existing wallet/RPC workflows include `sbpf_wallet_balance`, `sbpf_wallet_create`, `sbpf_wallet_setup_pin`, `sbpf_claim_reward_task`, `sbpf_spin_wheel`, `sbpf_watch_start`, `sbpf_watch_heartbeat`, and `sbpf_watch_complete`.
- Existing tables include `sbpf_reward_wallets`, `sbpf_reward_wallet_ledger`, `sbpf_reward_tasks`, `sbpf_reward_submissions`, `sbpf_reward_spins`, `sbpf_reward_redemptions`, and `sbpf_watch_sessions`.
- There are currently no Telegram-specific tables or Telegram-specific Edge Functions.
- Existing member-id-login Edge Function is retired (HTTP 410); do not build the Telegram integration around that legacy login path. Reuse the supported, current Supabase member authentication and verification process.

## Non-negotiable data-safety rules
1. Do not create a second wallet, coin balance, reward ledger, spin history, or task system.
2. Do not write to wallet or ledger tables from Telegram client code.
3. Do not trust Telegram username, display name, or client-supplied Telegram user ID as proof of identity.
4. Verify Telegram Mini App `initData` server-side using the bot token, with a short auth-date freshness window and constant-time hash comparison.
5. Link a Telegram account to an existing SBPF Supabase user only after the member has authenticated through the existing SBPF site and completed a one-time, short-lived, single-use linking challenge.
6. Keep all existing RLS policies and reward RPCs as the authorization boundary. The Telegram gateway may call existing member-scoped RPCs only after securely resolving the linked Supabase user.
7. Keep service-role credentials and Telegram bot token in Supabase Edge Function secrets only; never put them in HTML, JavaScript, Git, or Telegram start parameters.
8. Sandbox/test flows must not alter live member balances, real payment records, or production reward history.

## Proposed flow
1. User opens the Telegram bot's Mini App.
2. The Mini App sends raw Telegram `initData` to a new Supabase Edge Function.
3. The Edge Function validates Telegram's signature and freshness.
4. If no Telegram link exists, the user is asked to sign in to the existing SBPF member portal and create a one-time linking challenge. The challenge is stored hashed, expires quickly, and can be redeemed once only.
5. After link completion, the Edge Function maps the verified Telegram identity to the existing Supabase Auth user. Unique constraints prevent one Telegram account from linking to multiple SBPF accounts and vice versa.
6. The Mini App receives a short-lived app session or narrowly scoped access token. It never receives the service-role key.
7. The gateway reads wallet balance/history and invokes existing task, spin, and watch RPCs on behalf of the linked user. All rewards remain in the original SBPF wallet and ledger.

## First-release approach
- Open the existing `rewards.html` page as the Telegram Mini App rather than cloning the Rewards Zone or creating a second wallet UI.
- The Rewards page now includes the Telegram Web Apps SDK and calls `ready()` / `expand()` when opened inside Telegram. It remains a normal web page outside Telegram.
- Existing Supabase member authentication remains the identity source. Telegram `initData` is not treated as a member login token. A separate account-linking feature is optional and must use a verified, short-lived challenge if added later.

## UI scope
- Overview: current coin balance and recent activity.
- Earn & Play: existing published reward tasks.
- Watch & Earn: existing video library and server-verified watch session flow.
- Spin Wheel: display only the approved four-prize configuration and 24-hour eligibility.
- Wallet: ledger, transfers/redemptions only where existing policies permit.
- Reward history and help/support.
- Admin features remain in the existing SBPF Admin Dashboard; no Telegram admin bypass.

## Rule reconciliation blocker — Spin Wheel
The user's previously approved rule is: prizes 10, 40, 50, and 100 Coins, each with 25% probability; one free spin per 24 hours; missed spins do not accumulate; no coin or money is deducted.
The live row in `public.sbpf_spin_wheel_config` is currently `draft` and contains a different legacy configuration (prize groups 10/25/50, 100/200/500, 750/1000/2000, 5000/10000 with group probabilities 50%, 47%, 2.99%, 0.01%). More importantly, the current `public.sbpf_spin_wheel(smallint)` RPC does not read that config: it hardcodes 12 legacy prize outcomes, allows up to 8 spins in 24 hours, and enforces a 3-hour cooldown. This conflicts with the approved four prizes and one free spin every 24 hours. Do not expose or activate Spin Wheel in Telegram until both the config and RPC are reconciled and tested in a sandbox, then applied through a reviewed migration and explicit production release approval.

## Current audit findings
- The rewards schema and server-side reward RPCs exist.
- No Telegram-specific schema or Edge Function exists yet.
- The main reward tables were reported as empty in the initial audit; this does not prove all related video/member tables are empty.
- The spin config is draft and conflicts with the approved rule above.
- A live Telegram Bot token is not available in this integration workflow yet. It must be entered as a Supabase Edge Function secret, never committed to Git.

## Delivery sequence
1. Create and review Telegram integration branch (done: `feature/telegram-rewards-miniapp`).
2. Finish schema/RPC/security audit for the exact member-link and wallet functions.
3. Implement the one-time member-link challenge and Telegram verification Edge Function.
4. Build the Mini App shell and connect read-only wallet/task/history views.
5. Connect reward actions through existing secure RPCs.
6. Add Watch & Earn and Spin Wheel only after their server rules pass sandbox tests.
7. Configure the BotFather Mini App URL and menu button.
8. Run authenticated member tests, replay/expiry/duplicate-link tests, RLS tests, and reward idempotency tests.
9. Review and merge to production only after explicit release approval.

## Current status
Planning branch created and Rewards page Telegram SDK shell added. No production database changes, reward writes, live bot settings, or deployments have been made.
