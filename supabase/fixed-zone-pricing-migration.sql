-- تحديث آمن لنظام المواصلة: تسعير ثابت حسب منطقة الركوب والوصول ونوع المركبة.
-- لا يحذف جداول ride_pricing أو rides ولا يحذف أي طلب قديم.

create table if not exists public.ride_zones (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.ride_zone_rates (
  id uuid primary key default gen_random_uuid(),
  from_zone_id uuid not null references public.ride_zones(id) on delete restrict,
  to_zone_id uuid not null references public.ride_zones(id) on delete restrict,
  vehicle_type text not null check (vehicle_type in ('tuk_tuk','motorcycle')),
  fare numeric(10,2) not null check (fare > 0),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint ride_zone_rates_route_vehicle_unique unique(from_zone_id,to_zone_id,vehicle_type)
);

-- أعمدة إضافية لطلبات المواصلة الجديدة. تبقى أعمدة المسافة القديمة للطلبات السابقة فقط.
alter table public.rides
  add column if not exists pickup_zone_id uuid references public.ride_zones(id) on delete restrict,
  add column if not exists destination_zone_id uuid references public.ride_zones(id) on delete restrict,
  add column if not exists pickup_zone_name text,
  add column if not exists destination_zone_name text;

-- حقول الإحداثيات والمسافة وسعر الكيلومتر لم تعد مطلوبة للطلبات الجديدة.
-- إسقاط NOT NULL لا يحذف القيم القديمة.
alter table public.rides alter column pickup_lat drop not null;
alter table public.rides alter column pickup_lng drop not null;
alter table public.rides alter column destination_lat drop not null;
alter table public.rides alter column destination_lng drop not null;
alter table public.rides alter column route_distance_km drop not null;
alter table public.rides alter column price_per_km drop not null;

create index if not exists ride_zone_rates_lookup_idx
  on public.ride_zone_rates(from_zone_id,to_zone_id,vehicle_type) where is_active=true;

alter table public.ride_zones enable row level security;
alter table public.ride_zone_rates enable row level security;

-- قراءة المناطق النشطة والأسعار متاحة للمستخدم المسجل لعرض السعر قبل الطلب.
drop policy if exists "active ride zones readable" on public.ride_zones;
create policy "active ride zones readable" on public.ride_zones
for select to authenticated using (is_active=true or exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='admin'));

drop policy if exists "admin manages ride zones" on public.ride_zones;
create policy "admin manages ride zones" on public.ride_zones
for all to authenticated
using (exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='admin'))
with check (exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='admin'));

drop policy if exists "active ride rates readable" on public.ride_zone_rates;
create policy "active ride rates readable" on public.ride_zone_rates
for select to authenticated using (is_active=true or exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='admin'));

drop policy if exists "admin manages ride rates" on public.ride_zone_rates;
create policy "admin manages ride rates" on public.ride_zone_rates
for all to authenticated
using (exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='admin'))
with check (exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='admin'));

grant select on public.ride_zones, public.ride_zone_rates to authenticated;
grant insert, update, delete on public.ride_zones, public.ride_zone_rates to authenticated;

-- تنبيه: لا تُحذف ride_pricing ولا بيانات rides القديمة. الكود الجديد لا يقرأ تعريفة الكيلومتر.
