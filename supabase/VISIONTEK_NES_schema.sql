-- VISIONTEK NES Live Portal — Supabase PostgreSQL schema
-- Apply in Supabase SQL Editor on a NEW project. Review with IT before production.
-- Inventory policy: confirmed sales orders reserve stock (reduce AVAILABLE stock).
-- Physical ON-HAND stock decreases only when dispatch is recorded.
-- This avoids treating an unshipped order as physically dispatched stock.

create extension if not exists pgcrypto;

do $$ begin
  create type public.app_role as enum ('admin','employee','management');
exception when duplicate_object then null; end $$;
do $$ begin
  create type public.product_category as enum ('on_grid','hybrid','micro_inverter','battery');
exception when duplicate_object then null; end $$;
do $$ begin
  create type public.approval_status as enum ('not_required','pending','approved','rejected');
exception when duplicate_object then null; end $$;
do $$ begin
  create type public.sales_order_status as enum ('draft','pending_approval','confirmed','partially_dispatched','completed','rejected','cancelled');
exception when duplicate_object then null; end $$;
do $$ begin
  create type public.po_status as enum ('draft','submitted','partially_received','received','cancelled');
exception when duplicate_object then null; end $$;
do $$ begin
  create type public.shipment_status as enum ('planned','dispatched','in_transit','partially_received','received','delayed','cancelled');
exception when duplicate_object then null; end $$;

-- USER PROFILES: create auth users in Supabase Auth, then add/update their profile.
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null,
  email text not null unique,
  role public.app_role not null default 'employee',
  department text,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create or replace function public.current_app_role()
returns public.app_role language sql stable security definer
set search_path = public
as $$ select role from public.profiles where id = auth.uid() and active = true $$;

create or replace function public.is_admin()
returns boolean language sql stable security definer
set search_path = public
as $$ select coalesce(public.current_app_role() = 'admin', false) $$;

create table if not exists public.products (
  id uuid primary key default gen_random_uuid(),
  category public.product_category not null unique,
  display_name text not null,
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.product_variants (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products(id),
  sku text unique,
  model_name text not null,
  unit text not null default 'units',
  active boolean not null default true,
  attributes jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  unique(product_id, model_name)
);

create table if not exists public.locations (
  id uuid primary key default gen_random_uuid(),
  location_code text not null unique,
  location_name text not null,
  address text,
  active boolean not null default true,
  created_at timestamptz not null default now()
);

-- Configurable selective approvals. A rule can require approval for a type,
-- or only when amount/quantity crosses a threshold.
create table if not exists public.approval_rules (
  id uuid primary key default gen_random_uuid(),
  transaction_type text not null check (transaction_type in ('sales_order','purchase_order','stock_adjustment','stock_transfer','shipment')),
  require_approval boolean not null default false,
  amount_threshold numeric(14,2),
  quantity_threshold numeric(14,3),
  active boolean not null default true,
  updated_by uuid references public.profiles(id),
  updated_at timestamptz not null default now()
);

create table if not exists public.sales_orders (
  id uuid primary key default gen_random_uuid(),
  order_number text not null unique,
  order_date date not null default current_date,
  customer_name text not null,
  customer_reference text,
  source_location_id uuid not null references public.locations(id),
  status public.sales_order_status not null default 'draft',
  approval_status public.approval_status not null default 'not_required',
  total_value numeric(14,2) not null default 0 check (total_value >= 0),
  notes text,
  created_by uuid not null references public.profiles(id),
  approved_by uuid references public.profiles(id),
  approved_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.sales_order_items (
  id uuid primary key default gen_random_uuid(),
  sales_order_id uuid not null references public.sales_orders(id) on delete cascade,
  product_variant_id uuid not null references public.product_variants(id),
  quantity numeric(14,3) not null check (quantity > 0),
  unit_price numeric(14,2) not null default 0 check (unit_price >= 0),
  line_value numeric(14,2) generated always as (quantity * unit_price) stored
);

create table if not exists public.purchase_orders (
  id uuid primary key default gen_random_uuid(),
  po_number text not null unique,
  supplier_name text not null,
  po_date date not null default current_date,
  expected_delivery_date date,
  destination_location_id uuid not null references public.locations(id),
  status public.po_status not null default 'draft',
  approval_status public.approval_status not null default 'not_required',
  total_value numeric(14,2) not null default 0 check (total_value >= 0),
  notes text,
  created_by uuid not null references public.profiles(id),
  approved_by uuid references public.profiles(id),
  approved_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.purchase_order_items (
  id uuid primary key default gen_random_uuid(),
  purchase_order_id uuid not null references public.purchase_orders(id) on delete cascade,
  product_variant_id uuid not null references public.product_variants(id),
  ordered_qty numeric(14,3) not null check (ordered_qty > 0),
  received_qty numeric(14,3) not null default 0 check (received_qty >= 0),
  unit_cost numeric(14,2) not null default 0 check (unit_cost >= 0),
  check (received_qty <= ordered_qty)
);

create table if not exists public.shipments (
  id uuid primary key default gen_random_uuid(),
  shipment_number text not null unique,
  purchase_order_id uuid references public.purchase_orders(id),
  sales_order_id uuid references public.sales_orders(id),
  origin_location_id uuid references public.locations(id),
  destination_location_id uuid references public.locations(id),
  dispatch_date date,
  expected_arrival_date date,
  actual_arrival_date date,
  status public.shipment_status not null default 'planned',
  carrier text,
  tracking_reference text,
  notes text,
  created_by uuid not null references public.profiles(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (purchase_order_id is not null or sales_order_id is not null)
);

create table if not exists public.shipment_items (
  id uuid primary key default gen_random_uuid(),
  shipment_id uuid not null references public.shipments(id) on delete cascade,
  product_variant_id uuid not null references public.product_variants(id),
  shipped_qty numeric(14,3) not null check (shipped_qty > 0),
  received_qty numeric(14,3) not null default 0 check (received_qty >= 0),
  check (received_qty <= shipped_qty)
);

-- One immutable movement ledger is the source of truth for inventory.
-- on_hand_delta affects physical stock; reserved_delta affects allocated stock.
create table if not exists public.stock_movements (
  id uuid primary key default gen_random_uuid(),
  movement_date timestamptz not null default now(),
  location_id uuid not null references public.locations(id),
  product_variant_id uuid not null references public.product_variants(id),
  movement_type text not null check (movement_type in (
    'opening_balance','goods_receipt','sales_reservation','reservation_release',
    'sales_dispatch','customer_return','stock_adjustment','transfer_in','transfer_out'
  )),
  on_hand_delta numeric(14,3) not null default 0,
  reserved_delta numeric(14,3) not null default 0,
  reference_type text,
  reference_id uuid,
  reference_number text,
  remarks text,
  created_by uuid not null references public.profiles(id),
  created_at timestamptz not null default now(),
  check (on_hand_delta <> 0 or reserved_delta <> 0)
);

create table if not exists public.sales_plans (
  id uuid primary key default gen_random_uuid(),
  period_start date not null,
  period_end date not null,
  product_variant_id uuid not null references public.product_variants(id),
  location_id uuid references public.locations(id),
  planned_qty numeric(14,3) not null default 0,
  planned_value numeric(14,2) not null default 0,
  week_number smallint,
  notes text,
  created_by uuid not null references public.profiles(id),
  created_at timestamptz not null default now(),
  check (period_end >= period_start)
);

create table if not exists public.forecasts (
  id uuid primary key default gen_random_uuid(),
  forecast_month date not null,
  product_variant_id uuid not null references public.product_variants(id),
  location_id uuid references public.locations(id),
  forecast_qty numeric(14,3) not null default 0,
  forecast_value numeric(14,2) not null default 0,
  forecast_type text not null default 'sales',
  notes text,
  created_by uuid not null references public.profiles(id),
  created_at timestamptz not null default now()
);

create table if not exists public.approval_requests (
  id uuid primary key default gen_random_uuid(),
  transaction_type text not null check (transaction_type in ('sales_order','purchase_order','stock_adjustment','stock_transfer','shipment')),
  transaction_id uuid not null,
  requested_by uuid not null references public.profiles(id),
  status public.approval_status not null default 'pending',
  reason text,
  reviewed_by uuid references public.profiles(id),
  reviewed_at timestamptz,
  review_comment text,
  created_at timestamptz not null default now()
);

create table if not exists public.activity_logs (
  id bigint generated always as identity primary key,
  actor_id uuid references public.profiles(id),
  action text not null,
  table_name text not null,
  record_id uuid,
  old_data jsonb,
  new_data jsonb,
  created_at timestamptz not null default now()
);

create index if not exists idx_stock_movements_variant_location on public.stock_movements(product_variant_id, location_id, movement_date);
create index if not exists idx_sales_orders_date_status on public.sales_orders(order_date, status);
create index if not exists idx_purchase_orders_status on public.purchase_orders(status);
create index if not exists idx_shipments_status_eta on public.shipments(status, expected_arrival_date);
create index if not exists idx_approval_requests_status on public.approval_requests(status, created_at);

-- Inventory balances are derived from the movement ledger; never hand-edit balances.
create or replace view public.inventory_balances
with (security_invoker = true) as
select
  sm.location_id,
  l.location_name,
  sm.product_variant_id,
  pv.model_name,
  p.category,
  coalesce(sum(sm.on_hand_delta),0) as on_hand_qty,
  coalesce(sum(sm.reserved_delta),0) as reserved_qty,
  coalesce(sum(sm.on_hand_delta),0) - coalesce(sum(sm.reserved_delta),0) as available_qty
from public.stock_movements sm
join public.locations l on l.id = sm.location_id
join public.product_variants pv on pv.id = sm.product_variant_id
join public.products p on p.id = pv.product_id
group by sm.location_id,l.location_name,sm.product_variant_id,pv.model_name,p.category;

-- A sale order consumes AVAILABLE stock at confirmation; dispatch consumes ON-HAND stock.
-- These RPCs use row locks and are transaction-safe. Only approved/auto-approved orders reserve.
create or replace function public.reserve_sales_order(p_order_id uuid)
returns void language plpgsql security definer set search_path = public
as $$
declare
  o public.sales_orders%rowtype;
  li record;
  bal numeric(14,3);
begin
  if auth.uid() is null or public.current_app_role() not in ('admin','employee','management') then
    raise exception 'Authentication required';
  end if;
  select * into o from public.sales_orders where id=p_order_id for update;
  if not found then raise exception 'Sales order not found'; end if;
  if public.current_app_role() = 'employee' and o.created_by <> auth.uid() then
    raise exception 'Employees may reserve only their own sales orders';
  end if;
  if o.status not in ('confirmed','partially_dispatched') then raise exception 'Order must be confirmed before reservation'; end if;
  if exists(select 1 from public.stock_movements where reference_type='sales_order_reservation' and reference_id=p_order_id) then
    raise exception 'Order has already been reserved';
  end if;
  for li in select * from public.sales_order_items where sales_order_id=p_order_id loop
    select coalesce(sum(on_hand_delta-reserved_delta),0) into bal
    from public.stock_movements
    where location_id=o.source_location_id and product_variant_id=li.product_variant_id;
    if bal < li.quantity then
      raise exception 'Insufficient available stock for variant %: available %, requested %',li.product_variant_id,bal,li.quantity;
    end if;
    insert into public.stock_movements(location_id,product_variant_id,movement_type,reserved_delta,reference_type,reference_id,reference_number,remarks,created_by)
    values(o.source_location_id,li.product_variant_id,'sales_reservation',li.quantity,'sales_order_reservation',p_order_id,o.order_number,'Reserved against confirmed sales order',auth.uid());
  end loop;
end $$;

create or replace function public.submit_sales_order(p_order_id uuid)
returns public.sales_order_status language plpgsql security definer set search_path = public
as $$
declare
  o public.sales_orders%rowtype;
  need_approval boolean := false;
begin
  if auth.uid() is null or public.current_app_role() not in ('admin','employee') then
    raise exception 'Only authenticated employees or admins can submit sales orders';
  end if;
  select * into o from public.sales_orders where id=p_order_id for update;
  if not found then raise exception 'Sales order not found'; end if;
  if public.current_app_role() = 'employee' and o.created_by <> auth.uid() then
    raise exception 'Employees may submit only their own sales orders';
  end if;
  if o.status <> 'draft' then raise exception 'Only draft orders can be submitted'; end if;
  select coalesce(bool_or(require_approval and active and
      (amount_threshold is null or o.total_value >= amount_threshold)),false)
    into need_approval
  from public.approval_rules where transaction_type='sales_order';
  if need_approval then
    update public.sales_orders set status='pending_approval',approval_status='pending',updated_at=now() where id=p_order_id;
    insert into public.approval_requests(transaction_type,transaction_id,requested_by,reason)
    values('sales_order',p_order_id,auth.uid(),'Sales order submitted for selective approval');
  else
    update public.sales_orders set status='confirmed',approval_status='not_required',updated_at=now() where id=p_order_id;
    perform public.reserve_sales_order(p_order_id);
  end if;
  return (select status from public.sales_orders where id=p_order_id);
end $$;

create or replace function public.review_sales_order(p_order_id uuid,p_approve boolean,p_comment text default null)
returns public.sales_order_status language plpgsql security definer set search_path = public
as $$
declare o public.sales_orders%rowtype;
begin
  if public.current_app_role() not in ('admin','management') then raise exception 'Only admin or management can approve'; end if;
  select * into o from public.sales_orders where id=p_order_id for update;
  if not found or o.status <> 'pending_approval' then raise exception 'Pending sales order not found'; end if;
  update public.approval_requests set status=case when p_approve then 'approved'::public.approval_status else 'rejected'::public.approval_status end,
    reviewed_by=auth.uid(),reviewed_at=now(),review_comment=p_comment
  where transaction_type='sales_order' and transaction_id=p_order_id and status='pending';
  if p_approve then
    update public.sales_orders set status='confirmed',approval_status='approved',approved_by=auth.uid(),approved_at=now(),updated_at=now() where id=p_order_id;
    perform public.reserve_sales_order(p_order_id);
  else
    update public.sales_orders set status='rejected',approval_status='rejected',approved_by=auth.uid(),approved_at=now(),updated_at=now() where id=p_order_id;
  end if;
  return (select status from public.sales_orders where id=p_order_id);
end $$;

-- Dispatch a confirmed sales order: release reserved units and decrement physical stock.
create or replace function public.dispatch_sales_order(p_order_id uuid,p_variant_id uuid,p_qty numeric,p_shipment_number text default null)
returns void language plpgsql security definer set search_path = public
as $$
declare o public.sales_orders%rowtype; reserved numeric(14,3); onhand numeric(14,3);
begin
  if auth.uid() is null or public.current_app_role() not in ('admin','employee') then
    raise exception 'Only authenticated operations users can dispatch orders';
  end if;
  if p_qty <= 0 then raise exception 'Dispatch quantity must be positive'; end if;
  select * into o from public.sales_orders where id=p_order_id for update;
  if public.current_app_role() = 'employee' and o.created_by <> auth.uid() then
    raise exception 'Employees may dispatch only their own sales orders';
  end if;
  if not found or o.status not in ('confirmed','partially_dispatched') then raise exception 'Order is not dispatchable'; end if;
  select coalesce(sum(reserved_delta),0) into reserved from public.stock_movements
    where reference_type='sales_order_reservation' and reference_id=p_order_id and product_variant_id=p_variant_id;
  if reserved < p_qty then raise exception 'Dispatch exceeds reserved quantity'; end if;
  select coalesce(sum(on_hand_delta),0) into onhand from public.stock_movements
    where location_id=o.source_location_id and product_variant_id=p_variant_id;
  if onhand < p_qty then raise exception 'Dispatch exceeds physical on-hand stock'; end if;
  insert into public.stock_movements(location_id,product_variant_id,movement_type,on_hand_delta,reference_type,reference_id,reference_number,remarks,created_by)
  values(o.source_location_id,p_variant_id,'sales_dispatch',-p_qty,'sales_order_dispatch',p_order_id,p_shipment_number,'Sales order dispatch',auth.uid());
  insert into public.stock_movements(location_id,product_variant_id,movement_type,reserved_delta,reference_type,reference_id,reference_number,remarks,created_by)
  values(o.source_location_id,p_variant_id,'reservation_release',-p_qty,'sales_order_reservation_release',p_order_id,p_shipment_number,'Release reservation on dispatch',auth.uid());
end $$;

-- Updated-at helper.
create or replace function public.set_updated_at()
returns trigger language plpgsql as $$ begin new.updated_at=now(); return new; end $$;
do $$ declare t text; begin
 foreach t in array array['profiles','sales_orders','purchase_orders','shipments'] loop
  execute format('drop trigger if exists set_updated_at on public.%I',t);
  execute format('create trigger set_updated_at before update on public.%I for each row execute function public.set_updated_at()',t);
 end loop;
end $$;

-- RLS on every business table.
alter table public.profiles enable row level security;
alter table public.products enable row level security;
alter table public.product_variants enable row level security;
alter table public.locations enable row level security;
alter table public.approval_rules enable row level security;
alter table public.sales_orders enable row level security;
alter table public.sales_order_items enable row level security;
alter table public.purchase_orders enable row level security;
alter table public.purchase_order_items enable row level security;
alter table public.shipments enable row level security;
alter table public.shipment_items enable row level security;
alter table public.stock_movements enable row level security;
alter table public.sales_plans enable row level security;
alter table public.forecasts enable row level security;
alter table public.approval_requests enable row level security;
alter table public.activity_logs enable row level security;

-- Authenticated employees/management can read operational data; admin maintains master data.
create policy "profiles read self or admin" on public.profiles for select to authenticated using (id=auth.uid() or public.is_admin());
create policy "profiles admin manage" on public.profiles for all to authenticated using (public.is_admin()) with check (public.is_admin());

create policy "products read authenticated" on public.products for select to authenticated using (true);
create policy "products admin manage" on public.products for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy "variants read authenticated" on public.product_variants for select to authenticated using (true);
create policy "variants admin manage" on public.product_variants for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy "locations read authenticated" on public.locations for select to authenticated using (true);
create policy "locations admin manage" on public.locations for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy "approval rules read authorized" on public.approval_rules for select to authenticated using (public.current_app_role() in ('admin','management'));
create policy "approval rules admin manage" on public.approval_rules for all to authenticated using (public.is_admin()) with check (public.is_admin());

create policy "orders read authenticated" on public.sales_orders for select to authenticated using (true);
create policy "orders insert employee admin" on public.sales_orders for insert to authenticated with check (public.current_app_role() in ('admin','employee') and created_by=auth.uid());
create policy "orders update creator admin" on public.sales_orders for update to authenticated using (public.is_admin() or (created_by=auth.uid() and status='draft')) with check (public.is_admin() or (created_by=auth.uid() and status='draft'));
create policy "order items read" on public.sales_order_items for select to authenticated using (true);
create policy "order items insert draft owner" on public.sales_order_items for insert to authenticated with check (exists(select 1 from public.sales_orders o where o.id=sales_order_id and (public.is_admin() or (o.created_by=auth.uid() and o.status='draft'))));
create policy "order items update draft owner" on public.sales_order_items for update to authenticated using (exists(select 1 from public.sales_orders o where o.id=sales_order_id and (public.is_admin() or (o.created_by=auth.uid() and o.status='draft')))) with check (exists(select 1 from public.sales_orders o where o.id=sales_order_id and (public.is_admin() or (o.created_by=auth.uid() and o.status='draft'))));
create policy "order items delete draft owner" on public.sales_order_items for delete to authenticated using (exists(select 1 from public.sales_orders o where o.id=sales_order_id and (public.is_admin() or (o.created_by=auth.uid() and o.status='draft'))));

create policy "po read authenticated" on public.purchase_orders for select to authenticated using (true);
create policy "po insert employee admin" on public.purchase_orders for insert to authenticated with check (public.current_app_role() in ('admin','employee') and created_by=auth.uid());
create policy "po update creator draft admin" on public.purchase_orders for update to authenticated using (public.is_admin() or (created_by=auth.uid() and status='draft')) with check (public.is_admin() or (created_by=auth.uid() and status='draft'));
create policy "po items read" on public.purchase_order_items for select to authenticated using (true);
create policy "po items employee insert" on public.purchase_order_items for insert to authenticated with check (public.current_app_role() in ('admin','employee'));
create policy "po items admin update" on public.purchase_order_items for all to authenticated using (public.is_admin()) with check (public.is_admin());

create policy "shipments read authenticated" on public.shipments for select to authenticated using (true);
create policy "shipments employee insert" on public.shipments for insert to authenticated with check (public.current_app_role() in ('admin','employee') and created_by=auth.uid());
create policy "shipments employee update" on public.shipments for update to authenticated using (public.current_app_role() in ('admin','employee')) with check (public.current_app_role() in ('admin','employee'));
create policy "shipment items read" on public.shipment_items for select to authenticated using (true);
create policy "shipment items employee manage" on public.shipment_items for all to authenticated using (public.current_app_role() in ('admin','employee')) with check (public.current_app_role() in ('admin','employee'));

create policy "stock read authenticated" on public.stock_movements for select to authenticated using (true);
-- Inserts to stock ledger should be routed through vetted RPCs/controlled backend.
create policy "stock insert admin only" on public.stock_movements for insert to authenticated with check (public.is_admin() and created_by=auth.uid());

create policy "sales plans read authenticated" on public.sales_plans for select to authenticated using (true);
create policy "sales plans employee insert" on public.sales_plans for insert to authenticated with check (public.current_app_role() in ('admin','employee') and created_by=auth.uid());
create policy "sales plans admin manage" on public.sales_plans for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy "forecasts read authenticated" on public.forecasts for select to authenticated using (true);
create policy "forecasts employee insert" on public.forecasts for insert to authenticated with check (public.current_app_role() in ('admin','employee') and created_by=auth.uid());
create policy "forecasts admin manage" on public.forecasts for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy "approvals read management admin" on public.approval_requests for select to authenticated using (public.current_app_role() in ('admin','management') or requested_by=auth.uid());
create policy "approval requests insert requester" on public.approval_requests for insert to authenticated with check (requested_by=auth.uid());
create policy "approval requests update admin management" on public.approval_requests for update to authenticated using (public.current_app_role() in ('admin','management')) with check (public.current_app_role() in ('admin','management'));
create policy "activity read admin management" on public.activity_logs for select to authenticated using (public.current_app_role() in ('admin','management'));
create policy "activity insert own" on public.activity_logs for insert to authenticated with check (actor_id=auth.uid());

-- Seed product categories. Add actual model variants and locations through admin UI.
insert into public.products(category,display_name) values
 ('on_grid','On-Grid Inverter'),('hybrid','Hybrid Inverter'),
 ('micro_inverter','Micro Inverter'),('battery','Battery')
on conflict(category) do nothing;

-- Realtime: enable these tables in Supabase Dashboard > Database > Replication if desired:
-- sales_orders, stock_movements, purchase_orders, shipments, approval_requests.


-- Restrict RPC execution. Internal calls from SECURITY DEFINER functions still work.
revoke all on function public.reserve_sales_order(uuid) from public, anon;
revoke all on function public.submit_sales_order(uuid) from public, anon;
revoke all on function public.review_sales_order(uuid, boolean, text) from public, anon;
revoke all on function public.dispatch_sales_order(uuid, uuid, numeric, text) from public, anon;
grant execute on function public.submit_sales_order(uuid) to authenticated;
grant execute on function public.review_sales_order(uuid, boolean, text) to authenticated;
grant execute on function public.dispatch_sales_order(uuid, uuid, numeric, text) to authenticated;
