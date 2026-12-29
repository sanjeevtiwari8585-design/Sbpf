-- Align Telegram reward task category constraint with the Admin RPC and Mini App categories.
-- Preserve the legacy team_service value for existing records.
begin;

alter table public.sbpf_reward_tasks
  drop constraint if exists sbpf_reward_tasks_task_type_check;

alter table public.sbpf_reward_tasks
  add constraint sbpf_reward_tasks_task_type_check
  check (task_type = any (array[
    'video_watch'::text,
    'spin_wheel'::text,
    'google_review'::text,
    'social_sub_follow'::text,
    'post_share'::text,
    'daily_task'::text,
    'daily_checkin'::text,
    'referral'::text,
    'campaign_participation'::text,
    'volunteer_service'::text,
    'team_service'::text
  ]));

commit;
