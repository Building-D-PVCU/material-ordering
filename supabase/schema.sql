-- Material Ordering System: run this whole file in Supabase > SQL Editor.
-- Safe to run more than once.

create table if not exists profiles (
  id uuid primary key references auth.users on delete cascade,
  name text not null,
  role text not null default 'operator' check (role in ('operator','store','centralize','admin')),
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create unique index if not exists profiles_name_key on profiles (lower(name));

create table if not exists materials (
  part_number text primary key,
  description text not null,
  type text,
  unit text,
  remark text,            -- type "Out of stock" to block ordering
  active boolean not null default true
);

create table if not exists lines (
  name text primary key,
  active boolean not null default true
);

create table if not exists orders (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  line text not null,
  urgent boolean not null default false,
  note text,
  status text not null default 'Pending' check (status in ('Pending','Picking','Delivered')),
  requested_by uuid not null references profiles(id),
  requested_by_name text not null,
  handled_by uuid references profiles(id),
  handled_by_name text,
  handled_at timestamptz
);

create table if not exists order_items (
  id bigint generated always as identity primary key,
  order_id bigint not null references orders(id) on delete cascade,
  part_number text not null,
  description text,
  unit text,
  qty numeric not null check (qty > 0 and qty <= 200000)
);
create index if not exists order_items_order_id_idx on order_items (order_id);

-- Upgrades (safe on new and existing databases): MH Centralize role and item areas.
alter table profiles drop constraint if exists profiles_role_check;
alter table profiles add constraint profiles_role_check check (role in ('operator','store','centralize','admin'));
alter table materials add column if not exists area text not null default 'staging';
alter table materials drop constraint if exists materials_area_check;
alter table materials add constraint materials_area_check check (area in ('staging','centralize'));
alter table orders add column if not exists area text not null default 'staging';
alter table orders drop constraint if exists orders_area_check;
alter table orders add constraint orders_area_check check (area in ('staging','centralize'));

-- One request can hold items from both areas. Each area has its own status.
alter table orders alter column area drop not null;
alter table orders alter column area drop default;
alter table order_items add column if not exists area text not null default 'staging';
alter table order_items drop constraint if exists order_items_area_check;
alter table order_items add constraint order_items_area_check check (area in ('staging','centralize'));
create table if not exists order_areas (
  order_id bigint not null references orders(id) on delete cascade,
  area text not null check (area in ('staging','centralize')),
  status text not null default 'Pending' check (status in ('Pending','Picking','Delivered')),
  handled_by uuid references profiles(id),
  handled_by_name text,
  handled_at timestamptz,
  primary key (order_id, area)
);
-- Carry over requests made with the earlier one-area-per-request version.
update order_items i set area = o.area from orders o
  where o.id = i.order_id and o.area is not null and i.area is distinct from o.area;
insert into order_areas (order_id, area, status, handled_by, handled_by_name, handled_at)
  select id, area, status, handled_by, handled_by_name, handled_at from orders where area is not null
  on conflict do nothing;

-- New sign-ups get a profile. Only operator or store can be chosen; admin can never be self-assigned.
create or replace function handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into profiles (id, name, role)
  values (
    new.id,
    coalesce(new.raw_user_meta_data->>'name', new.email),
    case when new.raw_user_meta_data->>'role' in ('operator','store','centralize')
         then new.raw_user_meta_data->>'role' else 'operator' end
  );
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function handle_new_user();

create or replace function my_role() returns text
language sql stable security definer set search_path = public as $$
  select role from profiles where id = auth.uid() and active
$$;

create or replace function can_see_order(p_id bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from orders o where o.id = p_id and (o.requested_by = auth.uid() or my_role() = 'admin'))
      or exists (select 1 from order_areas a where a.order_id = p_id
                 and ((my_role() = 'store' and a.area = 'staging') or (my_role() = 'centralize' and a.area = 'centralize')))
$$;
create or replace function can_see_area(p_id bigint, p_area text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from orders o where o.id = p_id and (o.requested_by = auth.uid() or my_role() = 'admin'))
      or (my_role() = 'store' and p_area = 'staging')
      or (my_role() = 'centralize' and p_area = 'centralize')
$$;

-- Row level security: the app can only read; all changes go through the functions below.
alter table profiles enable row level security;
alter table materials enable row level security;
alter table lines enable row level security;
alter table orders enable row level security;
alter table order_items enable row level security;
alter table order_areas enable row level security;

drop policy if exists "own profile or admin" on profiles;
create policy "own profile or admin" on profiles for select to authenticated
  using (id = auth.uid() or my_role() = 'admin');
drop policy if exists "read materials" on materials;
create policy "read materials" on materials for select to authenticated using (true);
drop policy if exists "read lines" on lines;
create policy "read lines" on lines for select to authenticated using (true);
drop policy if exists "read orders" on orders;
create policy "read orders" on orders for select to authenticated using (can_see_order(id));
drop policy if exists "read order items" on order_items;
create policy "read order items" on order_items for select to authenticated using (can_see_area(order_id, area));
drop policy if exists "read order areas" on order_areas;
create policy "read order areas" on order_areas for select to authenticated using (can_see_area(order_id, area));

drop function if exists place_order(text,boolean,text,jsonb);
create or replace function place_order(p_line text, p_urgent boolean, p_note text, p_items jsonb)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_id bigint; v_name text; v_role text;
begin
  select name, role into v_name, v_role from profiles where id = auth.uid() and active;
  if v_role is distinct from 'operator' then raise exception 'not allowed'; end if;
  if not exists (select 1 from lines where name = p_line and active) then raise exception 'unknown line'; end if;
  insert into orders (line, urgent, note, requested_by, requested_by_name)
  values (p_line, coalesce(p_urgent,false), nullif(p_note,''), auth.uid(), v_name)
  returning id into v_id;
  insert into order_items (order_id, part_number, description, unit, qty, area)
  select v_id, m.part_number, m.description, m.unit, (e->>'qty')::numeric, m.area
  from jsonb_array_elements(p_items) as e
  join materials m on m.part_number = e->>'part_number' and m.active
       and coalesce(m.remark,'') !~* 'out of stock';
  if not exists (select 1 from order_items where order_id = v_id) then raise exception 'no valid items'; end if;
  insert into order_areas (order_id, area) select distinct v_id, area from order_items where order_id = v_id;
  return v_id;
end $$;

create or replace function set_order_status(p_id bigint, p_status text)
returns void language plpgsql security definer set search_path = public as $$
declare v_name text; v_role text; v_area text; v_cur text;
begin
  select name, role into v_name, v_role from profiles
  where id = auth.uid() and active and role in ('store','centralize');
  if v_name is null then raise exception 'not allowed'; end if;
  v_area := case v_role when 'store' then 'staging' else 'centralize' end;
  select status into v_cur from order_areas where order_id = p_id and area = v_area for update;
  if v_cur is null then raise exception 'not your area'; end if;
  if not ((v_cur = 'Pending' and p_status = 'Picking') or (v_cur = 'Picking' and p_status = 'Delivered')) then
    raise exception 'invalid status change';
  end if;
  update order_areas set status = p_status, handled_by = auth.uid(), handled_by_name = v_name, handled_at = now()
  where order_id = p_id and area = v_area;
  -- Overall status for the requester: Delivered only when every area is delivered.
  update orders set handled_at = now(), status = case
    when not exists (select 1 from order_areas where order_id = p_id and status <> 'Delivered') then 'Delivered'
    when exists (select 1 from order_areas where order_id = p_id and status <> 'Pending') then 'Picking'
    else 'Pending' end
  where id = p_id;
end $$;

create or replace function cancel_order(p_id bigint)
returns void language plpgsql security definer set search_path = public as $$
begin
  delete from orders
  where id = p_id and status = 'Pending' and (requested_by = auth.uid() or my_role() = 'admin');
end $$;

revoke all on function place_order(text,boolean,text,jsonb), set_order_status(bigint,text), cancel_order(bigint), my_role(), can_see_order(bigint), can_see_area(bigint,text) from public, anon;
grant execute on function place_order(text,boolean,text,jsonb), set_order_status(bigint,text), cancel_order(bigint), my_role(), can_see_order(bigint), can_see_area(bigint,text) to authenticated;

-- Live updates for new and changed requests.
do $$ begin
  alter publication supabase_realtime add table orders;
exception when duplicate_object then null;
end $$;

-- Starter data. Edit or delete these in Table Editor.
insert into lines (name) values ('Line 1'), ('Line 2') on conflict do nothing;
insert into materials (part_number, description, type, unit, remark, area) values
  ('RM-1001', 'Steel sheet 2 mm', 'Metal', 'sheet', null, 'staging'),
  ('FS-2001', 'M6 bolt', 'Fasteners', 'box', 'Out of stock', 'centralize')
on conflict do nothing;
