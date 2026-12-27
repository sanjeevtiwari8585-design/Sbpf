# SBPF Rewards Telegram Mini App — Implementation Plan

## Goal
Expose the existing SBPF Rewards experience inside Telegram without creating a second wallet, coin ledger, or reward engine.

## Existing system confirmed
- Git repository: `sanjeevtiwari8585-design/Sbpf`
- Work branch: `feature/sbpf-telegram-rewards-mini-app`
- Existing Supabase project: `dxowhzghrdghfzoggorx` (ACTIVE_HEALTHY)
- Existing member login edge function: `member-id-login`
- Existing reward tables: `sbpf_reward_wallets`, `sbpf_reward_wallet_ledger`, `sbpf_reward_spins`, `sbpf_reward_tasks`, `sbpf_rewards_config`
- Existing reward RPCs include `sbpf_wallet_balance`, `sbpf_spin_wheel`, `sbpf_watch_start`, `sbpf_watch_heartbeat`, and `sbpf_watch_complete`.

## Non-negotiable safety rules
1. Supabase remains the single source of truth.
2. Telegram must never write balances or ledger rows directly.
3. Reward actions must call the existing server-side RPCs after Telegram identity is securely linked to an authenticated SBPF member.
4. Do not alter existing coin balances, ledger history, spin probabilities, or daily limits.
5. Never put the Telegram bot token, Supabase service-role key, or other secrets in client code or Git.
6. Do not accept Telegram `initData` without server-side HMAC validation and freshness checks.
7. Keep the existing member login and Wallet PIN protections; do not bypass Wallet PIN for protected actions.

## Planned components
- Telegram bot webhook: /start, help, Mini App launch, account-link instructions.
- Telegram Mini App: wallet overview, task/video entry points, spin entry point, transaction history.
- Supabase Edge Functions: Telegram webhook and Telegram initData validation/account-link session.
- Identity link: explicit SBPF member verification before binding Telegram user ID; one Telegram identity per member unless an admin-approved policy says otherwise.
- Server-only secrets: TELEGRAM_BOT_TOKEN and TELEGRAM_WEBHOOK_SECRET.

## Existing reward policy to preserve
- Spin prizes: 10, 40, 50, 100 coins, equal 25% probability each.
- One free spin per 24 hours; missed spins do not accumulate; no coin or money deduction.
- Watch & Earn: long video 10 coins; short video 2 coins, using existing verified watch-completion flow.

## Release gates
- Telegram identity signature validation tests.
- Replay/expiry and duplicate-update tests.
- Member-link ownership and unlink/relink tests.
- Read-only wallet parity check against the existing Rewards Zone.
- Spin/watch calls verified against existing RPCs without direct ledger writes.
- Bot webhook secret validation and rate limiting.
- Preview deployment and end-to-end test before production webhook registration.

## Setup dependency
Create the bot with Telegram's official @BotFather. Keep the bot token private and add it only as a server-side Supabase secret. Never paste the token into source code, GitHub, or a public chat.
