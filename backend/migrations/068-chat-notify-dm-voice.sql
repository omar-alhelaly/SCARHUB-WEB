-- 068: chat notifications, voice notes in private chats, reactions in Help and Lab talk.
-- Notifications reuse the in-site inbox (bell). They hold no message text, only who wrote and how many are waiting.

-- 0) Help and Lab talk: the table check still only allowed general/admins, so posting there failed
alter table public.chat_messages drop constraint if exists chat_messages_channel_check;
alter table public.chat_messages add constraint chat_messages_channel_check check (channel in ('general','admins','help','labs'));

-- 1) voice notes in private chats
alter table public.dm_messages add column if not exists audio_path text, add column if not exists audio_secs int;
do $$ declare c text; begin
  for c in select conname from pg_constraint where conrelid = 'public.dm_messages'::regclass and contype = 'c' and pg_get_constraintdef(oid) ilike '%char_length(body)%' loop
    execute format('alter table public.dm_messages drop constraint %I', c);
  end loop;
end $$;
alter table public.dm_messages add constraint dm_body_or_voice check ((char_length(body) between 1 and 1000) or (audio_path is not null and body = ''));

create or replace function public.dm_before_insert() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if (select count(*) from public.dm_messages where sender = new.sender and created_at > now() - interval '10 seconds') >= 5 then raise exception 'slow down'; end if;
  if new.audio_path is not null then
    if new.body <> '' or new.audio_path !~ ('^' || new.sender::text || '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(webm|ogg|m4a)$') or new.audio_secs is null or new.audio_secs not between 1 and 120 then raise exception 'voice'; end if;
    if not exists (select 1 from storage.objects where bucket_id = 'chat-voice' and name = new.audio_path) then raise exception 'voice missing'; end if;
    if (select count(*) from public.dm_messages where sender = new.sender and audio_path is not null and created_at > now() - interval '1 hour') >= 20 then raise exception 'voice rate'; end if;
  else
    new.body := btrim(new.body);
    if char_length(new.body) < 1 then raise exception 'empty'; end if;
  end if;
  update public.dm_threads set last_at = now() where id = new.thread_id;
  return new;
end $$;

drop policy if exists voice_read on storage.objects;
create policy voice_read on storage.objects for select to authenticated using (
  bucket_id = 'chat-voice' and public.is_active(auth.uid()) and ((storage.foldername(name))[1] = auth.uid()::text
    or exists (select 1 from public.chat_messages m where m.audio_path = storage.objects.name)
    or exists (select 1 from public.dm_messages d where d.audio_path = storage.objects.name)
    or (public.is_staff(auth.uid()) and exists (select 1 from public.chat_message_audit a where a.audio_path = storage.objects.name))));

-- 2) reactions in Help and Lab talk
create or replace function public.can_see_reaction_target(p_scope text, p_msg bigint, uid uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select case
    when uid is null or not public.is_active(uid) then false
    when p_scope = 'chat' then exists (select 1 from public.chat_messages m where m.id = p_msg and (m.deleted_at is null or public.is_staff(uid)) and ((m.channel in ('general','help','labs')) or (m.channel = 'admins' and public.is_staff(uid))))
    when p_scope = 'dm' then exists (select 1 from public.dm_messages m join public.dm_threads t on t.id = m.thread_id where m.id = p_msg and m.deleted_at is null and uid in (t.user_a, t.user_b))
    else false end
$$;

-- 3) notifications
alter table public.notifications drop constraint if exists notifications_kind_check;
alter table public.notifications add constraint notifications_kind_check check (kind in ('free_plan_granted','free_plan_revoked','payment_pending','payment_submitted','payment_approved','payment_rejected','new_user','title_set','title_cleared','dm_message','admins_message','help_message'));

-- one unread row per (person, kind, thread/channel): further messages raise its counter and bump it to the top
create or replace function public.chat_notify(p_to uuid, p_kind text, p_key text, p_from text, p_voice boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare nid uuid;
begin
  select id into nid from public.notifications where user_id = p_to and kind = p_kind and read_at is null and meta->>'key' = p_key order by created_at desc limit 1;
  if nid is null then
    insert into public.notifications(user_id, kind, meta) values (p_to, p_kind, jsonb_build_object('key', p_key, 'from', p_from, 'count', 1, 'voice', p_voice));
  else
    update public.notifications set created_at = now(), meta = jsonb_build_object('key', p_key, 'from', p_from, 'count', coalesce((meta->>'count')::int, 1) + 1, 'voice', p_voice) where id = nid;
  end if;
end $$;
revoke all on function public.chat_notify(uuid, text, text, text, boolean) from public, anon, authenticated;

create or replace function public.dm_notify_trg() returns trigger language plpgsql security definer set search_path = '' as $$
declare t public.dm_threads; rcpt uuid; nm text;
begin
  select * into t from public.dm_threads where id = new.thread_id;
  if not found then return new; end if;
  rcpt := case when t.user_a = new.sender then t.user_b else t.user_a end;
  select case when role in ('owner','admin') then alias else username end::text into nm from public.profiles where id = new.sender;
  perform public.chat_notify(rcpt, 'dm_message', new.thread_id::text, coalesce(nm, '?'), new.audio_path is not null);
  return new;
exception when others then return new;
end $$;
drop trigger if exists dm_notify on public.dm_messages;
create trigger dm_notify after insert on public.dm_messages for each row execute function public.dm_notify_trg();

create or replace function public.chat_notify_trg() returns trigger language plpgsql security definer set search_path = '' as $$
declare r record; nm text;
begin
  if new.channel not in ('admins','help') then return new; end if;
  select case when role in ('owner','admin') then alias else username end::text into nm from public.profiles where id = new.user_id;
  for r in select p.id from public.profiles p where p.status = 'active' and p.id <> new.user_id
      and (p.role in ('owner','admin') or (new.channel = 'help' and exists (select 1 from public.chat_admins c where c.user_id = p.id))) loop
    perform public.chat_notify(r.id, case when new.channel = 'admins' then 'admins_message' else 'help_message' end, new.channel, coalesce(nm, '?'), new.audio_path is not null);
  end loop;
  return new;
exception when others then return new;
end $$;
drop trigger if exists chat_notify on public.chat_messages;
create trigger chat_notify after insert on public.chat_messages for each row execute function public.chat_notify_trg();

-- opening a chat clears its waiting notification
create or replace function public.mark_chat_notifications_read(p_kind text, p_key text) returns void
language sql security definer set search_path = '' as $$
  update public.notifications set read_at = now() where user_id = auth.uid() and read_at is null and kind = p_kind and kind in ('dm_message','admins_message','help_message') and meta->>'key' = p_key;
$$;
revoke execute on function public.mark_chat_notifications_read(text, text) from public, anon;
grant execute on function public.mark_chat_notifications_read(text, text) to authenticated;
