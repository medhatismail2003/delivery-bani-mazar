-- دليفري بني مزار: نظام المناطق والتسعير الثابت
-- إضافة للجداول الحالية دون حذف الطلبات أو بيانات المحلات.
-- نفّذ هذا الملف مرة واحدة في Supabase SQL Editor.
-- يتطلب وجود public.is_admin() كما في إعدادات المشروع الحالية.

create table if not exists public.delivery_zones (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  zone_kind text not null default 'village'
    check (zone_kind in ('city','village','neighborhood')),
  is_active boolean not null default true,
  sort_order integer not null default 0,
  created_at timestamptz not null default now()
);

create table if not exists public.zone_rates (
  id uuid primary key default gen_random_uuid(),
  service_type text not null
    check (service_type in ('delivery','tuk_tuk','motorcycle')),
  from_zone_id uuid references public.delivery_zones(id) on delete cascade,
  to_zone_id uuid not null references public.delivery_zones(id) on delete cascade,
  fixed_price numeric(10,2) not null check (fixed_price >= 0),
  is_active boolean not null default true,
  updated_at timestamptz not null default now(),
  constraint zone_rates_delivery_origin_check
    check ((service_type = 'delivery' and from_zone_id is null)
        or (service_type in ('tuk_tuk','motorcycle') and from_zone_id is not null))
);

create unique index if not exists zone_rates_unique_route_idx
on public.zone_rates (
  service_type,
  coalesce(from_zone_id, '00000000-0000-0000-0000-000000000000'::uuid),
  to_zone_id
);

alter table public.orders
  add column if not exists delivery_zone_id uuid
    references public.delivery_zones(id) on delete set null,
  add column if not exists delivery_fee numeric(10,2) not null default 0
    check (delivery_fee >= 0);

alter table public.rides
  add column if not exists pickup_zone_id uuid
    references public.delivery_zones(id) on delete set null,
  add column if not exists destination_zone_id uuid
    references public.delivery_zones(id) on delete set null;

-- GPS كان إلزاميًا في النسخة السابقة؛ نجعله اختياريًا لأن التسعير أصبح بالمناطق.
alter table public.rides
  alter column pickup_lat drop not null,
  alter column pickup_lng drop not null,
  alter column destination_lat drop not null,
  alter column destination_lng drop not null,
  alter column route_distance_km drop not null;

create index if not exists delivery_zones_active_idx
  on public.delivery_zones(is_active, sort_order);
create index if not exists zone_rates_lookup_idx
  on public.zone_rates(service_type, from_zone_id, to_zone_id, is_active);
create index if not exists orders_delivery_zone_idx
  on public.orders(delivery_zone_id);
create index if not exists rides_zone_route_idx
  on public.rides(pickup_zone_id, destination_zone_id);

-- منطقة المدينة تُضاف كبداية. أضف القرى والأحياء من لوحة الإدارة.
insert into public.delivery_zones(name, zone_kind, is_active, sort_order)
values ('مدينة بني مزار', 'city', true, 1)
on conflict(name) do nothing;

alter table public.delivery_zones enable row level security;
alter table public.zone_rates enable row level security;

grant select on public.delivery_zones, public.zone_rates to anon, authenticated;
grant insert, update, delete on public.delivery_zones, public.zone_rates to authenticated;

drop policy if exists "active zones readable" on public.delivery_zones;
create policy "active zones readable" on public.delivery_zones
for select using (is_active = true or public.is_admin());

drop policy if exists "admin manages zones" on public.delivery_zones;
create policy "admin manages zones" on public.delivery_zones
for all using (public.is_admin()) with check (public.is_admin());

drop policy if exists "active zone rates readable" on public.zone_rates;
create policy "active zone rates readable" on public.zone_rates
for select using (
  (
    is_active = true
    and exists(select 1 from public.delivery_zones z
      where z.id = zone_rates.to_zone_id and z.is_active = true)
    and (
      from_zone_id is null
      or exists(select 1 from public.delivery_zones z
        where z.id = zone_rates.from_zone_id and z.is_active = true)
    )
  ) or public.is_admin()
);

drop policy if exists "admin manages zone rates" on public.zone_rates;
create policy "admin manages zone rates" on public.zone_rates
for all using (public.is_admin()) with check (public.is_admin());

-- جلب السعر وفق الخدمة والمنطقة/المسار المحدد.
create or replace function public.get_zone_fare(
  p_service_type text,
  p_from_zone_id uuid,
  p_to_zone_id uuid
)
returns numeric
language plpgsql
stable
security definer
set search_path = public
as $$
declare v_price numeric(10,2);
begin
  select fixed_price into v_price
  from public.zone_rates
  where service_type = p_service_type
    and from_zone_id is not distinct from p_from_zone_id
    and to_zone_id = p_to_zone_id
    and is_active = true
  limit 1;

  if v_price is null then
    raise exception 'لا توجد تسعيرة مفعلة لهذه المنطقة أو لهذا المشوار';
  end if;
  return v_price;
end;
$$;

-- نحتفظ بنسخة RPC القديمة ذات 8 معاملات لتظل النسخة الحالية من الموقع تعمل أثناء التحديث.

-- دالة إنشاء طلب المنتج: تضيف منطقة العميل وتحسب رسوم التوصيل من جدول الأسعار
-- على الخادم، ولا تعتمد على السعر المرسل من المتصفح.
create or replace function public.place_order_with_zone(
  p_store_id uuid,
  p_items jsonb,
  p_phone text,
  p_address text,
  p_notes text default '',
  p_lat double precision default null,
  p_lng double precision default null,
  p_payment_method text default 'cash',
  p_delivery_zone_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_order_id uuid;
  v_delivery_fee numeric(10,2);
begin
  if auth.uid() is null then raise exception 'يجب تسجيل الدخول'; end if;
  if p_delivery_zone_id is null then raise exception 'اختر منطقة التوصيل'; end if;
  if (p_lat is null) <> (p_lng is null) then
    raise exception 'إحداثيات الموقع غير مكتملة';
  end if;
  if p_lat is not null and (p_lat < -90 or p_lat > 90 or p_lng < -180 or p_lng > 180) then
    raise exception 'إحداثيات الموقع غير صحيحة';
  end if;
  if p_payment_method not in ('cash','vodafone_cash','etisalat_cash','instapay') then
    raise exception 'طريقة الدفع غير مدعومة';
  end if;

  v_delivery_fee := public.get_zone_fare('delivery', null, p_delivery_zone_id);
  v_order_id := public.place_order(p_store_id,p_items,p_phone,p_address,p_notes);

  update public.orders
  set delivery_lat = p_lat,
      delivery_lng = p_lng,
      payment_method = p_payment_method,
      delivery_zone_id = p_delivery_zone_id,
      delivery_fee = v_delivery_fee
  where id = v_order_id and customer_id = auth.uid();

  if not found then raise exception 'تعذر حفظ بيانات الطلب'; end if;
  return v_order_id;
end;
$$;

revoke all on function public.get_zone_fare(text, uuid, uuid) from public;
grant execute on function public.get_zone_fare(text, uuid, uuid) to anon, authenticated;
revoke all on function public.place_order_with_zone(uuid,jsonb,text,text,text,double precision,double precision,text,uuid) from public, anon;
grant execute on function public.place_order_with_zone(uuid,jsonb,text,text,text,double precision,double precision,text,uuid) to authenticated;

-- يسمح للعميل بقراءة رسوم طلبه كجزء من سياسة قراءة الطلبات الحالية.
-- لا نمنح العميل صلاحية تعديل delivery_fee أو حقول التسعير مباشرة.
