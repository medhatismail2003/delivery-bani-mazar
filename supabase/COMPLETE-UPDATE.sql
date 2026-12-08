-- دليفري بني مزار: التحديث الشامل الآمن
-- شغّل هذا الملف بعد الترحيلات الأساسية الموجودة في README.
-- لا يحذف أي طلب أو محل أو منتج أو صورة موجودة.

-- 1) نظام التسعير الثابت حسب المناطق (إعادة إنشاء آمنة إن كان منفذًا سابقًا)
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


-- 2) إضافة أحياء وقرى مركز بني مزار
-- دليفري بني مزار: إضافة مناطق المدينة وقرى المركز إلى جدول التسعير
-- آمن لإعادة التشغيل: لا يحذف أو يعدل أي منطقة أو سعر موجود.
-- يتطلب تشغيل migration الأساسي delivery-bani-mazar-zone-pricing-final.sql أولاً.
-- الأسعار لا تُضاف هنا؛ بعد التشغيل حدّد أسعار كل منطقة من لوحة الإدارة.

-- أحياء/قطاعات مدينة بني مزار (تقسيم عملي للتسعير داخل المدينة)
insert into public.delivery_zones (name, zone_kind, is_active, sort_order)
values
  ('مدينة بني مزار - ميدان الشهداء', 'neighborhood', true, 10),
  ('مدينة بني مزار - شارع الجمهورية', 'neighborhood', true, 11),
  ('مدينة بني مزار - قبلي بورسعيد وطريق السلخانة', 'neighborhood', true, 12),
  ('مدينة بني مزار - طريق نزلة الدليل', 'neighborhood', true, 13),
  ('مدينة بني مزار - شرق المحطة وشارع زين العابدين', 'neighborhood', true, 14)
on conflict (name) do nothing;

-- قرى مركز بني مزار، مرتبة بحسب الوحدات المحلية المذكورة في دليل تقسيم المركز.
-- مدينة بني مزار (الوحدة المحلية):
insert into public.delivery_zones (name, zone_kind, is_active, sort_order)
values
  ('أبو جرج', 'village', true, 101),
  ('أبو الهوى', 'village', true, 102),
  -- وحدة القيس:
  ('القيس', 'village', true, 201),
  ('طمبو', 'village', true, 202),
  ('الشيخ عطا', 'village', true, 203),
  ('السعدية', 'village', true, 204),
  ('منشأة القيس', 'village', true, 205),
  -- وحدة بني علي:
  ('بني علي', 'village', true, 301),
  ('أبشاق (إيشاق الغزال)', 'village', true, 302),
  ('السنارية', 'village', true, 303),
  ('معصرة حجاج', 'village', true, 304),
  ('بلة المستجدة', 'village', true, 305),
  ('أم الساس', 'village', true, 306),
  ('نزلة خلف', 'village', true, 307),
  ('منشية بكير', 'village', true, 308),
  ('منشية جلال', 'village', true, 309),
  -- وحدة أبو جرج:
  ('صفط أبو جرج', 'village', true, 401),
  ('المودة', 'village', true, 402),
  ('الجندية', 'village', true, 403),
  -- وحدة صندفا:
  ('صندفا', 'village', true, 501),
  ('أشروبة', 'village', true, 502),
  ('البهنسا', 'village', true, 503),
  ('النجاح', 'village', true, 504),
  ('السنقورية', 'village', true, 505),
  ('أبو العودين', 'village', true, 506),
  ('كفر أبو العودين', 'village', true, 508),
  ('منشية اليوسفي', 'village', true, 507),
  -- وحدة بني صامت:
  ('بني صامت', 'village', true, 601),
  ('الشيخ فضل', 'village', true, 602),
  ('منشية الشيخ فضل', 'village', true, 603),
  ('الناصرية', 'village', true, 604),
  ('السلام', 'village', true, 605),
  ('حماضة', 'village', true, 606),
  -- وحدة الحسينية:
  ('الحسينية', 'village', true, 701),
  ('كفر الشيخ إبراهيم', 'village', true, 702),
  ('منشأة أبو عزيز', 'village', true, 703),
  ('نزلة عمرو', 'village', true, 704),
  -- وحدة شلقام:
  ('شلقام', 'village', true, 801),
  ('الجرنوس', 'village', true, 802),
  ('أعطو', 'village', true, 803),
  ('أبو العباس', 'village', true, 804),
  ('أبطوجة', 'village', true, 805),
  ('بردونة الأشراف', 'village', true, 806),
  ('ساقولا', 'village', true, 807)
on conflict (name) do nothing;

-- ملاحظة: هذا يضيف المناطق كخيارات تسعير فقط ولا ينشئ أسعارًا افتراضية.
-- يجب إدخال سعر التوصيل لكل منطقة، وسعر المشوار لكل (منطقة انطلاق، منطقة وصول، نوع مركبة).
-- راجع الأسماء محليًا قبل اعتمادها نهائيًا؛ قد تختلف كتابة بعض الأسماء بين المصادر الرسمية والمتداولة.

-- إعدادات المنصة: نسبة العمولة الافتراضية 10% وتتحكم بها الإدارة.
create table if not exists public.platform_settings (
  id boolean primary key default true check (id=true),
  commission_percent numeric(5,2) not null default 10 check (commission_percent between 0 and 100),
  updated_at timestamptz not null default now()
);
insert into public.platform_settings(id,commission_percent) values(true,10)
on conflict(id) do nothing;
alter table public.platform_settings enable row level security;
grant select on public.platform_settings to authenticated;
drop policy if exists "authenticated read platform settings" on public.platform_settings;
create policy "authenticated read platform settings" on public.platform_settings
  for select to authenticated using(true);

create or replace function public.enforce_platform_product_price()
returns trigger language plpgsql security definer set search_path=public
as $$
declare v_percent numeric(5,2);
begin
  select commission_percent into v_percent from public.platform_settings where id=true;
  v_percent := coalesce(v_percent,10);
  new.original_price := coalesce(new.original_price,new.price);
  new.price := round(new.original_price*(1+v_percent/100),2);
  return new;
end;
$$;
drop trigger if exists products_apply_platform_commission on public.products;
create trigger products_apply_platform_commission
before insert or update of original_price,price on public.products
for each row execute function public.enforce_platform_product_price();

create or replace function public.admin_update_commission(p_percent numeric)
returns void language plpgsql security definer set search_path=public
as $$
begin
  if not public.is_admin() then raise exception 'تغيير نسبة المنصة للإدارة فقط'; end if;
  if p_percent is null or p_percent<0 or p_percent>100 then raise exception 'النسبة يجب أن تكون بين 0 و100'; end if;
  update public.platform_settings set commission_percent=p_percent,updated_at=now() where id=true;
  update public.products set price=round(coalesce(original_price,price)*(1+p_percent/100),2),
    original_price=coalesce(original_price,price);
end;
$$;
grant execute on function public.admin_update_commission(numeric) to authenticated;

-- 3) إشعارات داخل الموقع + صلاحيات الطلبات + اعتماد المحلات
create table if not exists public.user_notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  title text not null,
  body text not null default '',
  notification_type text not null default 'general',
  related_order_id uuid references public.orders(id) on delete set null,
  is_read boolean not null default false,
  created_at timestamptz not null default now()
);
create index if not exists user_notifications_user_created_idx
  on public.user_notifications(user_id, created_at desc);
alter table public.user_notifications enable row level security;
grant select on public.user_notifications to authenticated;
grant update(is_read) on public.user_notifications to authenticated;
drop policy if exists "users read own notifications" on public.user_notifications;
create policy "users read own notifications" on public.user_notifications
  for select to authenticated using (user_id=auth.uid());
drop policy if exists "users mark own notifications read" on public.user_notifications;
create policy "users mark own notifications read" on public.user_notifications
  for update to authenticated using (user_id=auth.uid()) with check (user_id=auth.uid());

create or replace function public.notify_order_participants()
returns trigger language plpgsql security definer set search_path=public
as $$
declare v_owner uuid;
begin
  if tg_op='INSERT' then
    select owner_id into v_owner from public.stores where id=new.store_id;
    if v_owner is not null then
      insert into public.user_notifications(user_id,title,body,notification_type,related_order_id)
      values(v_owner,'طلب جديد','وصلك طلب جديد. افتح لوحة المحل لمراجعته.','new_order',new.id);
    end if;
    return new;
  end if;
  if new.status is distinct from old.status then
    if new.status='preparing' then
      insert into public.user_notifications(user_id,title,body,notification_type,related_order_id)
      select id,'طلب جاهز للتوصيل','يوجد طلب جاهز للاستلام والتوصيل.','delivery_available',new.id
      from public.profiles where role='courier';
    end if;
    insert into public.user_notifications(user_id,title,body,notification_type,related_order_id)
    values(new.customer_id,'تحديث حالة طلبك',
      case new.status::text
        when 'accepted' then 'المحل وافق على طلبك.'
        when 'preparing' then 'المحل جهّز طلبك وأصبح متاحًا للمندوبين.'
        when 'on_the_way' then 'المندوب قبل التوصيل والطلب في طريقه إليك.'
        when 'delivered' then 'تم تسجيل تسليم طلبك.'
        when 'cancelled' then 'تم رفض أو إلغاء الطلب.'
        else 'تم تحديث حالة الطلب.' end,
      'order_status',new.id);
  end if;
  if new.courier_id is distinct from old.courier_id and new.courier_id is not null then
    insert into public.user_notifications(user_id,title,body,notification_type,related_order_id)
    values(new.courier_id,'تم إسناد طلب إليك','أصبح هذا الطلب ضمن توصيلاتك.','courier_assigned',new.id);
    insert into public.user_notifications(user_id,title,body,notification_type,related_order_id)
    values(new.customer_id,'تم تعيين مندوب','تم ربط مندوب بطلبك، وسيظهر موقعه عند بدء التوصيل.','courier_assigned',new.id);
  end if;
  return new;
end;
$$;
drop trigger if exists orders_notify_insert on public.orders;
create trigger orders_notify_insert after insert on public.orders
for each row execute function public.notify_order_participants();
drop trigger if exists orders_notify_update on public.orders;
create trigger orders_notify_update after update of status,courier_id on public.orders
for each row execute function public.notify_order_participants();

do $$ begin
  alter publication supabase_realtime add table public.user_notifications;
exception when duplicate_object then null; when undefined_object then null;
end $$;

-- إلغاء التفعيل التلقائي لصاحب المحل عند التسجيل؛ الحساب يبقى مشتريًا حتى اعتماد الإدارة.
drop trigger if exists store_created_set_owner on public.stores;
update public.profiles p set role='customer'
where p.role='owner'
  and not exists(select 1 from public.stores s where s.owner_id=p.id and s.status='approved');

-- اعتماد المحل من الإدارة فقط، وتفعيل دور صاحبه بعد الموافقة.
create or replace function public.review_store_application(p_store_id uuid,p_status text)
returns void language plpgsql security definer set search_path=public
as $$
declare v_owner uuid;
begin
  if not public.is_admin() then raise exception 'هذه العملية للإدارة فقط'; end if;
  if p_status is null or p_status not in ('approved','rejected') then raise exception 'حالة غير صحيحة'; end if;
  select owner_id into v_owner from public.stores where id=p_store_id;
  if v_owner is null then raise exception 'المحل غير موجود'; end if;
  update public.stores set status=p_status::public.store_status where id=p_store_id;
  if p_status='approved' then
    update public.profiles set role='owner' where id=v_owner and role<>'admin';
  end if;
end;
$$;
grant execute on function public.review_store_application(uuid,text) to authenticated;

-- صاحب المحل فقط: جديد -> قبول/رفض، مقبول -> جاهز للمندوب.
create or replace function public.owner_update_order_status(p_order_id uuid,p_status text)
returns void language plpgsql security definer set search_path=public
as $$
declare v_order public.orders;
begin
  if not exists(select 1 from public.profiles where id=auth.uid() and role='owner') then
    raise exception 'تحديث الطلب متاح لصاحب المحل فقط';
  end if;
  if p_status is null then raise exception 'اختر حالة صحيحة'; end if;
  select o.* into v_order from public.orders o
    join public.stores s on s.id=o.store_id
    where o.id=p_order_id and s.owner_id=auth.uid();
  if v_order.id is null then raise exception 'الطلب غير موجود أو لا يخص محلك'; end if;
  if v_order.status::text='new' and p_status not in ('accepted','cancelled') then
    raise exception 'يمكنك قبول الطلب أو رفضه فقط';
  elsif v_order.status::text='accepted' and p_status not in ('preparing','cancelled') then
    raise exception 'بعد القبول يمكنك تجهيز الطلب أو إلغاءه قبل استلام المندوب';
  else
    if v_order.status::text not in ('new','accepted') then raise exception 'لم يعد بإمكان المحل تعديل هذه الحالة'; end if;
  end if;
  update public.orders set status=p_status::public.order_status where id=p_order_id;
end;
$$;
grant execute on function public.owner_update_order_status(uuid,text) to authenticated;

-- المندوب المعتمد يقبل طلبًا جاهزًا مرة واحدة فقط؛ الإسناد ذري لمنع تكرار القبول.
create or replace function public.courier_accept_order(p_order_id uuid)
returns void language plpgsql security definer set search_path=public
as $$
begin
  if not exists(select 1 from public.profiles where id=auth.uid() and role='courier') then
    raise exception 'قبول التوصيل للمندوبين المعتمدين فقط';
  end if;
  update public.orders set courier_id=auth.uid()
    where id=p_order_id and status='preparing' and courier_id is null;
  if not found then raise exception 'الطلب أخذه مندوب آخر أو لم يعد متاحًا'; end if;
end;
$$;
grant execute on function public.courier_accept_order(uuid) to authenticated;

create or replace function public.courier_update_order_status(p_order_id uuid,p_status text)
returns void language plpgsql security definer set search_path=public
as $$
begin
  if not exists(select 1 from public.profiles where id=auth.uid() and role='courier') then
    raise exception 'هذه العملية للمندوب المعتمد فقط';
  end if;
  if p_status is null or p_status not in ('on_the_way','delivered') then raise exception 'الحالة المطلوبة غير مسموحة'; end if;
  if p_status='on_the_way' then
    update public.orders set status='on_the_way' where id=p_order_id and courier_id=auth.uid() and status='preparing';
  else
    update public.orders set status='delivered' where id=p_order_id and courier_id=auth.uid() and status='on_the_way';
  end if;
  if not found then raise exception 'الطلب غير مسند إليك أو تم إنهاؤه'; end if;
end;
$$;
grant execute on function public.courier_update_order_status(uuid,text) to authenticated;

-- المندوب يرى الطلبات الجاهزة غير المسندة، إضافة إلى طلباته فقط.
drop policy if exists "orders read customer owner admin" on public.orders;
create policy "orders read customer owner admin" on public.orders for select to authenticated using (
  customer_id=auth.uid()
  or courier_id=auth.uid()
  or (status='preparing' and courier_id is null and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='courier'))
  or exists(select 1 from public.stores s where s.id=store_id and s.owner_id=auth.uid())
  or public.is_admin()
);

-- السماح للمندوب بقراءة محتويات الطلبات الجاهزة المتاحة أو المسندة إليه.
drop policy if exists "order items visible to involved users" on public.order_items;
create policy "order items visible to involved users" on public.order_items for select to authenticated using (
  exists(select 1 from public.orders o where o.id=order_id and (
    o.customer_id=auth.uid()
    or o.courier_id=auth.uid()
    or (o.status='preparing' and o.courier_id is null and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='courier'))
    or exists(select 1 from public.stores s where s.id=o.store_id and s.owner_id=auth.uid())
    or public.is_admin()
  ))
);

-- منع تعديل حالات الطلب مباشرة من المتصفح؛ التغيير عبر الدوال التي تتحقق من الدور والطلب.
revoke update on public.orders from authenticated;
revoke update(status,courier_id) on public.orders from authenticated;

-- إشعارات طلبات المواصلة أيضًا.
create or replace function public.notify_ride_participants()
returns trigger language plpgsql security definer set search_path=public
as $$
begin
  if tg_op='INSERT' then
    insert into public.user_notifications(user_id,title,body,notification_type)
    select id,'طلب مواصلة جديد','يوجد طلب مواصلة جديد متاح للقبول.','ride_available'
    from public.profiles where role='courier';
    return new;
  end if;
  if new.status is distinct from old.status then
    insert into public.user_notifications(user_id,title,body,notification_type)
    values(new.customer_id,'تحديث المشوار',
      case new.status
        when 'accepted' then 'المندوب قبل مشوارك.'
        when 'on_the_way' then 'المندوب بدأ المشوار.'
        when 'completed' then 'تم إنهاء المشوار.'
        when 'cancelled' then 'تم إلغاء المشوار.'
        else 'تم تحديث حالة المشوار.' end,
      'ride_status');
  end if;
  if new.courier_id is distinct from old.courier_id and new.courier_id is not null then
    insert into public.user_notifications(user_id,title,body,notification_type)
    values(new.courier_id,'تم إسناد مشوار إليك','أصبح هذا المشوار ضمن مهامك.','ride_assigned');
    insert into public.user_notifications(user_id,title,body,notification_type)
    values(new.customer_id,'تم تعيين مندوب للمشوار','تم ربط مندوب بطلب المواصلة.','ride_assigned');
  end if;
  return new;
end;
$$;
drop trigger if exists rides_notify_insert on public.rides;
create trigger rides_notify_insert after insert on public.rides
for each row execute function public.notify_ride_participants();
drop trigger if exists rides_notify_update on public.rides;
create trigger rides_notify_update after update of status,courier_id on public.rides
for each row execute function public.notify_ride_participants();

-- تنبيه: الإشعارات هنا داخل الموقع وفورية أثناء فتحه. إشعارات الهاتف حتى بعد إغلاق الموقع تحتاج إعداد Web Push منفصل.
