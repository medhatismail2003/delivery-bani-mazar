-- دليفري بني مزار: السماح للمندوب المعتمد بمشاركة موقعه طوال فترة العمل
-- لا يحذف أي بيانات. لا يتيح للمستخدمين الآخرين قراءة مواقع المندوبين.

alter table public.courier_locations enable row level security;
grant select, insert, update, delete on public.courier_locations to authenticated;

-- المندوب يقرأ موقعه فقط، والإدارة تتابع جميع المواقع.
drop policy if exists "courier location visible to involved users" on public.courier_locations;
drop policy if exists "courier shares own location" on public.courier_locations;
drop policy if exists "courier updates own location" on public.courier_locations;
drop policy if exists "courier removes own location" on public.courier_locations;
drop policy if exists "courier manages own live location" on public.courier_locations;

create policy "courier manages own live location" on public.courier_locations
for all to authenticated
using (
  courier_id = auth.uid()
  and exists (
    select 1 from public.profiles p
    where p.id = auth.uid() and p.role = 'courier'
  )
)
with check (
  courier_id = auth.uid()
  and exists (
    select 1 from public.profiles p
    where p.id = auth.uid() and p.role = 'courier'
  )
);

-- الإدارة فقط تستطيع قراءة كل مواقع المندوبين.
drop policy if exists "admin reads all courier locations" on public.courier_locations;
create policy "admin reads all courier locations" on public.courier_locations
for select to authenticated
using (public.is_admin());

-- المستخدم المرتبط بطلب جارٍ يستطيع رؤية موقع المندوب الذي يخدمه.
drop policy if exists "customer sees assigned courier live location" on public.courier_locations;
create policy "customer sees assigned courier live location" on public.courier_locations
for select to authenticated
using (
  exists (
    select 1 from public.orders o
    where o.courier_id = courier_locations.courier_id
      and o.customer_id = auth.uid()
      and o.status = 'on_the_way'
  )
);
