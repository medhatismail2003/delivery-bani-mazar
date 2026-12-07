-- دليفري بني مزار | Supabase schema
-- Run this whole file in Supabase SQL Editor on a NEW project.

create extension if not exists pgcrypto;

create type public.user_role as enum ('customer','owner','admin');
create type public.store_status as enum ('pending','approved','rejected');
create type public.order_status as enum ('new','accepted','preparing','on_the_way','delivered','cancelled');

create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text,
  phone text,
  role public.user_role not null default 'customer',
  created_at timestamptz not null default now()
);

create table public.stores (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references public.profiles(id) on delete cascade,
  name text not null check (length(trim(name)) between 2 and 100),
  category text not null,
  phone text not null,
  address text not null,
  description text default '',
  status public.store_status not null default 'pending',
  created_at timestamptz not null default now()
);

create table public.products (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  name text not null check (length(trim(name)) between 1 and 140),
  price numeric(10,2) not null check (price > 0),
  unit text not null default 'قطعة',
  description text default '',
  image_url text,
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

create table public.orders (
  id uuid primary key default gen_random_uuid(),
  customer_id uuid not null references public.profiles(id),
  store_id uuid not null references public.stores(id),
  status public.order_status not null default 'new',
  phone text not null,
  delivery_address text not null,
  notes text default '',
  subtotal numeric(10,2) not null check (subtotal >= 0),
  delivery_fee numeric(10,2) not null default 0 check (delivery_fee >= 0),
  total numeric(10,2) not null check (total >= 0),
  created_at timestamptz not null default now()
);

create table public.order_items (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  product_id uuid references public.products(id) on delete set null,
  product_name text not null,
  quantity integer not null check (quantity > 0 and quantity <= 100),
  unit_price numeric(10,2) not null check (unit_price > 0)
);

create index stores_owner_idx on public.stores(owner_id);
create index stores_status_idx on public.stores(status);
create index products_store_idx on public.products(store_id);
create index orders_customer_idx on public.orders(customer_id);
create index orders_store_idx on public.orders(store_id);
create index order_items_order_idx on public.order_items(order_id);

-- Create a profile automatically when a new auth user signs up.
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public
as $$
begin
  insert into public.profiles(id,full_name,phone)
  values(new.id, coalesce(new.raw_user_meta_data->>'full_name',''), coalesce(new.raw_user_meta_data->>'phone',''))
  on conflict (id) do nothing;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
for each row execute procedure public.handle_new_user();

-- A store owner is promoted to owner only after creating a store.
create or replace function public.set_owner_role()
returns trigger language plpgsql security definer set search_path = public
as $$
begin
  update public.profiles set role='owner' where id=new.owner_id and role='customer';
  return new;
end;
$$;
create trigger store_created_set_owner after insert on public.stores
for each row execute procedure public.set_owner_role();

-- Security helper: admin role is assigned manually by the project owner.
create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = public
as $$
  select exists(select 1 from public.profiles where id=auth.uid() and role='admin');
$$;

-- Transactional checkout: prices are read from database, never trusted from browser.
create or replace function public.place_order(
  p_store_id uuid,
  p_items jsonb,
  p_phone text,
  p_address text,
  p_notes text default ''
)
returns uuid language plpgsql security definer set search_path = public
as $$
declare
  v_order_id uuid;
  v_subtotal numeric(10,2) := 0;
  v_item jsonb;
  v_product public.products%rowtype;
  v_qty integer;
begin
  if auth.uid() is null then raise exception 'يجب تسجيل الدخول أولاً'; end if;
  if length(trim(coalesce(p_phone,''))) < 7 then raise exception 'رقم الهاتف غير صحيح'; end if;
  if length(trim(coalesce(p_address,''))) < 5 then raise exception 'اكتب عنوان التوصيل بالتفصيل'; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items)=0 then raise exception 'السلة فارغة'; end if;
  if not exists(select 1 from public.stores where id=p_store_id and status='approved') then
    raise exception 'المحل غير متاح حالياً';
  end if;

  for v_item in select * from jsonb_array_elements(p_items) loop
    v_qty := (v_item->>'quantity')::integer;
    if v_qty < 1 or v_qty > 100 then raise exception 'كمية غير صحيحة'; end if;
    select * into v_product from public.products
      where id=(v_item->>'product_id')::uuid and store_id=p_store_id and is_active=true;
    if not found then raise exception 'أحد المنتجات لم يعد متاحاً'; end if;
    v_subtotal := v_subtotal + v_product.price * v_qty;
  end loop;

  insert into public.orders(customer_id,store_id,phone,delivery_address,notes,subtotal,delivery_fee,total)
  values(auth.uid(),p_store_id,trim(p_phone),trim(p_address),coalesce(p_notes,''),v_subtotal,0,v_subtotal)
  returning id into v_order_id;

  for v_item in select * from jsonb_array_elements(p_items) loop
    v_qty := (v_item->>'quantity')::integer;
    select * into v_product from public.products
      where id=(v_item->>'product_id')::uuid and store_id=p_store_id and is_active=true;
    insert into public.order_items(order_id,product_id,product_name,quantity,unit_price)
    values(v_order_id,v_product.id,v_product.name,v_qty,v_product.price);
  end loop;
  return v_order_id;
end;
$$;

alter table public.profiles enable row level security;
alter table public.stores enable row level security;
alter table public.products enable row level security;
alter table public.orders enable row level security;
alter table public.order_items enable row level security;

-- Profiles: users can read/update their own profile; admins can read all.
create policy "profiles read self or admin" on public.profiles for select
using (id=auth.uid() or public.is_admin());
create policy "profiles update self" on public.profiles for update
using (id=auth.uid()) with check (id=auth.uid() and role = (select role from public.profiles p where p.id=auth.uid()));

-- Stores: public sees approved stores; owners see their own; admins see all.
create policy "stores public approved or owner or admin" on public.stores for select
using (status='approved' or owner_id=auth.uid() or public.is_admin());
create policy "owner creates own store" on public.stores for insert
with check (owner_id=auth.uid() and status='pending');
-- Store approval/status changes are admin-only. Owners can register a store,
-- but cannot approve themselves or change ownership through the client.
create policy "admin updates stores" on public.stores for update
using (public.is_admin())
with check (public.is_admin());
create policy "admin deletes stores" on public.stores for delete
using (public.is_admin());

-- Products: public sees active products of approved stores; owner manages own.
create policy "products visible" on public.products for select
using (
  public.is_admin()
  or exists(select 1 from public.stores s where s.id=store_id and s.owner_id=auth.uid())
  or (is_active=true and exists(select 1 from public.stores s where s.id=store_id and s.status='approved'))
);
create policy "owner inserts products" on public.products for insert
with check (exists(select 1 from public.stores s where s.id=store_id and s.owner_id=auth.uid() and s.status='approved'));
create policy "owner updates products" on public.products for update
using (exists(select 1 from public.stores s where s.id=store_id and s.owner_id=auth.uid()) or public.is_admin())
with check (exists(select 1 from public.stores s where s.id=store_id and s.owner_id=auth.uid()) or public.is_admin());
create policy "owner deletes products" on public.products for delete
using (exists(select 1 from public.stores s where s.id=store_id and s.owner_id=auth.uid()) or public.is_admin());

-- Orders: customers see their orders; owners see orders for their stores; admins see all.
create policy "orders read customer owner admin" on public.orders for select
using (
  customer_id=auth.uid()
  or exists(select 1 from public.stores s where s.id=store_id and s.owner_id=auth.uid())
  or public.is_admin()
);
create policy "orders owner updates status" on public.orders for update
using (exists(select 1 from public.stores s where s.id=store_id and s.owner_id=auth.uid()) or public.is_admin())
with check (exists(select 1 from public.stores s where s.id=store_id and s.owner_id=auth.uid()) or public.is_admin());

-- Clients may change only order status, not totals, customer, or store ownership.
revoke update on public.orders from anon, authenticated;
grant update(status) on public.orders to authenticated;

create policy "order items visible to involved users" on public.order_items for select
using (
  exists(select 1 from public.orders o where o.id=order_id and (
    o.customer_id=auth.uid()
    or exists(select 1 from public.stores s where s.id=o.store_id and s.owner_id=auth.uid())
    or public.is_admin()
  ))
);

-- Do not grant direct client inserts into orders/items; checkout uses place_order RPC.
revoke insert, update, delete on public.orders from anon, authenticated;
revoke insert, update, delete on public.order_items from anon, authenticated;
grant execute on function public.place_order(uuid,jsonb,text,text,text) to authenticated;

-- Admin bootstrap:
-- After creating your own account, replace YOUR_USER_UUID below and run:
-- update public.profiles set role='admin' where id='YOUR_USER_UUID';
