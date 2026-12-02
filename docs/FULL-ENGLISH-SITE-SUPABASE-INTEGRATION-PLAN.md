# SBPF Full Website and Supabase Integration Plan

## Goal
Deliver the complete SBPF website in English and connect every published feature to the existing live Supabase project through its established tables, RPCs, Row Level Security (RLS), Storage buckets, and Edge Functions.

## Production safety rules
- The existing Supabase project is the single source of truth.
- Do not recreate, reset, truncate, or seed over production data.
- Do not rerun migrations that are already recorded in the live migration history.
- Do not expose service-role keys or other server secrets in browser code.
- Preserve existing member login, Admin Login, identity verification, payment, wallet, and session-security behavior.
- Do not weaken RLS or replace secure RPC workflows with direct table writes.
- Keep incomplete work on a feature branch and deploy previews until the complete workflow passes review.

## Verified live Supabase inventory (2026-12-02)
- 247 public base tables
- 5 public views
- 289 public functions
- 580 public RLS policies
- 17 Storage buckets
- 313 rows in `supabase_migrations.schema_migrations`
- Latest recorded migration: `20261202143631`

## Verified GitHub repository state
- Repository: `sanjeevtiwari8585-design/Sbpf`
- Production branch: `main`
- GitHub Pages workflow: `.github/workflows/pages.yml`
- Root `index.html` currently declares `lang="hi"` and contains Hindi user-facing content.
- `swarnim-seva.html` and `member-panel.html` also contain Hindi user-facing content.
- Central Admin Dashboard declares English.
- Only 11 SQL migration files are present in `main/supabase/migrations`, while the live database records 313 migrations. This is a migration-source-of-truth gap and must be reconciled before future schema releases.

## English-only website requirement
All user-facing website pages must use English for:
- Page titles, metadata, navigation, headings, descriptions, labels, placeholders, buttons, validation and success/error messages
- Member, volunteer, service, campaign, education, health, hospital, business, rewards, and administrative interfaces
- Accessible labels, empty states, notifications, confirmation dialogs, and generated UI copy

Preserve official organization names, campaign/brand names, legal names, and user-entered personal data. Do not translate database identifiers, RPC names, enum values, API payload keys, or stored member content as part of UI localization.

## Delivery phases

### Phase 1 — Baseline and migration reconciliation
1. Inventory all live tables, columns, constraints, indexes, views, functions, triggers, RLS policies, grants, Storage buckets/policies, and Edge Functions.
2. Compare the 313 live migration-history entries against GitHub migration files.
3. Recover the exact original migration files from trusted project history/backup where available. Never fabricate old migration SQL from names alone.
4. Document unrecoverable migration source files and create a verified schema snapshot/baseline strategy that does not replay already-applied changes.

### Phase 2 — English localization
1. Inventory every HTML page and user-facing script.
2. Translate visible UI copy without changing workflow logic or database values.
3. Set `lang="en"`, English metadata, and accessible text consistently.
4. Validate all pages for remaining Hindi UI strings and broken links.

### Phase 3 — Supabase workflow integration
For each feature, map the user journey to the existing authenticated RPCs, RLS-protected data, Storage, and Edge Functions. Verify loading, empty, success, validation, authorization, and error states. Keep member and admin access boundaries separate.

### Phase 4 — Automated and manual testing
- Run the existing GitHub Pages JavaScript syntax and site-structure checks.
- Add workflow smoke tests for public, member, staff, officer, admin, and super-admin access where the database supports those roles.
- Verify that unauthorized users cannot read or mutate protected data.
- Test real browser journeys on HTTPS preview with test accounts and non-production test records.
- Never test wallet, payment, or member actions by mutating real production records.

### Phase 5 — Production release
- Publish a deploy preview for review.
- Verify domain, HTTPS, key pages, authentication, and Supabase connectivity.
- Merge the approved complete release to `main`; verify the production deployment and site health.
- Report any feature that remains intentionally unavailable rather than presenting it as live.

## Current implementation branch
`feat/full-english-site-supabase-workflow`

This document records the verified starting point and release safeguards. It is not a claim that all workflows or English localization are complete.

## Additional baseline findings (2026-12-02)
- The live migration-history table has 313 rows and all 313 rows contain one recorded SQL statement entry each.
- The recorded SQL statement payloads total approximately 1.17 MB. The `rollback` field is empty for all 313 rows.
- This means the database retains exact statement text for migration-history recovery; it is not necessary to guess old SQL from migration names. Recovery must still be done as a reviewed, non-replayable archive/baseline artifact unless the exact original migration source and execution semantics are independently verified.
- The repository tree currently contains 56 HTML pages and 11 SQL migration files.
- The live Supabase project currently exposes 38 active Edge Functions.
- The GitHub Pages workflow deploys only when changes reach `main` (or by manual workflow dispatch); feature-branch commits are not production deployments.

### Active Edge Function inventory
- `verify-certificate` (version 2, JWT verification disabled)
- `member-profile` (version 4, JWT verification disabled)
- `public-member-verification` (version 1, JWT verification disabled)
- `swarnim-ai-voiceover` (version 3, JWT verification enabled)
- `media-download-request` (version 2, JWT verification enabled)
- `admin-panel` (version 16, JWT verification disabled)
- `media-video-auto-review` (version 2, JWT verification enabled)
- `sbpf-ai-chat` (version 3, JWT verification disabled)
- `swarnim-samachar-sync` (version 8, JWT verification disabled)
- `sbpf-scheme-sync` (version 6, JWT verification disabled)
- `admin-education` (version 4, JWT verification disabled)
- `member-onboarding-complete` (version 1, JWT verification disabled)
- `payu-verify-payment` (version 2, JWT verification enabled)
- `sbpf-portal` (version 4, JWT verification disabled)
- `member-id-login` (version 8, JWT verification disabled)
- `swarnim-ai-create-story` (version 5, JWT verification enabled)
- `payu-create-checkout` (version 4, JWT verification enabled)
- `verify-member` (version 7, JWT verification disabled)
- `payu-response` (version 3, JWT verification disabled)
- `swarnim-member-password-login` (version 2, JWT verification disabled)
- `swarnim-samvad` (version 3, JWT verification enabled)
- `admin-members-v5` (version 6, JWT verification disabled)
- `member-registration` (version 9, JWT verification disabled)
- `admin-kyc-panel` (version 3, JWT verification disabled)
- `member-certificate` (version 4, JWT verification disabled)
- `member-id-test-access` (version 2, JWT verification disabled)
- `admin-login` (version 5, JWT verification disabled)
- `member-dashboard` (version 27, JWT verification disabled)
- `member-id-pin-login` (version 3, JWT verification disabled)
- `media-download-gallery` (version 1, JWT verification enabled)
- `member-id-card` (version 5, JWT verification enabled)
- `teacher-dashboard` (version 8, JWT verification disabled)
- `swarnim-ai-storyboard` (version 5, JWT verification disabled)
- `admin-member-detail` (version 2, JWT verification disabled)
- `member-id-verify` (version 2, JWT verification disabled)
- `admin-logo-upload` (version 3, JWT verification disabled)
- `kyc-upload` (version 2, JWT verification enabled)
- `media-auto-review` (version 2, JWT verification enabled)

### Migration recovery constraint
Do not copy the live migration statement archive into ordinary timestamped migration files and then run `supabase db push`: every corresponding version is already applied in production. Any recovered files must be clearly marked as historical source recovery and excluded from automatic reapplication, or a separately reviewed baseline strategy must be used.
## First implementation tranche (2026-12-02)
English UI updates have been committed on the feature branch for:
- `member-panel.html` — English member-verification redirect text; destination unchanged.
- `member-registration.html` — English closed-registration notice; redirect unchanged.
- `member.html` — English member access page; login route and return-to allowlist unchanged.
- `member-verification.html` — English public verification UI; `member-id-verify` endpoint and response checks unchanged.
- `swarnim-seva.html` — English assistance request UI and status labels; existing auth token, verification gate, family register lookup, category lookup, case submission, and family-visible status history calls preserved.

### Swarnim Seva schema and RLS verification
Read-only checks against the live project confirmed these five tables and the page-used columns exist: `member_pariwar_register`, `member_pariwar_members`, `seva_categories`, `swarnim_family_service_cases`, and `swarnim_family_service_case_updates`.
Verified policy protections include full-member verification for family register creation, family ownership/access checks, active member session requirements on family register/member tables, active-category read access, owner-only case insert/select, mandatory consent flags, and family-visible update-history reads. Admin-only policies govern service-case and case-update administration.
No production data, policies, schema, payment records, or reward-wallet records were changed.

### Current review
- Draft PR #35: https://github.com/sanjeevtiwari8585-design/Sbpf/pull/35
- Netlify deploy preview was triggered and was still pending at the latest status check; do not treat the preview as tested or production-ready.
- The root homepage and larger member/rewards pages remain Hindi and require separate, careful localization. The whole-site English requirement is not yet complete.

## Rewards Zone spin-rule correction tranche (2026-12-02)
- Audited the live `public.sbpf_spin_wheel(smallint)` definition read-only and confirmed it still enforces the legacy eight-spins-per-24-hours / three-hour cooldown and legacy prize set.
- Confirmed the existing `sbpf_reward_spins.prize_coins` check constraint only allows the legacy prize values. The proposed migration expands the constraint while preserving historical spin rows and their ledger entries.
- Added a feature-branch migration for one free spin per rolling 24 hours and four equally likely outcomes: 10, 40, 50, and 100 Coins (25% each).
- Updated the Rewards Zone page to display the four prizes and the one-spin/24-hour rule, and updated its client-side cooldown display to match.
- Added `supabase/tests/reward_zone_spin_rules_contract.sql` for static contract and function-permission checks after the migration is applied to a local or development database.
- **Not applied to production:** no live Supabase schema, wallet, spin, ledger, or payment data was changed. No deployment was triggered.
- **Release gate:** apply and test the migration on the local Docker database or an approved development branch; confirm the SQL contract test passes; then review the preview before any production release.
