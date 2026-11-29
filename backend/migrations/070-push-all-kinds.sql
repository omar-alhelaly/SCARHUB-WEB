-- 070: device push for every in-site notification kind (not only chat). Same safe, best-effort trigger.
begin;
create or replace function public.push_notify_trg() returns trigger language plpgsql security definer set search_path = '' as $$
declare u text; s text;
begin
  select v into u from public.push_config where k = 'url';
  select v into s from public.push_config where k = 'secret';
  if u is null or s is null then return new; end if;
  begin
    perform net.http_post(url := u, headers := jsonb_build_object('Content-Type','application/json','x-push-secret', s),
      body := jsonb_build_object('user_id', new.user_id, 'kind', new.kind, 'meta', coalesce(new.meta, '{}'::jsonb)));
  exception when others then null;
  end;
  return new;
end $$;
revoke all on function public.push_notify_trg() from public, anon, authenticated;
commit;
