-- خدمة المواصلة لجميع الحسابات + أولوية أقرب مندوب لمدة 20 ثانية.
-- نفّذ مرة واحدة بعد COMPLETE-UPDATE.sql و ride-map-courier-migration.sql.

-- جميع الحسابات المسجلة يمكنها طلب مشوارها؛ العميل هو صاحب الطلب بغض النظر عن دوره.
create table if not exists public.ride_offers (
  id uuid primary key default gen_random_uuid(),
  ride_id uuid not null references public.rides(id) on delete cascade,
  courier_id uuid not null references public.profiles(id) on delete cascade,
  offered_at timestamptz not null default now(),
  expires_at timestamptz not null default (now()+interval '20 seconds'),
  unique(ride_id,courier_id)
);
create index if not exists ride_offers_active_idx on public.ride_offers(courier_id,expires_at);
alter table public.ride_offers enable row level security;
grant select on public.ride_offers to authenticated;
drop policy if exists "courier reads own ride offers" on public.ride_offers;
create policy "courier reads own ride offers" on public.ride_offers for select to authenticated using(courier_id=auth.uid());

drop policy if exists "ride participants read rides" on public.rides;
create policy "ride participants read rides" on public.rides for select to authenticated using (
  customer_id=auth.uid() or courier_id=auth.uid()
  or exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='admin')
  or exists(select 1 from public.ride_offers ro where ro.ride_id=rides.id and ro.courier_id=auth.uid() and ro.expires_at>now())
);
drop policy if exists "customers create own rides" on public.rides;
create policy "all signed in roles create own rides" on public.rides for insert to authenticated with check (
  customer_id=auth.uid() and courier_id is null and status='new'
);


-- يختار أقرب مندوب لديه GPS حديث، ويمنحه نافذة قبول 20 ثانية.
create or replace function public.issue_next_ride_offer(p_ride_id uuid)
returns uuid language plpgsql security definer set search_path=public
as $$
declare v_ride public.rides; v_courier uuid;
begin
  select * into v_ride from public.rides where id=p_ride_id and status='new' and courier_id is null for update;
  if not found then return null; end if;
  if exists(select 1 from public.ride_offers where ride_id=p_ride_id and expires_at>now()) then return null; end if;
  select cl.courier_id into v_courier
  from public.courier_locations cl
  join public.profiles p on p.id=cl.courier_id and p.role='courier'
  where cl.updated_at>now()-interval '10 minutes'
    and not exists(select 1 from public.ride_offers ro where ro.ride_id=p_ride_id and ro.courier_id=cl.courier_id)
  order by case when v_ride.pickup_lat is null or v_ride.pickup_lng is null then 0 else
    6371*2*asin(sqrt(least(1,
      power(sin(radians(cl.latitude-v_ride.pickup_lat)/2),2)+
      cos(radians(v_ride.pickup_lat))*cos(radians(cl.latitude))*power(sin(radians(cl.longitude-v_ride.pickup_lng)/2),2)
    ))) end asc, cl.updated_at desc
  limit 1;
  if v_courier is null then
    -- في حالة عدم وجود مواقع GPS حديثة، لا نعرض الطلب إلا عند وجود مندوب نشط لديه موقع مسجل.
    return null;
  end if;
  insert into public.ride_offers(ride_id,courier_id) values(p_ride_id,v_courier)
  on conflict(ride_id,courier_id) do nothing;
  insert into public.user_notifications(user_id,title,body,notification_type)
  values(v_courier,'طلب مواصلة قريب منك','لديك 20 ثانية لقبول طلب المواصلة قبل انتقاله للمندوب التالي.','ride_offer');
  return v_courier;
end;
$$;

create or replace function public.dispatch_new_ride()
returns trigger language plpgsql security definer set search_path=public
as $$ begin
  perform public.issue_next_ride_offer(new.id);
  return new;
end; $$;
drop trigger if exists rides_dispatch_nearest on public.rides;
create trigger rides_dispatch_nearest after insert on public.rides
for each row execute function public.dispatch_new_ride();

-- يستدعيه تطبيق المندوب دوريًا: بعد انتهاء مهلة الأول يُرسل العرض للأقرب التالي.
create or replace function public.claim_next_ride_offer()
returns void language plpgsql security definer set search_path=public
as $$
declare r record;
begin
  if not exists(select 1 from public.profiles where id=auth.uid() and role='courier') then return; end if;
  for r in select id from public.rides where status='new' and courier_id is null order by created_at asc limit 30 loop
    perform public.issue_next_ride_offer(r.id);
  end loop;
end; $$;

-- القبول ذري: لا يقبل إلا المندوب الذي لديه العرض الحالي، ولا يمكن قبول المشوار مرتين.
create or replace function public.accept_ride_request(p_ride_id uuid)
returns public.rides language plpgsql security definer set search_path=public
as $$
declare v_ride public.rides;
begin
  if not exists(select 1 from public.profiles where id=auth.uid() and role='courier') then
    raise exception 'قبول المشاوير متاح للمندوبين المعتمدين فقط';
  end if;
  if not exists(select 1 from public.ride_offers where ride_id=p_ride_id and courier_id=auth.uid() and expires_at>now()) then
    raise exception 'انتهت مهلة العرض أو انتقل الطلب لمندوب آخر';
  end if;
  update public.rides set courier_id=auth.uid(),status='accepted',accepted_at=now()
  where id=p_ride_id and status='new' and courier_id is null returning * into v_ride;
  if v_ride.id is null then raise exception 'مندوب آخر قبل المشوار بالفعل'; end if;
  return v_ride;
end; $$;
revoke all on function public.issue_next_ride_offer(uuid) from public, anon, authenticated;
grant execute on function public.claim_next_ride_offer() to authenticated;
grant execute on function public.accept_ride_request(uuid) to authenticated;

-- السماح للمشتري وصاحب المحل والمندوب برؤية مشاويرهم، والإدارة برؤية الكل.
-- لا نمنح المندوب بيانات كل الطلبات؛ فقط عروضه الحالية والمشاوير التي قبلها.

-- تعديل إشعار إنشاء المشوار: الإشعار الأول يذهب للأقرب فقط من خلال issue_next_ride_offer.
create or replace function public.notify_ride_participants()
returns trigger language plpgsql security definer set search_path=public
as $$
begin
  if tg_op='INSERT' then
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
        else 'تم تحديث حالة المشوار.' end,'ride_status');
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

-- المندوب يختار بنفسه الظهور متاحًا للمشاوير حتى قبل قبول طلب؛ حذف الموقع يوقف ظهوره.
drop policy if exists "courier shares own location" on public.courier_locations;
drop policy if exists "courier updates own location" on public.courier_locations;
drop policy if exists "courier deletes own location" on public.courier_locations;
create policy "courier shares own location" on public.courier_locations
for insert to authenticated with check(courier_id=auth.uid() and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='courier'));
create policy "courier updates own location" on public.courier_locations
for update to authenticated using(courier_id=auth.uid() and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='courier'))
with check(courier_id=auth.uid() and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='courier'));
create policy "courier deletes own location" on public.courier_locations
for delete to authenticated using(courier_id=auth.uid() and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='courier'));
