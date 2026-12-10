-- Delivery Bani Mazar V2 - additive database foundation
-- IMPORTANT: review against the live Supabase schema before execution.
-- This migration does NOT drop legacy tables, columns, policies, or data.
-- Fixed zone-to-zone fare is the active ride pricing model in this version. Legacy tables are retained for rollback only.

create extension if not exists pgcrypto;

-- Admin check is server-side and never trusts user-editable auth metadata.
create or replace function public.is_platform_admin()
returns boolean
language sql stable security definer
set search_path = public
as $$
  select exists (
    select 1 from public.profiles p
    where p.id = auth.uid() and p.role = 'admin'
  );
$$;
revoke all on function public.is_platform_admin() from public;
grant execute on function public.is_platform_admin() to authenticated;

-- Platform configuration and commission.
create table if not exists public.platform_settings_v2 (
  id boolean primary key default true check (id),
  product_commission_percent numeric(5,2) not null default 10 check (product_commission_percent between 0 and 100),
  currency_code text not null default 'EGP',
  allow_cash boolean not null default true,
  allow_manual_wallet_transfer boolean not null default true,
  updated_at timestamptz not null default now()
);
insert into public.platform_settings_v2(id) values (true) on conflict (id) do nothing;

-- Zone-to-zone fixed fares. No per-kilometre fare is stored here.
create table if not exists public.delivery_zones_v2 (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  zone_type text not null default 'village' check (zone_type in ('city','neighborhood','village')),
  is_active boolean not null default true,
  sort_order integer not null default 0,
  created_at timestamptz not null default now()
);
create table if not exists public.zone_fares_v2 (
  id uuid primary key default gen_random_uuid(),
  service_type text not null check (service_type in ('delivery','tuk_tuk','motorcycle')),
  origin_zone_id uuid references public.delivery_zones_v2(id) on delete restrict,
  destination_zone_id uuid not null references public.delivery_zones_v2(id) on delete restrict,
  fixed_fare numeric(10,2) not null check (fixed_fare >= 0),
  is_active boolean not null default true,
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now(),
  constraint zone_fares_origin_rule check (
    (service_type = 'delivery' and origin_zone_id is null) or
    (service_type in ('tuk_tuk','motorcycle') and origin_zone_id is not null)
  )
);
create unique index if not exists zone_fares_v2_route_unique
on public.zone_fares_v2(service_type, coalesce(origin_zone_id,'00000000-0000-0000-0000-000000000000'::uuid), destination_zone_id);

-- Courier services are independently requested and approved.
create table if not exists public.courier_service_requests_v2 (
  id uuid primary key default gen_random_uuid(),
  courier_id uuid not null references auth.users(id) on delete cascade,
  service_code text not null check (service_code in ('store_delivery','food_delivery','grocery_delivery','parcels','tuk_tuk_rides','motorcycle_rides','private_trips')),
  status text not null default 'pending' check (status in ('pending','approved','rejected','suspended')),
  reviewed_by uuid references auth.users(id) on delete set null,
  reviewed_at timestamptz,
  review_note text,
  created_at timestamptz not null default now(),
  unique(courier_id, service_code)
);

-- Private identity review metadata. Store the actual files in a PRIVATE Storage bucket.
create table if not exists public.identity_verifications_v2 (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  subject_type text not null check (subject_type in ('buyer','store_owner','courier')),
  document_front_path text,
  document_back_path text,
  selfie_path text,
  status text not null default 'pending' check (status in ('pending','approved','rejected','needs_resubmission')),
  submitted_at timestamptz not null default now(),
  reviewed_by uuid references auth.users(id) on delete set null,
  reviewed_at timestamptz,
  review_note text,
  verified_badge boolean not null default false,
  check (verified_badge = false or status = 'approved')
);
create index if not exists identity_verifications_v2_user_idx on public.identity_verifications_v2(user_id, submitted_at desc);

-- Shared rides. Public matching data is zone-based; exact coordinates are visible only to participants/admin.
create table if not exists public.shared_rides_v2 (
  id uuid primary key default gen_random_uuid(),
  creator_id uuid not null references auth.users(id) on delete cascade,
  vehicle_type text not null check (vehicle_type in ('tuk_tuk','motorcycle')),
  origin_zone_id uuid not null references public.delivery_zones_v2(id) on delete restrict,
  destination_zone_id uuid not null references public.delivery_zones_v2(id) on delete restrict,
  pickup_label text not null,
  destination_label text not null,
  pickup_lat double precision,
  pickup_lng double precision,
  destination_lat double precision,
  destination_lng double precision,
  seats_total smallint not null check (seats_total between 1 and 6),
  seats_available smallint not null,
  fare_total numeric(10,2) not null check (fare_total >= 0),
  fare_split_rule text not null default 'custom' check (fare_split_rule in ('equal','custom','route_based')),
  join_mode text not null default 'both' check (join_mode in ('invite','open','both')),
  status text not null default 'forming' check (status in ('forming','ready','offered','accepted','in_progress','completed','cancelled','expired')),
  courier_id uuid references auth.users(id) on delete set null,
  expires_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (seats_available between 0 and seats_total),
  check ((pickup_lat is null and pickup_lng is null) or (pickup_lat between -90 and 90 and pickup_lng between -180 and 180)),
  check ((destination_lat is null and destination_lng is null) or (destination_lat between -90 and 90 and destination_lng between -180 and 180))
);
create table if not exists public.shared_ride_participants_v2 (
  id uuid primary key default gen_random_uuid(),
  ride_id uuid not null references public.shared_rides_v2(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  seats smallint not null default 1 check (seats between 1 and 2),
  pickup_label text not null,
  dropoff_label text not null,
  pickup_lat double precision,
  pickup_lng double precision,
  dropoff_lat double precision,
  dropoff_lng double precision,
  agreed_fare numeric(10,2) not null check (agreed_fare >= 0),
  status text not null default 'joined' check (status in ('invited','joined','confirmed','cancelled','completed')),
  payment_status text not null default 'unpaid' check (payment_status in ('unpaid','paid','refunded','not_applicable')),
  joined_at timestamptz not null default now(),
  unique(ride_id,user_id)
);
create index if not exists shared_rides_v2_match_idx on public.shared_rides_v2(status,vehicle_type,origin_zone_id,destination_zone_id,created_at desc);

-- Group purchase: one host, one store, independent participant baskets and immutable price snapshots at submit.
create table if not exists public.group_purchases_v2 (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete restrict,
  host_id uuid not null references auth.users(id) on delete cascade,
  invite_code text not null unique default encode(gen_random_bytes(6),'hex'),
  title text not null,
  status text not null default 'open' check (status in ('open','locked','submitted','accepted','completed','cancelled','expired')),
  delivery_zone_id uuid references public.delivery_zones_v2(id) on delete restrict,
  delivery_fee_total numeric(10,2) not null default 0 check (delivery_fee_total >= 0),
  closes_at timestamptz,
  submitted_order_id uuid references public.orders(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table if not exists public.group_purchase_members_v2 (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.group_purchases_v2(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  status text not null default 'joined' check (status in ('joined','confirmed','cancelled')),
  products_subtotal numeric(10,2) not null default 0 check (products_subtotal >= 0),
  delivery_share numeric(10,2) not null default 0 check (delivery_share >= 0),
  payment_status text not null default 'unpaid' check (payment_status in ('unpaid','paid','refunded')),
  created_at timestamptz not null default now(),
  unique(group_id,user_id)
);
create table if not exists public.group_purchase_items_v2 (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.group_purchases_v2(id) on delete cascade,
  member_id uuid not null references public.group_purchase_members_v2(id) on delete cascade,
  product_id uuid references public.products(id) on delete set null,
  product_name_snapshot text not null,
  unit_snapshot text not null default 'قطعة',
  unit_price_snapshot numeric(10,2) not null check (unit_price_snapshot >= 0),
  quantity numeric(10,3) not null check (quantity > 0),
  line_total numeric(10,2) generated always as (round(unit_price_snapshot * quantity,2)) stored,
  created_at timestamptz not null default now()
);
create index if not exists group_purchase_items_v2_group_idx on public.group_purchase_items_v2(group_id,member_id);

-- Wholesale offers and reservations (separate from group basket purchases).
create table if not exists public.wholesale_offers_v2 (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  product_id uuid references public.products(id) on delete set null,
  title text not null,
  unit_name text not null,
  target_quantity numeric(12,3) not null check (target_quantity > 0),
  reserved_quantity numeric(12,3) not null default 0 check (reserved_quantity >= 0),
  unit_price numeric(10,2) not null check (unit_price >= 0),
  minimum_quantity_per_buyer numeric(12,3) not null default 1 check (minimum_quantity_per_buyer > 0),
  status text not null default 'open' check (status in ('open','target_reached','expired','cancelled','fulfilled')),
  ends_at timestamptz not null,
  created_at timestamptz not null default now(),
  check (reserved_quantity <= target_quantity)
);
create table if not exists public.wholesale_reservations_v2 (
  id uuid primary key default gen_random_uuid(),
  offer_id uuid not null references public.wholesale_offers_v2(id) on delete cascade,
  buyer_id uuid not null references auth.users(id) on delete cascade,
  quantity numeric(12,3) not null check (quantity > 0),
  unit_price_snapshot numeric(10,2) not null check (unit_price_snapshot >= 0),
  status text not null default 'reserved' check (status in ('reserved','confirmed','cancelled','refunded')),
  created_at timestamptz not null default now(),
  unique(offer_id,buyer_id)
);

-- Local community with moderation tools.
create table if not exists public.community_posts_v2 (
  id uuid primary key default gen_random_uuid(),
  author_id uuid not null references auth.users(id) on delete cascade,
  post_type text not null default 'general' check (post_type in ('general','ride_group','purchase_group','offer','question')),
  body text not null check (length(body) between 1 and 3000),
  linked_ride_id uuid references public.shared_rides_v2(id) on delete set null,
  linked_purchase_id uuid references public.group_purchases_v2(id) on delete set null,
  status text not null default 'published' check (status in ('published','hidden','removed')),
  created_at timestamptz not null default now()
);
create table if not exists public.community_comments_v2 (
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references public.community_posts_v2(id) on delete cascade,
  author_id uuid not null references auth.users(id) on delete cascade,
  body text not null check (length(body) between 1 and 1500),
  status text not null default 'published' check (status in ('published','hidden','removed')),
  created_at timestamptz not null default now()
);
create table if not exists public.community_reports_v2 (
  id uuid primary key default gen_random_uuid(),
  reporter_id uuid not null references auth.users(id) on delete cascade,
  post_id uuid references public.community_posts_v2(id) on delete cascade,
  comment_id uuid references public.community_comments_v2(id) on delete cascade,
  reason text not null,
  status text not null default 'open' check (status in ('open','reviewing','resolved','dismissed')),
  reviewed_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  check (num_nonnulls(post_id,comment_id)=1)
);

-- Ledger and audit trail; financial rows are written by trusted server functions only.
create table if not exists public.financial_ledger_v2 (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references auth.users(id) on delete set null,
  order_id uuid references public.orders(id) on delete set null,
  ride_id uuid references public.shared_rides_v2(id) on delete set null,
  entry_type text not null check (entry_type in ('product_subtotal','platform_commission','delivery_fee','ride_fare','refund','manual_adjustment')),
  amount numeric(12,2) not null,
  currency_code text not null default 'EGP',
  status text not null default 'pending' check (status in ('pending','settled','refunded','void')),
  payment_method text not null default 'cash' check (payment_method in ('cash','vodafone_cash','etisalat_cash','instapay')),
  reference_note text,
  created_at timestamptz not null default now()
);
create table if not exists public.platform_audit_log_v2 (
  id bigint generated always as identity primary key,
  actor_id uuid references auth.users(id) on delete set null,
  action text not null,
  entity_type text not null,
  entity_id text,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

-- SECURITY DEFINER membership helpers avoid recursive RLS joins between parent/child tables.
create or replace function public.v2_is_ride_participant(p_ride_id uuid) returns boolean
language sql stable security definer set search_path=public as $$
 select exists(select 1 from public.shared_ride_participants_v2 p where p.ride_id=p_ride_id and p.user_id=auth.uid());
$$;
create or replace function public.v2_is_ride_creator(p_ride_id uuid) returns boolean
language sql stable security definer set search_path=public as $$
 select exists(select 1 from public.shared_rides_v2 r where r.id=p_ride_id and r.creator_id=auth.uid());
$$;
create or replace function public.v2_is_group_member(p_group_id uuid) returns boolean
language sql stable security definer set search_path=public as $$
 select exists(select 1 from public.group_purchase_members_v2 m where m.group_id=p_group_id and m.user_id=auth.uid());
$$;
create or replace function public.v2_is_group_host(p_group_id uuid) returns boolean
language sql stable security definer set search_path=public as $$
 select exists(select 1 from public.group_purchases_v2 g where g.id=p_group_id and g.host_id=auth.uid());
$$;
create or replace function public.v2_owns_store(p_store_id uuid) returns boolean
language sql stable security definer set search_path=public as $$
 select exists(select 1 from public.stores s where s.id=p_store_id and s.owner_id=auth.uid());
$$;
revoke all on function public.v2_is_ride_participant(uuid), public.v2_is_ride_creator(uuid), public.v2_is_group_member(uuid), public.v2_is_group_host(uuid), public.v2_owns_store(uuid) from public;
grant execute on function public.v2_is_ride_participant(uuid), public.v2_is_ride_creator(uuid), public.v2_is_group_member(uuid), public.v2_is_group_host(uuid), public.v2_owns_store(uuid) to authenticated;

-- Enable RLS on all V2 tables.
alter table public.platform_settings_v2 enable row level security;
alter table public.delivery_zones_v2 enable row level security;
alter table public.zone_fares_v2 enable row level security;
alter table public.courier_service_requests_v2 enable row level security;
alter table public.identity_verifications_v2 enable row level security;
alter table public.shared_rides_v2 enable row level security;
alter table public.shared_ride_participants_v2 enable row level security;
alter table public.group_purchases_v2 enable row level security;
alter table public.group_purchase_members_v2 enable row level security;
alter table public.group_purchase_items_v2 enable row level security;
alter table public.wholesale_offers_v2 enable row level security;
alter table public.wholesale_reservations_v2 enable row level security;
alter table public.community_posts_v2 enable row level security;
alter table public.community_comments_v2 enable row level security;
alter table public.community_reports_v2 enable row level security;
alter table public.financial_ledger_v2 enable row level security;
alter table public.platform_audit_log_v2 enable row level security;

-- Public catalog-like reads.
drop policy if exists "v2 zones read" on public.delivery_zones_v2;
create policy "v2 zones read" on public.delivery_zones_v2 for select to anon,authenticated using (is_active or public.is_platform_admin());
drop policy if exists "v2 fares read" on public.zone_fares_v2;
create policy "v2 fares read" on public.zone_fares_v2 for select to anon,authenticated using (is_active or public.is_platform_admin());
drop policy if exists "v2 settings read" on public.platform_settings_v2;
create policy "v2 settings read" on public.platform_settings_v2 for select to anon,authenticated using (true);
drop policy if exists "v2 admin settings" on public.platform_settings_v2;
create policy "v2 admin settings" on public.platform_settings_v2 for all to authenticated using (public.is_platform_admin()) with check (public.is_platform_admin());
drop policy if exists "v2 admin zones" on public.delivery_zones_v2;
create policy "v2 admin zones" on public.delivery_zones_v2 for all to authenticated using (public.is_platform_admin()) with check (public.is_platform_admin());
drop policy if exists "v2 admin fares" on public.zone_fares_v2;
create policy "v2 admin fares" on public.zone_fares_v2 for all to authenticated using (public.is_platform_admin()) with check (public.is_platform_admin());

-- Service requests: owner can submit/read own; only admins can review.
drop policy if exists "v2 courier service own read" on public.courier_service_requests_v2;
create policy "v2 courier service own read" on public.courier_service_requests_v2 for select to authenticated using (courier_id=auth.uid() or public.is_platform_admin());
drop policy if exists "v2 courier service own insert" on public.courier_service_requests_v2;
create policy "v2 courier service own insert" on public.courier_service_requests_v2 for insert to authenticated with check (courier_id=auth.uid() and status='pending' and reviewed_by is null and reviewed_at is null);
drop policy if exists "v2 courier service admin update" on public.courier_service_requests_v2;
create policy "v2 courier service admin update" on public.courier_service_requests_v2 for update to authenticated using (public.is_platform_admin()) with check (public.is_platform_admin());

-- Identity records are private to the subject and admins. File bucket policies must also be private.
drop policy if exists "v2 identity own read" on public.identity_verifications_v2;
create policy "v2 identity own read" on public.identity_verifications_v2 for select to authenticated using (user_id=auth.uid() or public.is_platform_admin());
drop policy if exists "v2 identity own insert" on public.identity_verifications_v2;
create policy "v2 identity own insert" on public.identity_verifications_v2 for insert to authenticated with check (user_id=auth.uid() and status='pending' and verified_badge=false and reviewed_by is null);
drop policy if exists "v2 identity admin update" on public.identity_verifications_v2;
create policy "v2 identity admin update" on public.identity_verifications_v2 for update to authenticated using (public.is_platform_admin()) with check (public.is_platform_admin());

-- Shared ride visibility: participant/creator/admin. Matching list should use a safe RPC that omits exact coordinates.
drop policy if exists "v2 shared ride participant read" on public.shared_rides_v2;
create policy "v2 shared ride participant read" on public.shared_rides_v2 for select to authenticated using (
 creator_id=auth.uid() or courier_id=auth.uid() or public.is_platform_admin() or
 public.v2_is_ride_participant(id)
);
drop policy if exists "v2 shared ride create" on public.shared_rides_v2;
create policy "v2 shared ride create" on public.shared_rides_v2 for insert to authenticated with check (creator_id=auth.uid() and status='forming' and courier_id is null);
drop policy if exists "v2 shared ride owner update" on public.shared_rides_v2;
create policy "v2 shared ride owner update" on public.shared_rides_v2 for update to authenticated using (creator_id=auth.uid() or public.is_platform_admin()) with check (creator_id=auth.uid() or public.is_platform_admin());
drop policy if exists "v2 shared participant read" on public.shared_ride_participants_v2;
create policy "v2 shared participant read" on public.shared_ride_participants_v2 for select to authenticated using (user_id=auth.uid() or public.is_platform_admin() or public.v2_is_ride_creator(ride_id));
drop policy if exists "v2 shared participant join" on public.shared_ride_participants_v2;
create policy "v2 shared participant join" on public.shared_ride_participants_v2 for insert to authenticated with check (user_id=auth.uid() and status in ('invited','joined') and payment_status='unpaid');
drop policy if exists "v2 shared participant update" on public.shared_ride_participants_v2;
create policy "v2 shared participant update" on public.shared_ride_participants_v2 for update to authenticated using (user_id=auth.uid() or public.is_platform_admin()) with check (user_id=auth.uid() or public.is_platform_admin());

-- Group purchase: members can read group and their own basket; host manages group lifecycle.
drop policy if exists "v2 group read" on public.group_purchases_v2;
create policy "v2 group read" on public.group_purchases_v2 for select to authenticated using (host_id=auth.uid() or public.is_platform_admin() or public.v2_is_group_member(id));
drop policy if exists "v2 group create" on public.group_purchases_v2;
create policy "v2 group create" on public.group_purchases_v2 for insert to authenticated with check (host_id=auth.uid() and status='open');
drop policy if exists "v2 group host update" on public.group_purchases_v2;
create policy "v2 group host update" on public.group_purchases_v2 for update to authenticated using (host_id=auth.uid() or public.is_platform_admin()) with check (host_id=auth.uid() or public.is_platform_admin());
drop policy if exists "v2 group members read" on public.group_purchase_members_v2;
create policy "v2 group members read" on public.group_purchase_members_v2 for select to authenticated using (user_id=auth.uid() or public.is_platform_admin() or public.v2_is_group_host(group_id));
drop policy if exists "v2 group member join" on public.group_purchase_members_v2;
create policy "v2 group member join" on public.group_purchase_members_v2 for insert to authenticated with check (user_id=auth.uid() and status='joined' and payment_status='unpaid');
drop policy if exists "v2 group member update" on public.group_purchase_members_v2;
create policy "v2 group member update" on public.group_purchase_members_v2 for update to authenticated using (user_id=auth.uid() or public.is_platform_admin()) with check (user_id=auth.uid() or public.is_platform_admin());
drop policy if exists "v2 group items read" on public.group_purchase_items_v2;
create policy "v2 group items read" on public.group_purchase_items_v2 for select to authenticated using (exists(select 1 from public.group_purchase_members_v2 m where m.id=member_id and m.user_id=auth.uid()) or public.is_platform_admin() or public.v2_is_group_host(group_id));
drop policy if exists "v2 group items insert own" on public.group_purchase_items_v2;
create policy "v2 group items insert own" on public.group_purchase_items_v2 for insert to authenticated with check (exists(select 1 from public.group_purchase_members_v2 m join public.group_purchases_v2 g on g.id=m.group_id where m.id=member_id and m.user_id=auth.uid() and m.status='joined' and g.status='open' and g.id=group_id));
drop policy if exists "v2 group items update own" on public.group_purchase_items_v2;
create policy "v2 group items update own" on public.group_purchase_items_v2 for update to authenticated using (exists(select 1 from public.group_purchase_members_v2 m join public.group_purchases_v2 g on g.id=m.group_id where m.id=member_id and m.user_id=auth.uid() and m.status='joined' and g.status='open')) with check (exists(select 1 from public.group_purchase_members_v2 m join public.group_purchases_v2 g on g.id=m.group_id where m.id=member_id and m.user_id=auth.uid() and m.status='joined' and g.status='open'));
drop policy if exists "v2 group items delete own" on public.group_purchase_items_v2;
create policy "v2 group items delete own" on public.group_purchase_items_v2 for delete to authenticated using (exists(select 1 from public.group_purchase_members_v2 m join public.group_purchases_v2 g on g.id=m.group_id where m.id=member_id and m.user_id=auth.uid() and m.status='joined' and g.status='open'));

-- Wholesale offers are public to authenticated users; buyers can manage only their reservations.
drop policy if exists "v2 wholesale offers read" on public.wholesale_offers_v2;
create policy "v2 wholesale offers read" on public.wholesale_offers_v2 for select to authenticated using (status='open' or public.is_platform_admin() or public.v2_owns_store(store_id));
drop policy if exists "v2 wholesale offer owner manage" on public.wholesale_offers_v2;
create policy "v2 wholesale offer owner manage" on public.wholesale_offers_v2 for all to authenticated using (public.is_platform_admin() or public.v2_owns_store(store_id) and exists(select 1 from public.stores s where s.id=store_id and s.status='approved')) with check (public.is_platform_admin() or public.v2_owns_store(store_id) and exists(select 1 from public.stores s where s.id=store_id and s.status='approved'));
drop policy if exists "v2 wholesale reservation read" on public.wholesale_reservations_v2;
create policy "v2 wholesale reservation read" on public.wholesale_reservations_v2 for select to authenticated using (buyer_id=auth.uid() or public.is_platform_admin() or exists(select 1 from public.wholesale_offers_v2 o join public.stores s on s.id=o.store_id where o.id=offer_id and s.owner_id=auth.uid()));
drop policy if exists "v2 wholesale reservation create" on public.wholesale_reservations_v2;
create policy "v2 wholesale reservation create" on public.wholesale_reservations_v2 for insert to authenticated with check (buyer_id=auth.uid() and status='reserved');
drop policy if exists "v2 wholesale reservation cancel" on public.wholesale_reservations_v2;
create policy "v2 wholesale reservation cancel" on public.wholesale_reservations_v2 for update to authenticated using (buyer_id=auth.uid() or public.is_platform_admin()) with check (buyer_id=auth.uid() or public.is_platform_admin());

-- Community posts and comments; reporting is private to reporter/admin.
drop policy if exists "v2 community posts read" on public.community_posts_v2;
create policy "v2 community posts read" on public.community_posts_v2 for select to authenticated using (status='published' or author_id=auth.uid() or public.is_platform_admin());
drop policy if exists "v2 community posts create" on public.community_posts_v2;
create policy "v2 community posts create" on public.community_posts_v2 for insert to authenticated with check (author_id=auth.uid() and status='published');
drop policy if exists "v2 community posts edit" on public.community_posts_v2;
create policy "v2 community posts edit" on public.community_posts_v2 for update to authenticated using (author_id=auth.uid() or public.is_platform_admin()) with check (author_id=auth.uid() or public.is_platform_admin());
drop policy if exists "v2 community comments read" on public.community_comments_v2;
create policy "v2 community comments read" on public.community_comments_v2 for select to authenticated using (status='published' or author_id=auth.uid() or public.is_platform_admin());
drop policy if exists "v2 community comments create" on public.community_comments_v2;
create policy "v2 community comments create" on public.community_comments_v2 for insert to authenticated with check (author_id=auth.uid() and status='published');
drop policy if exists "v2 community comments edit" on public.community_comments_v2;
create policy "v2 community comments edit" on public.community_comments_v2 for update to authenticated using (author_id=auth.uid() or public.is_platform_admin()) with check (author_id=auth.uid() or public.is_platform_admin());
drop policy if exists "v2 community reports own read" on public.community_reports_v2;
create policy "v2 community reports own read" on public.community_reports_v2 for select to authenticated using (reporter_id=auth.uid() or public.is_platform_admin());
drop policy if exists "v2 community reports create" on public.community_reports_v2;
create policy "v2 community reports create" on public.community_reports_v2 for insert to authenticated with check (reporter_id=auth.uid() and status='open' and reviewed_by is null);
drop policy if exists "v2 community reports admin" on public.community_reports_v2;
create policy "v2 community reports admin" on public.community_reports_v2 for update to authenticated using (public.is_platform_admin()) with check (public.is_platform_admin());

-- Financial and audit data are not client-writable.
drop policy if exists "v2 ledger user read" on public.financial_ledger_v2;
create policy "v2 ledger user read" on public.financial_ledger_v2 for select to authenticated using (user_id=auth.uid() or public.is_platform_admin());
drop policy if exists "v2 audit admin read" on public.platform_audit_log_v2;
create policy "v2 audit admin read" on public.platform_audit_log_v2 for select to authenticated using (public.is_platform_admin());

-- Private storage bucket for identity documents. No public read policy is created.
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values ('identity-private','identity-private',false,5242880,array['image/jpeg','image/png','image/webp','application/pdf'])
on conflict (id) do update set public=false,file_size_limit=5242880,allowed_mime_types=excluded.allowed_mime_types;
drop policy if exists "v2 identity upload own folder" on storage.objects;
create policy "v2 identity upload own folder" on storage.objects for insert to authenticated
with check (bucket_id='identity-private' and (storage.foldername(name))[1]=auth.uid()::text);
drop policy if exists "v2 identity read own or admin" on storage.objects;
create policy "v2 identity read own or admin" on storage.objects for select to authenticated
using (bucket_id='identity-private' and ((storage.foldername(name))[1]=auth.uid()::text or public.is_platform_admin()));
drop policy if exists "v2 identity delete own pending" on storage.objects;
create policy "v2 identity delete own pending" on storage.objects for delete to authenticated
using (bucket_id='identity-private' and (storage.foldername(name))[1]=auth.uid()::text);

-- NOTE: fare quoting, group seat allocation, wholesale inventory reservation,
-- immutable checkout snapshots, and ledger writes MUST be exposed through
-- SECURITY DEFINER RPCs/Edge Functions with row locks. Do not implement them
-- as direct browser-side multi-step writes.


-- Fixed-fare individual ride requests. Fare is snapshotted at request creation.
create table if not exists public.ride_requests_v2 (
  id uuid primary key default gen_random_uuid(),
  customer_id uuid not null references auth.users(id) on delete restrict,
  vehicle_type text not null check (vehicle_type in ('tuk_tuk','motorcycle')),
  origin_zone_id uuid not null references public.delivery_zones_v2(id) on delete restrict,
  destination_zone_id uuid not null references public.delivery_zones_v2(id) on delete restrict,
  origin_zone_name text not null,
  destination_zone_name text not null,
  fare_id uuid not null references public.zone_fares_v2(id) on delete restrict,
  fixed_fare numeric(10,2) not null check (fixed_fare >= 0),
  status text not null default 'new' check (status in ('new','accepted','on_the_way','completed','cancelled')),
  courier_id uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  check (origin_zone_id <> destination_zone_id)
);
create index if not exists ride_requests_v2_customer_idx on public.ride_requests_v2(customer_id,created_at desc);
create index if not exists ride_requests_v2_courier_idx on public.ride_requests_v2(courier_id,created_at desc);
alter table public.ride_requests_v2 enable row level security;
drop policy if exists "v2 ride request read" on public.ride_requests_v2;
create policy "v2 ride request read" on public.ride_requests_v2 for select to authenticated using (customer_id=auth.uid() or courier_id=auth.uid() or public.is_platform_admin());
drop policy if exists "v2 ride request create" on public.ride_requests_v2;
create policy "v2 ride request create" on public.ride_requests_v2 for insert to authenticated with check (customer_id=auth.uid() and status='new' and courier_id is null and exists (select 1 from public.zone_fares_v2 f where f.id=ride_requests_v2.fare_id and f.service_type=ride_requests_v2.vehicle_type and f.origin_zone_id=ride_requests_v2.origin_zone_id and f.destination_zone_id=ride_requests_v2.destination_zone_id and f.is_active and f.fixed_fare=ride_requests_v2.fixed_fare));
drop policy if exists "v2 ride request admin update" on public.ride_requests_v2;
create policy "v2 ride request admin update" on public.ride_requests_v2 for update to authenticated using (public.is_platform_admin()) with check (public.is_platform_admin());
