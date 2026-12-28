# SBPF Telegram Bot — Setup & Release Status

## Project
- Repository: `sanjeevtiwari8585-design/Sbpf`
- Branch: `feature/sbpf-telegram-rewards-mini-app`
- Mini App page: `telegram-rewards/index.html`
- Bot username: `@MyRewardHub2026Bot`
- Bot display name: `SBPF | Watch and Earn`

## Implemented
- Telegram Web App SDK integration and responsive English-only dashboard.
- Telegram signed `initData` HMAC and freshness validation in `sbpf-telegram-login`.
- Existing SBPF Member ID + 4-digit Member PIN verification through the established rate-limit and PIN-verification RPCs.
- Telegram-to-member link table with RLS and unique account mapping.
- Existing wallet balance RPC is reused; no second wallet, coin ledger, or reward engine is created.
- Reward cards read their enabled state and destination from `sbpf_reward_categories`.
- Recent ledger entries are read-only; the Mini App never inserts wallet or ledger rows.

## Live Supabase status (verified 2026-12-27)
- Migration creating `sbpf_telegram_member_links` has been applied.
- `sbpf-telegram-login` is deployed and ACTIVE with JWT verification disabled at gateway because the function verifies Telegram `initData` itself.
- Existing `member-id-pin-login` confirms member accounts use the `@members.sbpf.invalid` email suffix; Telegram login uses the same established convention.
- The link table has RLS enabled; anonymous SELECT is denied and authenticated members can read only their own link.
- The ten reward categories currently exist but are disabled. Do not activate them without reviewing each program's policy, destination and server-side claim flow.
- No real Telegram login, wallet parity, or ledger-read test has been completed yet.

## BotFather manual setup
After the Mini App URL is ready, configure it in BotFather:
1. Open `@BotFather` and send `/mybots`.
2. Select `@MyRewardHub2026Bot`.
3. Open **Bot Settings → Menu Button → Configure Menu Button**.
4. Set the button label to `Open Rewards`.
5. Set the URL to the production Mini App (cache-busted build):
   `https://swarnimbharatclub.in/telegram-rewards/?v=20261228b`

The production page is deployed from the repository's GitHub Pages workflow. When a new frontend build needs a cache refresh, update the `v` value in BotFather to a new build identifier. BotFather changes are owner-only and must be saved manually in BotFather; a repository update does not change the BotFather setting automatically.

## Not yet completed / release gates
1. Configure and test the BotFather Menu Button URL.
2. Open the Mini App inside Telegram and complete a real member login without sharing Member ID or PIN in chat.
3. Verify magic-link OTP exchange, active member session, live wallet balance, and recent transaction visibility.
4. If ledger SELECT is blocked by RLS, implement a narrowly scoped secure read path; do not weaken table policies.
5. Verify all ten category cards against live configuration and approved destinations.
6. Implement a proper webhook handler and configure `TELEGRAM_WEBHOOK_SECRET` only if outbound bot commands/notifications are required.
7. Complete preview and production release checks.

## Security
- Never place bot tokens, Supabase service-role keys, or private credentials in source code or chat.
- Store `TELEGRAM_BOT_TOKEN` only in Supabase server-side secrets.
- Do not change existing wallet, ledger, spin, watch, or reward policies as part of Telegram UI integration.
- Keep PR #40 in Draft until testing and review are complete. Do not merge or deploy production without explicit approval.
