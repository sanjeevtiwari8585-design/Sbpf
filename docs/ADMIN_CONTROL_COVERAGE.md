# SBPF Admin Control Coverage Audit

Audit target: cloud Supabase project `dxowhzghrdghfzoggorx`.
Purpose: map the existing database capabilities to real administrator workflows without inventing tables, bypassing RLS, changing `is_admin()`, or touching production data.

## Existing database-backed capabilities found

### Central administration and RBAC
- `sbpf_admin_my_access`, `sbpf_admin_has_permission`
- `sbpf_admin_dashboard_summary`
- `sbpf_admin_list_roles`, `sbpf_admin_list_users`
- `sbpf_admin_assign_role`, `sbpf_admin_revoke_role`

### Membership and member lifecycle
- `admin_search_members`, `admin_list_members`, `admin_get_member_360`
- `admin_create_member_invitation`
- `admin_set_payment_status`, `admin_approve_membership`, `admin_suspend_member`
- `admin_kyc_list`, `admin_kyc_document_paths`, `admin_verify_kyc`, `admin_reject_kyc`
- `admin_member_annual_verification_queue`, `admin_review_member_annual_verification`
- `admin_referral_report`, `sbpf_admin_referral_report`

### Family register and member services
- `admin_list_member_pariwar`, `admin_review_member_pariwar`
- `admin_swarnim_seva_dashboard`, `admin_swarnim_seva_update_case`
- `admin_health_service_summary`, `admin_list_health_service_requests`, `admin_review_health_service_request`
- `admin_women_empowerment_summary`, `admin_list_women_empowerment_requests`, `admin_review_women_empowerment_request`
- `admin_youth_empowerment_summary`, `admin_list_youth_empowerment_requests`, `admin_review_youth_empowerment_request`
- `admin_child_development_summary`, `admin_list_child_development_requests`, `admin_review_child_development_request`

### Education and certificates
- `admin_education_workflow_summary`, `admin_list_education_workflows`, `admin_list_education_workflow_reviews`, `admin_review_education_workflow`
- `admin_list_education_applications`, `admin_review_education_application`
- `admin_certificate_list`, `admin_issue_member_certificate`, `admin_revoke_member_certificate`

### Samvad, officers, campaigns and access
- `admin_samvad_workflow_dashboard`, `admin_samvad_complaints`, `admin_samvad_update_complaint`, `admin_transfer_samvad_complaint`
- `admin_samvad_regions`, `admin_samvad_officers`, `admin_search_samvad_candidates`
- `admin_assign_samvad_officer`, `admin_appoint_campaign_officer`, `admin_list_campaign_officers`, `admin_remove_samvad_officer`
- `admin_upsert_samvad_pincode`
- `admin_campaign_access`, `admin_grant_campaign_access`, `admin_revoke_campaign_access`

### Teams and volunteers
- `sbpf_admin_list_teams`, `sbpf_admin_team_report`
- `sbpf_admin_review_team`, `sbpf_admin_set_team_status`, `sbpf_admin_update_team`
- `sbpf_admin_add_member_to_team`, `sbpf_admin_remove_member_from_team`, `sbpf_admin_review_team_member`
- Existing legacy `admin_update_volunteer`

### Reward Zone and wallet controls
- `sbpf_admin_adjust_reward_wallet`, `sbpf_admin_adjust_reward_wallet_by_member_id`
- `sbpf_admin_review_cash_redemption`, `sbpf_admin_mark_cash_redemption_paid`
- `sbpf_admin_review_wallet_pin_reset`, `sbpf_admin_review_wallet_transfer`
- `sbpf_admin_review_product_order`, `sbpf_admin_enforce_rewards_member`
- `sbpf_admin_reward_member_labels`
- Read models/tables discovered: wallets, ledger, spins, submissions, redemptions, transfers, product orders, reward tasks and config. A safe UI must use existing read RPCs or newly reviewed read-only RPCs; do not expose direct table writes.

### Reporting and legacy administration
- `sbpf_admin_dashboard_summary`, `sbpf_admin_team_report`, `sbpf_admin_referral_report`
- Existing legacy functions also include complaint, donation, volunteer and campaign operations.
- `sbpf_audit_log`, `sbpf_team_admin_audit`, and service-specific history tables exist.

## Authorization findings — critical

The new RBAC role/permission system exists, but many existing operational `SECURITY DEFINER` RPCs authorize with `public.is_admin()` or a direct `admin_users` check. They do not automatically honor `sbpf_admin_user_roles` scopes. Therefore:
1. Do not change `is_admin()` globally to make all four roles work; that could grant broad access to legacy functions.
2. Until each endpoint is migrated and tested, keep these existing operational RPCs behind the legacy Admin/Super Admin gate.
3. Build department-specific RPCs that call `sbpf_admin_has_permission('<permission>')` and enforce scope in SQL, not only in browser JavaScript.
4. Keep sensitive health, family, KYC document and financial data least-privilege and audit every mutation.
5. Never place service-role/secret keys in browser code.

## Workflow coverage status

- UI queues currently implemented: Members (read/search), KYC, Samvad, Swarnim Seva, Education Applications, Health, Women Empowerment, Youth & Employment, Child Development, Annual Member Verification, Family Register, Campaign Officers (read-only), Teams (review). Certificates are read-only at this stage.
- Remaining UI modules: payments/membership activation, certificate issue/revoke, campaign access and officer appointment/removal, team-member approvals, volunteer management, education member workflows, reward cash-outs, PIN resets, wallet transfers, product orders, reward enforcement, audit/reporting and system configuration.
- Each module must be wired only after exact RPC signatures, statuses, required arguments, database history side effects and permission boundary have been verified. Annual verification uses the database default validity date when approved; no browser-local date is supplied. Team review and service decisions are confirmation-gated in the UI.
- No production deployment until preview login, queue loading, success/failure paths, permission-denied tests, audit checks and responsive layout are validated.

## Data safety rules
- No destructive cleanup or broad table mutation.
- No edits to existing Admin Login or global auth configuration.
- No manual wallet balance edits; use ledger-aware approved RPCs only.
- No payment status marked paid without verified payment evidence and explicit authorized action.
- No wallet PIN reset unless an authorized request is reviewed under the configured Main Admin rule.


## Reward Wallet, Ledger and Enforcement tranche (2026-12-02)
- Added authenticated, legacy-Admin-only read RPCs: `sbpf_admin_reward_wallet_directory`, `sbpf_admin_reward_ledger_queue`, and `sbpf_admin_reward_enforcement_queue`.
- Wallet directory deliberately omits `pin_hash`; it shows wallet status, calculated ledger balance, failed PIN attempts and lock-until timestamp.
- Admin UI adds Reward Wallets, Coin Ledger, Reward Enforcement and Enforcement History.
- Wallet credit/debit uses `sbpf_admin_adjust_reward_wallet_by_member_id` only; requires positive integer amount, reason (5+ chars), generated unique request UUID, and explicit confirmation. Debit balance/holds are validated by the existing ledger RPC.
- Reward enforcement uses `sbpf_admin_enforce_rewards_member`; suspend/revoke requires detailed reason (10+ chars), with service-access and wallet status recorded by the existing DB function.
- Coin Ledger and Enforcement History are read-only; no direct browser table writes.
- These existing SECURITY DEFINER RPCs still use legacy `is_admin()`; only existing legacy Admin accounts can access the operational console. Department Officer/Staff access remains disabled pending permission+scope-aware server endpoints.
- Wallet PIN Reset remains read-only/locked pending Main Admin-only enforcement at database level. Payment status and membership activation remain read-only.
- Supabase migration applied; browser end-to-end tests and preview deployment validation remain outstanding. Production has not been changed.
