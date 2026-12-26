# SBPF Telegram Bot — Setup & Current Implementation

## Repository target
- Repository: `sanjeevtiwari8585-design/Sbpf`
- Branch: `feature/sbpf-telegram-rewards-mini-app`
- Mini App entry: `telegram-rewards/index.html`

## What is implemented in this commit
- A Telegram Web App-aware launch page using the official Telegram Web App JS SDK.
- A launch button that sends members to the existing SBPF Rewards login page.
- Reuses the existing Member ID/password authentication route and Rewards Zone.
- Does not create a second wallet, coin balance, ledger, or reward rules.
- Telegram display name is shown only as a greeting; it is not treated as proof of SBPF membership.

## Important limitations / next integration steps
1. Host the repository path over HTTPS and configure the Mini App URL in BotFather.
2. Add server-side Telegram `initData` HMAC validation and freshness checks before binding Telegram identity to a member.
3. Add an explicit member-approved Telegram account-link flow; never trust `initDataUnsafe` for authorization.
4. Add a Telegram bot webhook using server-side secrets only. Required secrets: `TELEGRAM_BOT_TOKEN`, `TELEGRAM_WEBHOOK_SECRET`.
5. After identity linking, expose only safe, authenticated reads and call existing reward RPCs for spin/watch actions. Never write wallet or ledger rows directly.
6. Verify read-only wallet parity, duplicate update handling, replay protection, rate limits, and Wallet PIN protections before release.

## Existing reward policy to preserve
- Spin prizes: 10 / 40 / 50 / 100 coins, equal 25% each.
- One free spin per 24 hours; missed spins do not accumulate; no fee or coin deduction.
- Watch & Earn: long video 10 coins; short video 2 coins, using existing verified completion flow.

## Bot identity
- Username supplied by the user: `@MyRewardHub2026Bot`
- Display name shown in BotFather screenshot: `SBPF | Watch and Earn`

## Secret handling
Never commit bot tokens, Supabase service-role keys, or private credentials. Add secrets only through the Supabase project secrets manager. Never request these credentials in chat.
