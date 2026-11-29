-- 069: true Web Push (device notifications while the site is closed)
begin;
create extension if not exists pg_net with schema extensions;

create table if not exists public.push_subscriptions (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  endpoint text not null unique,
  p256dh text not null,
  auth text not null,
  created_at timestamptz not null default now()
);
alter table public.push_subscriptions enable row level security;
create policy push_sub_own_select on public.push_subscriptions for select to authenticated using (user_id = auth.uid());
create policy push_sub_own_delete on public.push_subscriptions for delete to authenticated using (user_id = auth.uid());
revoke all on public.push_subscriptions from anon, authenticated;
grant select, delete on public.push_subscriptions to authenticated;

create or replace function public.save_push_subscription(p_endpoint text, p_p256dh text, p_auth text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'auth'; end if;
  if p_endpoint !~ '^https://' or length(p_endpoint) > 1000 or length(p_p256dh) > 200 or length(p_auth) > 100 then raise exception 'bad subscription'; end if;
  if (select count(*) from public.push_subscriptions where user_id = auth.uid()) >= 10 then
    delete from public.push_subscriptions where id in (select id from public.push_subscriptions where user_id = auth.uid() order by created_at limit 1);
  end if;
  insert into public.push_subscriptions(user_id, endpoint, p256dh, auth) values (auth.uid(), p_endpoint, p_p256dh, p_auth)
  on conflict (endpoint) do update set user_id = auth.uid(), p256dh = excluded.p256dh, auth = excluded.auth, created_at = now();
end $$;
revoke all on function public.save_push_subscription(text, text, text) from public, anon;
grant execute on function public.save_push_subscription(text, text, text) to authenticated;

-- private config (no policies, no grants: only the database owner and service role read it)
create table if not exists public.push_config (k text primary key, v text not null);
alter table public.push_config enable row level security;
revoke all on public.push_config from anon, authenticated;

-- after a chat notification is created or bumped, ask the sender function to push it (best effort, never blocks the chat)
create or replace function public.push_notify_trg() returns trigger language plpgsql security definer set search_path = '' as $$
declare u text; s text;
begin
  if new.kind not in ('dm_message','admins_message','help_message') then return new; end if;
  select v into u from public.push_config where k = 'url';
  select v into s from public.push_config where k = 'secret';
  if u is null or s is null then return new; end if;
  begin
    perform net.http_post(url := u, headers := jsonb_build_object('Content-Type','application/json','x-push-secret', s),
      body := jsonb_build_object('user_id', new.user_id, 'kind', new.kind, 'key', new.meta->>'key', 'from', new.meta->>'from', 'count', coalesce((new.meta->>'count')::int,1), 'voice', coalesce((new.meta->>'voice')::boolean,false)));
  exception when others then null;
  end;
  return new;
end $$;
revoke all on function public.push_notify_trg() from public, anon, authenticated;
drop trigger if exists push_notify_ins on public.notifications;
create trigger push_notify_ins after insert on public.notifications for each row execute function public.push_notify_trg();
drop trigger if exists push_notify_upd on public.notifications;
create trigger push_notify_upd after update of created_at on public.notifications for each row when (new.created_at is distinct from old.created_at) execute function public.push_notify_trg();
commit;
-- After applying: insert into public.push_config(k,v) values ('url','https://qmemyjipjrnbadtsqats.supabase.co/functions/v1/send-push'),('secret','<random>');
