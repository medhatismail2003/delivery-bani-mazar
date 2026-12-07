-- تحديث خدمة المواصلة: خريطة نقطتي الركوب والنزول + إسناد المشوار للمندوب.
-- شغّل هذا الملف مرة واحدة بعد ride-service-migration.sql في Supabase SQL Editor.

alter table public.rides
  add column if not exists courier_id uuid references public.profiles(id) on delete set null,
  add column if not exists accepted_at timestamptz,
  add column if not exists completed_at timestamptz;

create index if not exists rides_courier_idx on public.rides(courier_id);
create index if not exists rides_status_created_idx on public.rides(status, created_at desc);

alter table public.rides enable row level security;

drop policy if exists "customers read own rides" on public.rides;
drop policy if exists "customers create own rides" on public.rides;
drop policy if exists "ride participants read rides" on public.rides;
create policy "ride participants read rides" on public.rides for select to authenticated using (
  customer_id=auth.uid()
  or courier_id=auth.uid()
  or (status='new' and courier_id is null and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='courier'))
  or exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='admin')
);
create policy "customers create own rides" on public.rides for insert to authenticated with check (
  customer_id=auth.uid() and courier_id is null and status='new'
);

drop policy if exists "assigned courier updates ride status" on public.rides;
create policy "assigned courier updates ride status" on public.rides for update to authenticated
using (courier_id=auth.uid() and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='courier'))
with check (courier_id=auth.uid() and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='courier'));

grant select, insert, update on public.rides to authenticated;

-- قبول ذري يمنع مندوبين من أخذ نفس المشوار في اللحظة نفسها.
create or replace function public.accept_ride_request(p_ride_id uuid)
returns public.rides
language plpgsql security definer set search_path=public
as $$
declare v_ride public.rides;
begin
  if not exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='courier') then
    raise exception 'قبول المشاوير متاح للمندوبين المعتمدين فقط';
  end if;
  update public.rides
    set courier_id=auth.uid(), status='accepted', accepted_at=now()
    where id=p_ride_id and status='new' and courier_id is null
    returning * into v_ride;
  if v_ride.id is null then raise exception 'هذا المشوار قبله مندوب آخر أو لم يعد متاحًا'; end if;
  return v_ride;
end;
$$;
grant execute on function public.accept_ride_request(uuid) to authenticated;

-- السماح للمندوب بتحديث الحالة فقط، مع منع إعادة إسناد المشوار.
grant update(status) on public.rides to authenticated;

-- السماح بقراءة موقع مندوب المواصلة للعميل صاحب الرحلة.
drop policy if exists "courier location visible to involved users" on public.courier_locations;
create policy "courier location visible to involved users" on public.courier_locations
for select using (
  courier_id=auth.uid() or public.is_admin()
  or exists(select 1 from public.orders o where o.courier_id=courier_locations.courier_id and o.customer_id=auth.uid() and o.status='on_the_way')
  or exists(select 1 from public.rides r where r.courier_id=courier_locations.courier_id and r.customer_id=auth.uid() and r.status='on_the_way')
);
drop policy if exists "courier shares own location" on public.courier_locations;
create policy "courier shares own location" on public.courier_locations
for insert with check (
  courier_id=auth.uid() and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='courier')
  and (exists(select 1 from public.orders o where o.courier_id=auth.uid() and o.status='on_the_way')
    or exists(select 1 from public.rides r where r.courier_id=auth.uid() and r.status='on_the_way'))
);
drop policy if exists "courier updates own location" on public.courier_locations;
create policy "courier updates own location" on public.courier_locations
for update using (
  courier_id=auth.uid() and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='courier')
  and (exists(select 1 from public.orders o where o.courier_id=auth.uid() and o.status='on_the_way')
    or exists(select 1 from public.rides r where r.courier_id=auth.uid() and r.status='on_the_way'))
) with check (
  courier_id=auth.uid() and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='courier')
  and (exists(select 1 from public.orders o where o.courier_id=auth.uid() and o.status='on_the_way')
    or exists(select 1 from public.rides r where r.courier_id=auth.uid() and r.status='on_the_way'))
);

do $$ begin
  execute 'alter publication supabase_realtime add table public.rides';
exception when duplicate_object then null; when undefined_object then null; end $$;
