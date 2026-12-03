-- Push notifications. Run this whole file once in Supabase > SQL Editor. Safe to run again.
-- Run schema.sql first.

-- 1) Phones that receive alerts
create table if not exists devices (
  token text primary key,
  user_id uuid not null references profiles(id) on delete cascade,
  updated_at timestamptz not null default now()
);
alter table devices enable row level security;   -- no policies: the app cannot read this table

create or replace function register_device(p_token text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not allowed'; end if;
  insert into devices (token, user_id) values (p_token, auth.uid())
  on conflict (token) do update set user_id = excluded.user_id, updated_at = now();
end $$;

create or replace function unregister_device(p_token text) returns void
language plpgsql security definer set search_path = public as $$
begin
  delete from devices where token = p_token and user_id = auth.uid();
end $$;

revoke all on function register_device(text), unregister_device(text) from public, anon;
grant execute on function register_device(text), unregister_device(text) to authenticated;

-- 2) Settings used by the trigger (kept private: no policies)
create table if not exists app_config (key text primary key, value text not null);
alter table app_config enable row level security;

-- 3) Call the "notify" Edge Function when a team's part of a request is created or changes status
create extension if not exists pg_net with schema extensions;

create or replace function notify_push() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_url text; v_secret text;
begin
  select value into v_url from app_config where key = 'push_url';
  select value into v_secret from app_config where key = 'push_secret';
  if v_url is null or v_secret is null then return new; end if;
  if tg_op = 'UPDATE' and new.status is not distinct from old.status then return new; end if;
  perform net.http_post(
    url := v_url,
    body := jsonb_build_object('op', tg_op, 'order_id', new.order_id, 'area', new.area, 'status', new.status),
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', v_secret)
  );
  return new;
end $$;

drop trigger if exists order_areas_push on order_areas;
create trigger order_areas_push after insert or update on order_areas
  for each row execute function notify_push();

-- 4) AFTER deploying the function, run this once with YOUR values (do not keep the secret in this file):
-- insert into app_config (key, value) values
--   ('push_url',    'https://YOUR-PROJECT-REF.supabase.co/functions/v1/notify'),
--   ('push_secret', 'PUT-A-LONG-RANDOM-TEXT-HERE')
-- on conflict (key) do update set value = excluded.value;
