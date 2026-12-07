-- دليفري بني مزار: إضافة المندوبين وتتبع GPS دون حذف أي بيانات.
-- مهم: شغّل أول أمر ALTER TYPE وحده في SQL Editor، ثم شغّل باقي الملف.

alter type public.user_role add value if not exists 'courier';

-- بيانات المندوبين وطلبات الانضمام
create table if not exists public.courier_applications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null unique references public.profiles(id) on delete cascade,
  phone text not null,
  vehicle text not null default 'مشاة',
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  created_at timestamptz not null default now()
);

-- ربط الطلب بالمندوب وإحداثيات عنوان العميل (اختيارية)
alter table public.orders
  add column if not exists courier_id uuid references public.profiles(id) on delete set null,
  add column if not exists delivery_lat double precision,
  add column if not exists delivery_lng double precision;

create index if not exists orders_courier_idx on public.orders(courier_id);

-- آخر موقع معروف لكل مندوب
create table if not exists public.courier_locations (
  courier_id uuid primary key references public.profiles(id) on delete cascade,
  latitude double precision not null check (latitude between -90 and 90),
  longitude double precision not null check (longitude between -180 and 180),
  updated_at timestamptz not null default now()
);

alter table public.courier_applications enable row level security;
alter table public.courier_locations enable row level security;

grant select, insert, update on public.courier_applications to authenticated;
grant select, insert, update, delete on public.courier_locations to authenticated;

drop policy if exists "courier application read self or admin" on public.courier_applications;
create policy "courier application read self or admin" on public.courier_applications
for select using (user_id=auth.uid() or public.is_admin());

drop policy if exists "courier application insert self" on public.courier_applications;
create policy "courier application insert self" on public.courier_applications
for insert with check (
  user_id=auth.uid() and status='pending'
  and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='customer')
);

drop policy if exists "admin updates courier applications" on public.courier_applications;
create policy "admin updates courier applications" on public.courier_applications
for update using (public.is_admin()) with check (public.is_admin());

drop policy if exists "courier location visible to involved users" on public.courier_locations;
create policy "courier location visible to involved users" on public.courier_locations
for select using (
  courier_id=auth.uid()
  or public.is_admin()
  or exists (
    select 1 from public.orders o
    where o.courier_id=courier_locations.courier_id
      and o.customer_id=auth.uid()
      and o.status='on_the_way'
  )
);

drop policy if exists "courier shares own location" on public.courier_locations;
create policy "courier shares own location" on public.courier_locations
for insert with check (
  courier_id=auth.uid()
  and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='courier')
  and exists(select 1 from public.orders o where o.courier_id=auth.uid() and o.status='on_the_way')
);

drop policy if exists "courier updates own location" on public.courier_locations;
create policy "courier updates own location" on public.courier_locations
for update using (
  courier_id=auth.uid()
  and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='courier')
  and exists(select 1 from public.orders o where o.courier_id=auth.uid() and o.status='on_the_way')
) with check (
  courier_id=auth.uid()
  and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='courier')
  and exists(select 1 from public.orders o where o.courier_id=auth.uid() and o.status='on_the_way')
);

drop policy if exists "courier removes own location" on public.courier_locations;
create policy "courier removes own location" on public.courier_locations
for delete using (courier_id=auth.uid() or public.is_admin());

-- العميل وصاحب المحل والمندوب المعيّن والإدارة يرون الطلب حسب الصلاحية.
drop policy if exists "orders read customer owner admin" on public.orders;
create policy "orders read customer owner admin" on public.orders
for select using (
  customer_id=auth.uid()
  or courier_id=auth.uid()
  or exists(select 1 from public.stores s where s.id=store_id and s.owner_id=auth.uid())
  or public.is_admin()
);

-- المندوب المعيّن يستطيع تحديث حالة طلبه فقط (الصلاحية على عمود status فقط).
drop policy if exists "orders courier updates assigned status" on public.orders;
create policy "orders courier updates assigned status" on public.orders
for update using (courier_id=auth.uid())
with check (courier_id=auth.uid());

-- تعيين المندوب للإدارة فقط. صلاحية العمود مع سياسة الإدارة.
grant update(courier_id) on public.orders to authenticated;
drop policy if exists "admin assigns courier" on public.orders;
create policy "admin assigns courier" on public.orders
for update using (public.is_admin()) with check (public.is_admin());

-- لا يستطيع المستخدم اعتماد نفسه كمندوب. الاعتماد يتم عبر هذه الدالة للإدارة فقط.
create or replace function public.review_courier_application(p_application_id uuid, p_status text)
returns void language plpgsql security definer set search_path=public
as $$
declare v_user_id uuid;
begin
  if not public.is_admin() then raise exception 'غير مسموح'; end if;
  if p_status not in ('approved','rejected') then raise exception 'حالة غير صحيحة'; end if;
  select user_id into v_user_id from public.courier_applications where id=p_application_id;
  if v_user_id is null then raise exception 'طلب الانضمام غير موجود'; end if;
  update public.courier_applications set status=p_status where id=p_application_id;
  if p_status='approved' then
    update public.profiles set role='courier' where id=v_user_id;
  end if;
end;
$$;
grant execute on function public.review_courier_application(uuid,text) to authenticated;

-- السماح بتحديث حالة الطلب من المندوب المعيّن؛ لا تمنحه صلاحية تعديل السعر أو بيانات العميل.
grant update(status) on public.orders to authenticated;

-- تفعيل بث Realtime لمواقع المندوبين إذا لم يكن الجدول مضافًا بالفعل.
do $$
begin
  execute 'alter publication supabase_realtime add table public.courier_locations';
exception when duplicate_object then null;
when undefined_object then null;
end $$;

create or replace function public.place_order_with_location(
  p_store_id uuid,
  p_items jsonb,
  p_phone text,
  p_address text,
  p_notes text default '',
  p_lat double precision default null,
  p_lng double precision default null
)
returns uuid language plpgsql security definer set search_path=public
as $$
declare v_order_id uuid;
begin
  if (p_lat is null) <> (p_lng is null) then
    raise exception 'إحداثيات الموقع غير مكتملة';
  end if;
  if p_lat is not null and (p_lat < -90 or p_lat > 90 or p_lng < -180 or p_lng > 180) then
    raise exception 'إحداثيات الموقع غير صحيحة';
  end if;
  v_order_id := public.place_order(p_store_id,p_items,p_phone,p_address,p_notes);
  update public.orders set delivery_lat=p_lat, delivery_lng=p_lng
    where id=v_order_id and customer_id=auth.uid();
  return v_order_id;
end;
$$;
grant execute on function public.place_order_with_location(uuid,jsonb,text,text,text,double precision,double precision) to authenticated;

-- صور المحلات والمنتجات عبر Supabase Storage
alter table public.stores add column if not exists logo_url text;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('delivery-images', 'delivery-images', true, 5242880, array['image/jpeg','image/png','image/webp','image/gif'])
on conflict (id) do update set public=true, file_size_limit=5242880,
  allowed_mime_types=array['image/jpeg','image/png','image/webp','image/gif'];

drop policy if exists "delivery images public read" on storage.objects;
create policy "delivery images public read" on storage.objects
for select using (bucket_id='delivery-images');

drop policy if exists "users upload own delivery images" on storage.objects;
create policy "users upload own delivery images" on storage.objects
for insert to authenticated with check (
  bucket_id='delivery-images' and (storage.foldername(name))[1]=auth.uid()::text
);

drop policy if exists "users update own delivery images" on storage.objects;
create policy "users update own delivery images" on storage.objects
for update to authenticated using (
  bucket_id='delivery-images' and (storage.foldername(name))[1]=auth.uid()::text
) with check (
  bucket_id='delivery-images' and (storage.foldername(name))[1]=auth.uid()::text
);

drop policy if exists "users delete own delivery images" on storage.objects;
create policy "users delete own delivery images" on storage.objects
for delete to authenticated using (
  bucket_id='delivery-images' and (storage.foldername(name))[1]=auth.uid()::text
);

-- طريقة الدفع المختارة تحفظ مع الطلب؛ التحويلات هنا يدوية وليست بوابة دفع آلية.
alter table public.orders add column if not exists payment_method text not null default 'cash'
  check (payment_method in ('cash','vodafone_cash','etisalat_cash','instapay'));

-- استبدال دالة إنشاء الطلب بنسخة تحفظ اختيار طريقة الدفع مع الإحداثيات.
drop function if exists public.place_order_with_location(uuid,jsonb,text,text,text,double precision,double precision);
create or replace function public.place_order_with_location(
  p_store_id uuid,
  p_items jsonb,
  p_phone text,
  p_address text,
  p_notes text default '',
  p_lat double precision default null,
  p_lng double precision default null,
  p_payment_method text default 'cash'
)
returns uuid language plpgsql security definer set search_path=public
as $$
declare v_order_id uuid;
begin
  if (p_lat is null) <> (p_lng is null) then
    raise exception 'إحداثيات الموقع غير مكتملة';
  end if;
  if p_lat is not null and (p_lat < -90 or p_lat > 90 or p_lng < -180 or p_lng > 180) then
    raise exception 'إحداثيات الموقع غير صحيحة';
  end if;
  if p_payment_method not in ('cash','vodafone_cash','etisalat_cash','instapay') then
    raise exception 'طريقة الدفع غير مدعومة';
  end if;
  v_order_id := public.place_order(p_store_id,p_items,p_phone,p_address,p_notes);
  update public.orders set delivery_lat=p_lat, delivery_lng=p_lng, payment_method=p_payment_method
    where id=v_order_id and customer_id=auth.uid();
  return v_order_id;
end;
$$;
grant execute on function public.place_order_with_location(uuid,jsonb,text,text,text,double precision,double precision,text) to authenticated;
