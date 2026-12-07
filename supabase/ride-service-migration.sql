-- خدمة مستقلة لطلب مواصلة (توك توك / موتوسيكل)
create table if not exists public.ride_pricing (
  id boolean primary key default true check (id),
  tuk_tuk_per_km numeric(10,2) not null default 0,
  motorcycle_per_km numeric(10,2) not null default 0,
  tuk_tuk_minimum numeric(10,2) not null default 0,
  motorcycle_minimum numeric(10,2) not null default 0,
  updated_at timestamptz not null default now()
);
insert into public.ride_pricing(id) values(true) on conflict(id) do nothing;
create table if not exists public.rides (
  id uuid primary key default gen_random_uuid(),
  customer_id uuid not null references auth.users(id) on delete cascade,
  vehicle_type text not null check(vehicle_type in ('tuk_tuk','motorcycle')),
  pickup_address text not null,
  destination_address text not null,
  pickup_lat double precision not null,
  pickup_lng double precision not null,
  destination_lat double precision not null,
  destination_lng double precision not null,
  route_distance_km numeric(10,2) not null,
  price_per_km numeric(10,2) not null,
  fare numeric(10,2) not null,
  status text not null default 'new' check(status in ('new','accepted','on_the_way','completed','cancelled')),
  created_at timestamptz not null default now()
);
alter table public.ride_pricing enable row level security;
alter table public.rides enable row level security;
drop policy if exists "ride pricing readable" on public.ride_pricing;
create policy "ride pricing readable" on public.ride_pricing for select to authenticated using(true);
drop policy if exists "admin update ride pricing" on public.ride_pricing;
create policy "admin update ride pricing" on public.ride_pricing for update to authenticated using(exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='admin')) with check(exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='admin'));
drop policy if exists "customers read own rides" on public.rides;
create policy "customers read own rides" on public.rides for select to authenticated using(customer_id=auth.uid() or exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='admin'));
drop policy if exists "customers create own rides" on public.rides;
create policy "customers create own rides" on public.rides for insert to authenticated with check(customer_id=auth.uid());
