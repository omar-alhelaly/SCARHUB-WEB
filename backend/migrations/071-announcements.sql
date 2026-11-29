-- 071: in-site announcement notifications (shown in the bell, links to updates.html)
begin;
alter table public.notifications drop constraint if exists notifications_kind_check;
alter table public.notifications add constraint notifications_kind_check check (kind in ('free_plan_granted','free_plan_revoked','payment_pending','payment_submitted','payment_approved','payment_rejected','new_user','title_set','title_cleared','dm_message','admins_message','help_message','announcement'));
commit;
