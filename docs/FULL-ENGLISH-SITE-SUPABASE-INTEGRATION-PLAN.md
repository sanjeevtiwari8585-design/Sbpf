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
