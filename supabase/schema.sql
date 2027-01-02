-- Database schema for the Hisaab app (already applied to the Supabase project).
-- Kept here as a record. Run in the Supabase SQL editor only on a fresh, empty project.

-- Members and roles. The first account to sign up becomes owner; later ones wait for owner approval.
create table public.members (
  user_id uuid primary key references auth.users(id) on delete cascade,
  email text,
  role text not null default 'pending' check (role in ('owner','staff','pending')),
  created_at timestamptz not null default now()
);

create or replace function public.is_member() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select role in ('owner','staff') from public.members where user_id = auth.uid()), false)
$$;

create or replace function public.is_owner() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select role = 'owner' from public.members where user_id = auth.uid()), false)
$$;

revoke execute on function public.is_member() from public, anon;
revoke execute on function public.is_owner() from public, anon;
grant execute on function public.is_member() to authenticated;
grant execute on function public.is_owner() to authenticated;

create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform pg_advisory_xact_lock(4242);
  insert into public.members (user_id, email, role)
  values (new.id, new.email,
          case when exists (select 1 from public.members where role = 'owner') then 'pending' else 'owner' end);
  return new;
end $$;

create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

revoke execute on function public.handle_new_user() from public, anon, authenticated;

alter table public.members enable row level security;
create policy members_select on public.members for select to authenticated
  using (user_id = auth.uid() or public.is_owner());
create policy members_update on public.members for update to authenticated
  using (public.is_owner() and user_id <> auth.uid())
  with check (role in ('staff','pending') and user_id <> auth.uid());

-- Last-write-wins: every row carries the client edit time `u`. An older write never overwrites a newer one.
-- `sa` is the server time of the last accepted write, used by clients to pull changes.
create or replace function public.lww() returns trigger
language plpgsql set search_path = '' as $$
begin
  if tg_op = 'UPDATE' and new.u < old.u then
    return null;
  end if;
  new.sa := clock_timestamp();
  new.by := auth.uid();
  return new;
end $$;

create table public.items (
  id text primary key, name text not null, op numeric not null default 0, off boolean not null default false,
  u bigint not null default 0, sa timestamptz not null default now(), by uuid
);
create table public.prices (
  item_id text primary key, rate numeric not null default 0, cost numeric not null default 0,
  u bigint not null default 0, sa timestamptz not null default now(), by uuid
);
create table public.settings (
  key text primary key, value jsonb,
  u bigint not null default 0, sa timestamptz not null default now(), by uuid
);
create table public.day_stock (
  day date not null, item_id text not null, pu numeric, cl numeric,
  u bigint not null default 0, sa timestamptz not null default now(), by uuid,
  primary key (day, item_id)
);
create table public.entries (
  id text primary key, day date not null, kind text not null check (kind in ('ex','cr','sp','rc')),
  name text not null, amount numeric not null default 0, deleted boolean not null default false,
  u bigint not null default 0, sa timestamptz not null default now(), by uuid
);
create table public.cash (
  day date primary key, amount numeric,
  u bigint not null default 0, sa timestamptz not null default now(), by uuid
);

do $$
declare t text;
begin
  foreach t in array array['items','prices','settings','day_stock','entries','cash'] loop
    execute format('create trigger %I_lww before insert or update on public.%I for each row execute function public.lww()', t, t);
    execute format('create index %I_sa_idx on public.%I (sa)', t, t);
    execute format('alter table public.%I enable row level security', t);
  end loop;
end $$;

-- Owner-only tables: rates/costs and settings.
create policy prices_owner_select on public.prices for select to authenticated using (public.is_owner());
create policy prices_owner_insert on public.prices for insert to authenticated with check (public.is_owner());
create policy prices_owner_update on public.prices for update to authenticated using (public.is_owner()) with check (public.is_owner());
create policy settings_owner_select on public.settings for select to authenticated using (public.is_owner());
create policy settings_owner_insert on public.settings for insert to authenticated with check (public.is_owner());
create policy settings_owner_update on public.settings for update to authenticated using (public.is_owner()) with check (public.is_owner());

-- Items: everyone on the team can read names, only owner changes them.
create policy items_member_select on public.items for select to authenticated using (public.is_member());
create policy items_owner_insert on public.items for insert to authenticated with check (public.is_owner());
create policy items_owner_update on public.items for update to authenticated using (public.is_owner()) with check (public.is_owner());

-- Daily entry tables: owner and staff can read and write. No delete policy anywhere: rows are only soft-deleted.
create policy day_stock_member_select on public.day_stock for select to authenticated using (public.is_member());
create policy day_stock_member_insert on public.day_stock for insert to authenticated with check (public.is_member());
create policy day_stock_member_update on public.day_stock for update to authenticated using (public.is_member()) with check (public.is_member());
create policy entries_member_select on public.entries for select to authenticated using (public.is_member());
create policy entries_member_insert on public.entries for insert to authenticated with check (public.is_member());
create policy entries_member_update on public.entries for update to authenticated using (public.is_member()) with check (public.is_member());
create policy cash_member_select on public.cash for select to authenticated using (public.is_member());
create policy cash_member_insert on public.cash for insert to authenticated with check (public.is_member());
create policy cash_member_update on public.cash for update to authenticated using (public.is_member()) with check (public.is_member());

revoke all on public.members, public.items, public.prices, public.settings, public.day_stock, public.entries, public.cash from anon;

-- Daily heartbeat so the free Supabase project never counts as inactive.
-- The Vercel cron (vercel.json -> api/keepalive.js) calls keepalive() once a day; it only bumps a counter and timestamp.
create table public.keepalive (
  id int primary key default 1 check (id = 1),
  last_ping timestamptz not null default now(),
  pings bigint not null default 0
);
alter table public.keepalive enable row level security;
revoke all on public.keepalive from anon, authenticated;
insert into public.keepalive (id) values (1);

create or replace function public.keepalive() returns timestamptz
language sql security definer set search_path = '' as $$
  update public.keepalive set last_ping = now(), pings = pings + 1 where id = 1 returning last_ping
$$;
revoke execute on function public.keepalive() from public;
grant execute on function public.keepalive() to anon, authenticated;
-- "Being used" from the paper register: stock used inside the shop (e.g. milk turned into dahi), not sold.
alter table public.day_stock add column us numeric;
-- Doodh (milk) book, replaces the MILK 2026 sheet. Quantities are kg (1 mann = 40 kg).
-- milk_days columns: b = bandhi, c = cow, l = taken from mandi, s = sold to mandi; m = morning, e = evening.
create table public.milk_parties (
  id text primary key, name text not null, kind text not null check (kind in ('sup','buy')), off boolean not null default false,
  u bigint not null default 0, sa timestamptz not null default now(), by uuid
);
create table public.milk_rates (
  day date primary key, mor numeric, eve numeric,
  u bigint not null default 0, sa timestamptz not null default now(), by uuid
);
create table public.milk_days (
  day date not null, party_id text not null,
  bm numeric, be numeric, cm numeric, ce numeric, lm numeric, le numeric, sm numeric, se numeric,
  u bigint not null default 0, sa timestamptz not null default now(), by uuid,
  primary key (day, party_id)
);
do $$
declare t text;
begin
  foreach t in array array['milk_parties','milk_rates','milk_days'] loop
    execute format('create trigger %I_lww before insert or update on public.%I for each row execute function public.lww()', t, t);
    execute format('create index %I_sa_idx on public.%I (sa)', t, t);
    execute format('alter table public.%I enable row level security', t);
    execute format('create policy %I_member_select on public.%I for select to authenticated using (public.is_member())', t, t);
  end loop;
  foreach t in array array['milk_rates','milk_days'] loop
    execute format('create policy %I_member_insert on public.%I for insert to authenticated with check (public.is_member())', t, t);
    execute format('create policy %I_member_update on public.%I for update to authenticated using (public.is_member()) with check (public.is_member())', t, t);
  end loop;
end $$;
-- Parties: everyone reads, only owner adds or renames.
create policy milk_parties_owner_insert on public.milk_parties for insert to authenticated with check (public.is_owner());
create policy milk_parties_owner_update on public.milk_parties for update to authenticated using (public.is_owner()) with check (public.is_owner());
revoke all on public.milk_parties, public.milk_rates, public.milk_days from anon;

-- Cashbook sections from the paper khata:
-- ex kharcha, sl salary, cr ghar/gari (TOTAL PAID 2), ud udhaar diya (TOTAL PAID 3),
-- bl bill ki raqam / owner ko (TOTAL PAID 4), sp supplier (TOTAL PAID 5), rc cash wasool.
alter table public.entries drop constraint entries_kind_check;
alter table public.entries add constraint entries_kind_check check (kind in ('ex','sl','cr','ud','bl','sp','rc'));

-- Register order for items, and an optional rate for one day (egg rate changes daily).
alter table public.items add column ord int;
alter table public.day_stock add column rt numeric;

-- Bank accounts and their transactions (cash deposits/withdrawals, cheques given/received, online). Owner only.
create table public.bank_accounts (
  id text primary key, name text not null, op numeric not null default 0, off boolean not null default false,
  u bigint not null default 0, sa timestamptz not null default now(), by uuid
);
create table public.bank_tx (
  id text primary key, day date not null, account_id text not null,
  type text not null check (type in ('jama','nikala','chq_diya','chq_mila','online_aaya','online_gaya')),
  party text, amount numeric not null default 0, chq_no text, chq_date date,
  status text not null default 'clear' check (status in ('pending','clear','bounce')),
  note text, deleted boolean not null default false,
  u bigint not null default 0, sa timestamptz not null default now(), by uuid
);
do $$
declare t text;
begin
  foreach t in array array['bank_accounts','bank_tx'] loop
    execute format('create trigger %I_lww before insert or update on public.%I for each row execute function public.lww()', t, t);
    execute format('create index %I_sa_idx on public.%I (sa)', t, t);
    execute format('alter table public.%I enable row level security', t);
    execute format('create policy %I_owner_select on public.%I for select to authenticated using (public.is_owner())', t, t);
    execute format('create policy %I_owner_insert on public.%I for insert to authenticated with check (public.is_owner())', t, t);
    execute format('create policy %I_owner_update on public.%I for update to authenticated using (public.is_owner()) with check (public.is_owner())', t, t);
  end loop;
end $$;
revoke all on public.bank_accounts, public.bank_tx from anon;
-- Home delivery (replaces the "Milk Delivery Bill" sheet).
-- New role 'delivery': the delivery man sees only customers, item names and the delivery entries.
alter table public.members drop constraint members_role_check;
alter table public.members add constraint members_role_check check (role in ('owner','staff','delivery','pending'));
drop policy members_update on public.members;
create policy members_update on public.members for update to authenticated
  using (public.is_owner() and user_id <> auth.uid())
  with check (role in ('staff','delivery','pending') and user_id <> auth.uid());
create or replace function public.is_team() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select role in ('owner','staff','delivery') from public.members where user_id = auth.uid()), false)
$$;
revoke execute on function public.is_team() from public, anon;
grant execute on function public.is_team() to authenticated;
create policy items_delivery_select on public.items for select to authenticated using (public.is_team());
-- Delivery rate per item (milk is 270 delivered, 250 at the counter). Null means the counter rate.
alter table public.prices add column drate numeric;
create table public.customers (
  id text primary key, name text not null, addr text, phone text,
  op numeric not null default 0, ord int, off boolean not null default false,
  u bigint not null default 0, sa timestamptz not null default now(), by uuid
);
-- One row per day, customer and item. item_id '_amt' is a plain amount (old sheet entries) with no item.
create table public.deliveries (
  day date not null, cust_id text not null, item_id text not null,
  qty numeric, rate numeric, amount numeric, deleted boolean not null default false,
  u bigint not null default 0, sa timestamptz not null default now(), by uuid,
  primary key (day, cust_id, item_id)
);
-- Money received from delivery customers. mode cash = into the galla, online = not through the galla.
create table public.dpay (
  id text primary key, day date not null, cust_id text not null, amount numeric not null default 0,
  mode text not null default 'cash' check (mode in ('cash','online')), note text, deleted boolean not null default false,
  u bigint not null default 0, sa timestamptz not null default now(), by uuid
);
-- The rate is fixed when the delivery is first saved, so later rate changes do not change old bills.
-- The delivery man's phone does not know rates; an update without a rate keeps the saved one.
create or replace function public.delivery_rate() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.rate is null and new.item_id <> '_amt' then
    if tg_op = 'UPDATE' and old.rate is not null then
      new.rate := old.rate;
    else
      select coalesce(p.drate, p.rate) into new.rate from public.prices p where p.item_id = new.item_id;
    end if;
  end if;
  return new;
end $$;
revoke execute on function public.delivery_rate() from public, anon, authenticated;
create trigger deliveries_rate before insert or update on public.deliveries for each row execute function public.delivery_rate();
do $$
declare t text;
begin
  foreach t in array array['customers','deliveries','dpay'] loop
    execute format('create trigger %I_lww before insert or update on public.%I for each row execute function public.lww()', t, t);
    execute format('create index %I_sa_idx on public.%I (sa)', t, t);
    execute format('alter table public.%I enable row level security', t);
  end loop;
end $$;
create policy customers_team_select on public.customers for select to authenticated using (public.is_team());
create policy customers_owner_insert on public.customers for insert to authenticated with check (public.is_owner());
create policy customers_owner_update on public.customers for update to authenticated using (public.is_owner()) with check (public.is_owner());
create policy deliveries_team_select on public.deliveries for select to authenticated using (public.is_team());
create policy deliveries_team_insert on public.deliveries for insert to authenticated with check (public.is_team());
create policy deliveries_team_update on public.deliveries for update to authenticated using (public.is_team()) with check (public.is_team());
create policy dpay_owner_select on public.dpay for select to authenticated using (public.is_owner());
create policy dpay_owner_insert on public.dpay for insert to authenticated with check (public.is_owner());
create policy dpay_owner_update on public.dpay for update to authenticated using (public.is_owner()) with check (public.is_owner());
revoke all on public.customers, public.deliveries, public.dpay from anon;

-- Doodh book step 2: per-party rates (owner only) and payments.
-- A rate row applies from from_day until the next row. ladj/sadj = how much below the mandi rate milk taken from /
-- sold to the mandi is counted (commission). Opening baqaya per party lives in settings as key 'mob:<party_id>' = {v, d}.
create table public.milk_party_rates (
  party_id text not null, from_day date not null, br numeric, cr numeric, ladj numeric, sadj numeric,
  u bigint not null default 0, sa timestamptz not null default now(), by uuid,
  primary key (party_id, from_day)
);
create table public.milk_pay (
  id text primary key, day date not null, party_id text not null, amount numeric not null default 0, note text,
  deleted boolean not null default false,
  u bigint not null default 0, sa timestamptz not null default now(), by uuid
);
do $$
declare t text;
begin
  foreach t in array array['milk_party_rates','milk_pay'] loop
    execute format('create trigger %I_lww before insert or update on public.%I for each row execute function public.lww()', t, t);
    execute format('create index %I_sa_idx on public.%I (sa)', t, t);
    execute format('alter table public.%I enable row level security', t);
  end loop;
end $$;
create policy milk_party_rates_owner_select on public.milk_party_rates for select to authenticated using (public.is_owner());
create policy milk_party_rates_owner_insert on public.milk_party_rates for insert to authenticated with check (public.is_owner());
create policy milk_party_rates_owner_update on public.milk_party_rates for update to authenticated using (public.is_owner()) with check (public.is_owner());
create policy milk_pay_member_select on public.milk_pay for select to authenticated using (public.is_member());
create policy milk_pay_member_insert on public.milk_pay for insert to authenticated with check (public.is_member());
create policy milk_pay_member_update on public.milk_pay for update to authenticated using (public.is_member()) with check (public.is_member());
revoke all on public.milk_party_rates, public.milk_pay from anon;

-- Cost (khareed rate) per item from a date onward. The cost for a day is the latest row on or before it.
create table public.costs (
  item_id text not null, day date not null, cost numeric,
  u bigint not null default 0, sa timestamptz not null default now(), by uuid,
  primary key (item_id, day)
);
create trigger costs_lww before insert or update on public.costs for each row execute function public.lww();
create index costs_sa_idx on public.costs (sa);
alter table public.costs enable row level security;
create policy costs_owner_select on public.costs for select to authenticated using (public.is_owner());
create policy costs_owner_insert on public.costs for insert to authenticated with check (public.is_owner());
create policy costs_owner_update on public.costs for update to authenticated using (public.is_owner()) with check (public.is_owner());
revoke all on public.costs from anon;
-- Doodh book step 3: per-day Suzuki kharcha and the reason when aaya and gaya milk differ.
create table public.milk_day_info (
  day date primary key, suzuki numeric, why text, note text,
  u bigint not null default 0, sa timestamptz not null default now(), by uuid
);
create trigger milk_day_info_lww before insert or update on public.milk_day_info for each row execute function public.lww();
create index milk_day_info_sa_idx on public.milk_day_info (sa);
alter table public.milk_day_info enable row level security;
create policy milk_day_info_member_select on public.milk_day_info for select to authenticated using (public.is_member());
create policy milk_day_info_member_insert on public.milk_day_info for insert to authenticated with check (public.is_member());
create policy milk_day_info_member_update on public.milk_day_info for update to authenticated using (public.is_member()) with check (public.is_member());
revoke all on public.milk_day_info from anon;

-- Remarks for a customer's day are kept on the special item_id '_note'.
alter table public.deliveries add column note text;
-- Bill header (shop name, owner name, phone, address) and offers with images: settings key 'bill', owner only.

-- Per-day mandi commission (sheet COMM), added to the mandi rate for that day's taken and sold milk.
alter table public.milk_days add column k numeric;

-- Production: a recipe makes one unit of a shop item (e.g. 1 kg DAHI) from ingredients.
-- ins = [{t:'it', id:item_id, q} | {t:'raw', name, unit, q, c}] where q is per one unit made and c is the raw material price per unit.
create table public.recipes (
  id text primary key, item_id text not null, ins jsonb not null default '[]', off boolean not null default false,
  u bigint not null default 0, sa timestamptz not null default now(), by uuid
);
create table public.production (
  day date not null, recipe_id text not null, qty numeric,
  u bigint not null default 0, sa timestamptz not null default now(), by uuid,
  primary key (day, recipe_id)
);
do $$
declare t text;
begin
  foreach t in array array['recipes','production'] loop
    execute format('create trigger %I_lww before insert or update on public.%I for each row execute function public.lww()', t, t);
    execute format('create index %I_sa_idx on public.%I (sa)', t, t);
    execute format('alter table public.%I enable row level security', t);
    execute format('create policy %I_member_select on public.%I for select to authenticated using (public.is_member())', t, t);
  end loop;
end $$;
create policy recipes_owner_insert on public.recipes for insert to authenticated with check (public.is_owner());
create policy recipes_owner_update on public.recipes for update to authenticated using (public.is_owner()) with check (public.is_owner());
create policy production_member_insert on public.production for insert to authenticated with check (public.is_member());
create policy production_member_update on public.production for update to authenticated using (public.is_member()) with check (public.is_member());
revoke all on public.recipes, public.production from anon;
-- Batch yield: y units of item_id come out of one batch; each ingredient keeps b (amount put in the batch) and q = b / y.
alter table public.recipes add column if not exists y numeric;
-- Kunde (pots) for dahi: recipe kd = {m milk kg -> d dahi kg, L:[{n name, w milk kg per pot}]}; a day's k = [{n,w,c count}], qty = milk x d / m.
alter table public.recipes add column if not exists kd jsonb;
alter table public.production add column if not exists k jsonb;
update public.recipes set kd='{"m":5.5,"d":5.125,"L":[{"n":"Bara kunda","w":6.5},{"n":"Chota kunda","w":5.5}]}'::jsonb, u=(extract(epoch from now())*1000)::bigint where id='r_dahi' and kd is null;
-- Hisaab (cashbook) entry names that count as payments for a milk party, e.g. Johar paying the owner from the shop's galla.
alter table public.milk_parties add column hk jsonb not null default '[]';

-- Cow milk sold to the mandi is kept apart from buffalo milk because its commission is different.
alter table public.milk_days add column gm numeric, add column ge numeric, add column kc numeric;
alter table public.milk_party_rates add column gadj numeric;

-- Bandhi (fixed daily quota, mun per day) per party rate, and the milk that really came per slot (x bhains, y gaye, kg).
alter table public.milk_party_rates add column qb numeric, add column qc numeric;
alter table public.milk_days add column xm numeric, add column xe numeric, add column ym numeric, add column ye numeric;

-- Employees and their monthly salary. sal = {"YYYY-MM": salary from that month on}; start = first month of work.
-- Payments are the Hisaab "Salary" (sl) entries written with the employee's name. Owner only.
create table public.employees (
  id text primary key, name text not null, phone text, start text, sal jsonb not null default '{}', off boolean not null default false,
  u bigint not null default 0, sa timestamptz not null default now(), by uuid
);
create trigger employees_lww before insert or update on public.employees for each row execute function public.lww();
create index employees_sa_idx on public.employees (sa);
alter table public.employees enable row level security;
create policy employees_owner_select on public.employees for select to authenticated using (public.is_owner());
create policy employees_owner_insert on public.employees for insert to authenticated with check (public.is_owner());
create policy employees_owner_update on public.employees for update to authenticated using (public.is_owner()) with check (public.is_owner());
revoke all on public.employees from anon;

-- Fixed monthly costs (rent, bijli) shared over the days of each month in the daily munafa.
-- amt = {"YYYY-MM": monthly amount from that month on}. Payments written in Hisaab with the same name only reduce the galla.
create table public.fixed_costs (
  id text primary key, name text not null, amt jsonb not null default '{}', off boolean not null default false,
  u bigint not null default 0, sa timestamptz not null default now(), by uuid
);
create trigger fixed_costs_lww before insert or update on public.fixed_costs for each row execute function public.lww();
create index fixed_costs_sa_idx on public.fixed_costs (sa);
alter table public.fixed_costs enable row level security;
create policy fixed_costs_owner_select on public.fixed_costs for select to authenticated using (public.is_owner());
create policy fixed_costs_owner_insert on public.fixed_costs for insert to authenticated with check (public.is_owner());
create policy fixed_costs_owner_update on public.fixed_costs for update to authenticated using (public.is_owner()) with check (public.is_owner());
revoke all on public.fixed_costs from anon;
-- Shop stock item a Doodh party's milk goes into (e.g. Johar -> FULL FAT MILK): counted as that item's purchase in litres.
alter table public.milk_parties add column si text;

-- A customer's own delivery rate per item ({itemId: rate}), e.g. milk 250 instead of 270.
alter table public.customers add column rates jsonb not null default '{}'::jsonb;
create or replace function public.delivery_rate() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.rate is null and new.item_id not like '\_%' then
    if tg_op = 'UPDATE' and old.rate is not null then
      new.rate := old.rate;
    else
      select coalesce((c.rates->>new.item_id)::numeric, p.drate, p.rate) into new.rate
        from public.prices p left join public.customers c on c.id = new.cust_id
        where p.item_id = new.item_id;
    end if;
  end if;
  return new;
end $$;
revoke execute on function public.delivery_rate() from public, anon, authenticated;

-- Shop staff must not see home delivery at all: only the owner and the delivery role.
create or replace function public.is_dlv() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select role in ('owner','delivery') from public.members where user_id = auth.uid()), false)
$$;
revoke execute on function public.is_dlv() from public, anon;
grant execute on function public.is_dlv() to authenticated;
drop policy customers_team_select on public.customers;
create policy customers_dlv_select on public.customers for select to authenticated using (public.is_dlv());
drop policy deliveries_team_select on public.deliveries;
drop policy deliveries_team_insert on public.deliveries;
drop policy deliveries_team_update on public.deliveries;
create policy deliveries_dlv_select on public.deliveries for select to authenticated using (public.is_dlv());
create policy deliveries_dlv_insert on public.deliveries for insert to authenticated with check (public.is_dlv());
create policy deliveries_dlv_update on public.deliveries for update to authenticated using (public.is_dlv()) with check (public.is_dlv());

-- Doodh hisaab is the owner's only: staff and delivery can neither read nor write any milk table.
do $$
declare t text; p record;
begin
  foreach t in array array['milk_parties','milk_rates','milk_days','milk_pay','milk_day_info','milk_party_rates'] loop
    for p in select policyname from pg_policies where schemaname='public' and tablename=t loop
      execute format('drop policy %I on public.%I', p.policyname, t);
    end loop;
    execute format('create policy %I on public.%I for select using (public.is_owner())', t||'_owner_select', t);
    execute format('create policy %I on public.%I for insert with check (public.is_owner())', t||'_owner_insert', t);
    execute format('create policy %I on public.%I for update using (public.is_owner()) with check (public.is_owner())', t||'_owner_update', t);
  end loop;
end $$;

-- items.ai: the item's purchase comes from a Doodh party by itself, so staff know not to type it.
alter table public.items add column if not exists ai boolean not null default false;

-- Staff may only write salary for the owner's employees, so they need the names (never the salary amounts).
create or replace function public.emp_names() returns setof text
language sql stable security definer set search_path = public as $$
  select name from public.employees where not coalesce(off,false) and public.is_member() order by name
$$;
revoke all on function public.emp_names() from public, anon;
grant execute on function public.emp_names() to authenticated;

-- Kharcha names the owner allows, in the paper register's order. ln = shown as a fixed line every day
-- (false = only pickable under "Aur kharcha", e.g. monthly rent). Everyone reads, only the owner writes.
create table if not exists public.exp_names (
  id text primary key, name text not null, ord int, ln boolean not null default true, off boolean not null default false,
  u bigint not null default 0, sa timestamptz not null default now(), by uuid
);
drop trigger if exists exp_names_lww on public.exp_names;
create trigger exp_names_lww before insert or update on public.exp_names for each row execute function public.lww();
create index if not exists exp_names_sa_idx on public.exp_names (sa);
alter table public.exp_names enable row level security;
drop policy if exists exp_names_member_select on public.exp_names;
drop policy if exists exp_names_owner_insert on public.exp_names;
drop policy if exists exp_names_owner_update on public.exp_names;
create policy exp_names_member_select on public.exp_names for select to authenticated using (public.is_member());
create policy exp_names_owner_insert on public.exp_names for insert to authenticated with check (public.is_owner());
create policy exp_names_owner_update on public.exp_names for update to authenticated using (public.is_owner()) with check (public.is_owner());
revoke all on public.exp_names from anon;

-- A detail written next to an entry's amount (e.g. which bike the petrol was for).
alter table public.entries add column if not exists note text;
-- Seeded with the 27 register lines (x01..x27) and the fixed costs (xf_<id>, ln=false).

-- Cash in hand (replaces the Bank tab, owner only). One row per thing on the owner's page:
-- k='l' a line (name + the owner's sum as written, e.g. "1270026-200000"), k='s' a saving (amount, day, note),
-- k='r' the roz raqam rule (ex = amount already taken till `day`, amount = taken every day after it).
create table if not exists public.cash_book (
  id text primary key, k text not null, name text, ex text, amount numeric, day date, note text, ord int,
  deleted boolean not null default false,
  u bigint not null default 0, sa timestamptz not null default now(), by uuid
);
drop trigger if exists cash_book_lww on public.cash_book;
create trigger cash_book_lww before insert or update on public.cash_book for each row execute function public.lww();
create index if not exists cash_book_sa_idx on public.cash_book (sa);
alter table public.cash_book enable row level security;
drop policy if exists cash_book_owner_select on public.cash_book;
drop policy if exists cash_book_owner_insert on public.cash_book;
drop policy if exists cash_book_owner_update on public.cash_book;
create policy cash_book_owner_select on public.cash_book for select to authenticated using (public.is_owner());
create policy cash_book_owner_insert on public.cash_book for insert to authenticated with check (public.is_owner());
create policy cash_book_owner_update on public.cash_book for update to authenticated using (public.is_owner()) with check (public.is_owner());
revoke all on public.cash_book from anon;

-- The owner's page as of 28/10/2026.
insert into public.cash_book (id,k,name,ex,ord,u) values
 ('l1','l','MEEZAN BANK','1270026-200000',1,1000),
 ('l2','l','HABIB METRO BANK','2927320-339340-13830-12000',2,1000),
 ('l3','l','EASYPAISA','53445+12000',3,1000),
 ('l4','l','JAZZ CASH','2309',4,1000),
 ('l5','l','CASH AT HOME','10000+4000',5,1000),
 ('l6','l','JOHAR SHOP','10000+307000+32000',6,1000),
 ('l7','l','OFFICE','50000+24000',7,1000),
 ('l8','l','WALLET','5000',8,1000)
on conflict (id) do nothing;
insert into public.cash_book (id,k,name,amount,day,note,u) values ('s1','s','SAVINGS',3300000,'2026-10-28','Shuru ki savings',1000) on conflict (id) do nothing;
insert into public.cash_book (id,k,name,ex,amount,day,u) values ('roz','r','ROZ RAQAM','296019',32000,'2026-10-28',1000) on conflict (id) do nothing;

-- Roz raqam split into hisse; k='p' rows are money given from a hissa, ref = the hissa's id.
alter table public.cash_book add column if not exists ref text;
update public.cash_book set name='DAILY EXP', amount=26000, ord=1, u=1793210000000 where id='roz' and u<1793210000000;
insert into public.cash_book (id,k,name,ex,amount,day,ord,u) values
 ('roz2','r','PRINTED SHOPPER','0',3000,'2026-10-28',2,1793210000000),
 ('roz3','r','TALHA SAVING','0',3000,'2026-10-28',3,1793210000000)
on conflict (id) do nothing;

-- Joining day (salary / fixed cost counts from that day; the joining month only partly) and pichla baqaya
-- carried in before it (+ we owe, − advance already given). Owner asked for both on employees and fixed costs.
alter table public.employees add column if not exists jd date, add column if not exists ob numeric not null default 0;
alter table public.fixed_costs add column if not exists jd date, add column if not exists ob numeric not null default 0;

-- A delivery line that was removed or empty takes the customer's current rate again when it is written anew
-- (a stale 250 stayed on Toufeeq's 24/10 line after the customer got 270). Only a live line keeps its old rate.
create or replace function public.delivery_rate() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.rate is null and new.item_id not like '\_%' then
    if tg_op = 'UPDATE' and old.rate is not null and not old.deleted and coalesce(old.qty,0) <> 0 then
      new.rate := old.rate;
    else
      select coalesce((c.rates->>new.item_id)::numeric, p.drate, p.rate) into new.rate
        from public.prices p left join public.customers c on c.id = new.cust_id
        where p.item_id = new.item_id;
    end if;
  end if;
  return new;
end $$;
revoke execute on function public.delivery_rate() from public, anon, authenticated;

-- Hazri (owner): the time each employee came to work, or chhutti, written by the shop staff or the owner. One row per day and employee name.
create table if not exists public.attendance (
  day date not null, name text not null, t text, chhutti boolean not null default false, deleted boolean not null default false,
  u bigint not null default 0, sa timestamptz not null default now(), by uuid,
  primary key (day, name)
);
drop trigger if exists attendance_lww on public.attendance;
create trigger attendance_lww before insert or update on public.attendance for each row execute function public.lww();
create index if not exists attendance_sa_idx on public.attendance (sa);
alter table public.attendance enable row level security;
create policy attendance_member_select on public.attendance for select to authenticated using (public.is_member());
create policy attendance_member_insert on public.attendance for insert to authenticated with check (public.is_member());
create policy attendance_member_update on public.attendance for update to authenticated using (public.is_member()) with check (public.is_member());
revoke all on public.attendance from anon;

-- Register-style lists for more Hisaab sections (owner): exp_names.kind = the section ('ex' kharcha, 'cr' ghar aur gari,
-- 'bl' bill ki raqam / owner ko, 'sp' supplier). The cr/bl/sp lists were started from the names already used in those
-- sections (ids xk_<kind>_NN, inserted on 08/11/2026); old entries were not touched.
alter table public.exp_names add column if not exists kind text not null default 'ex';

-- Duty time and daily kharchi per employee (owner writes, everyone reads): a row applies from its day until the next row.
-- The Hazri card works out each day's kharchi from how late the employee came (only shown, not booked in the Hisaab).
create table if not exists public.duty (
  name text not null, day date not null, t text, k numeric,
  u bigint not null default 0, sa timestamptz not null default now(), by uuid,
  primary key (name, day)
);
drop trigger if exists duty_lww on public.duty;
create trigger duty_lww before insert or update on public.duty for each row execute function public.lww();
create index if not exists duty_sa_idx on public.duty (sa);
alter table public.duty enable row level security;
create policy duty_member_select on public.duty for select to authenticated using (public.is_member());
create policy duty_owner_insert on public.duty for insert to authenticated with check (public.is_owner());
create policy duty_owner_update on public.duty for update to authenticated using (public.is_owner()) with check (public.is_owner());
revoke all on public.duty from anon;

-- Delivery rate follows the counter day rate (owner): customer rate, else the item's own delivery rate (only FULL FAT MILK),
-- else the latest day rate on or before the delivery day, else the item rate.
create or replace function public.delivery_rate() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.rate is null and new.item_id not like '\_%' then
    if tg_op = 'UPDATE' and old.rate is not null and not old.deleted and coalesce(old.qty,0) <> 0 then
      new.rate := old.rate;
    else
      select coalesce((c.rates->>new.item_id)::numeric, p.drate,
          (select s.rt from public.day_stock s where s.item_id = new.item_id and s.day <= new.day and s.rt is not null order by s.day desc limit 1),
          p.rate) into new.rate
        from public.prices p left join public.customers c on c.id = new.cust_id
        where p.item_id = new.item_id;
    end if;
  end if;
  return new;
end $$;
revoke execute on function public.delivery_rate() from public, anon, authenticated;

-- How often a customer takes delivery (owner): 'd' roz, 'a' ek din chhor kar, 't' do din chhor kar, 'k' kabhi kabhi; null = the app guesses
-- from the last 14 days. Delivery lists and the register show roz first, then the others.
alter table public.customers add column if not exists fr text;

-- Camera summary (owner, 15/11): the shop PC's camera programs (C:\Users\...\gd-camera, outside this repo) push one row per day
-- with numbers only (customers, galla opens, staff watch). Owner reads it in Report -> Camera. The PC has no login: it calls
-- camera_push() with a secret whose sha256 is in camera_key (the row is inserted by hand, never committed).
create table if not exists public.camera_daily (
  day date primary key,
  data jsonb not null default '{}'::jsonb,
  u bigint not null default 0
);
alter table public.camera_daily enable row level security;
drop policy if exists camera_daily_owner_select on public.camera_daily;
create policy camera_daily_owner_select on public.camera_daily for select to authenticated using (public.is_owner());
create table if not exists public.camera_key (id int primary key default 1 check (id = 1), h text not null);
alter table public.camera_key enable row level security;
create or replace function public.camera_push(k text, d date, j jsonb) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if k is null or not exists (select 1 from public.camera_key where h = encode(sha256(convert_to(k, 'UTF8')), 'hex')) then
    return false;
  end if;
  if d < current_date - 3 or d > current_date + 1 or pg_column_size(j) > 20000 then
    return false;
  end if;
  insert into public.camera_daily(day, data, u) values (d, j, (extract(epoch from now()) * 1000)::bigint)
  on conflict (day) do update set data = excluded.data, u = excluded.u;
  return true;
end $$;
revoke execute on function public.camera_push(text, date, jsonb) from public;
grant execute on function public.camera_push(text, date, jsonb) to anon, authenticated;

-- Camera pictures (owner, 15/11): small JPEGs (base64) of the suspicious moments only, pushed by the shop PC, kept 10 days.
create table if not exists public.camera_photos (
  id text primary key,
  day date not null,
  t text not null,
  kind text not null,
  cam int not null default 0,
  secs int not null default 0,
  img text not null,
  u bigint not null default 0
);
create index if not exists camera_photos_day_kind on public.camera_photos(day, kind, t);
alter table public.camera_photos enable row level security;
drop policy if exists camera_photos_owner_select on public.camera_photos;
create policy camera_photos_owner_select on public.camera_photos for select to authenticated using (public.is_owner());
create or replace function public.camera_photo_push(k text, pid text, d date, tm text, knd text, cm int, sc int, im text) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if k is null or not exists (select 1 from public.camera_key where h = encode(sha256(convert_to(k, 'UTF8')), 'hex')) then
    return false;
  end if;
  if d < current_date - 3 or d > current_date + 1 or length(im) > 300000 or length(pid) > 80
     or knd not in ('shak','jeb','phone','idle','group','wc') then
    return false;
  end if;
  insert into public.camera_photos(id, day, t, kind, cam, secs, img, u)
  values (pid, d, tm, knd, cm, sc, im, (extract(epoch from now()) * 1000)::bigint)
  on conflict (id) do nothing;
  delete from public.camera_photos where day < current_date - 10;
  return true;
end $$;
revoke execute on function public.camera_photo_push(text, text, date, text, text, int, int, text) from public;
grant execute on function public.camera_photo_push(text, text, date, text, text, int, int, text) to anon, authenticated;

-- Shopper aur bag (owner, 18/11/2026): items.cn = dukaan ka istemal ka saman (never sold, out of sale and munafa),
-- items.lo = remind when fewer left, items.kg = 'p' printed / 's' sada (each has a khata, settings key 'shk').
alter table public.items add column if not exists cn boolean not null default false, add column if not exists lo numeric, add column if not exists kg text;

-- items.ors (owner, 19/11/2026): a shopper's opening rate has been written, even 0, so the card stops asking for it.
alter table public.items add column if not exists ors boolean not null default false;

-- Jagah-wise shopper stock (owner, 19/11/2026): items.lop {c counter, o office, k cabinet} = each place's stock on items.lsd;
-- after that purchase, istemal and ginti per place per day in loc_stock (owner and staff write).
alter table public.items add column if not exists lop jsonb, add column if not exists lsd date;
create table if not exists public.loc_stock (
  day date not null, item_id text not null, loc text not null, pu numeric, us numeric, cl numeric,
  u bigint not null default 0, sa timestamptz not null default now(), by uuid,
  primary key (day, item_id, loc)
);
drop trigger if exists loc_stock_lww on public.loc_stock;
create trigger loc_stock_lww before insert or update on public.loc_stock for each row execute function public.lww();
create index if not exists loc_stock_sa_idx on public.loc_stock (sa);
alter table public.loc_stock enable row level security;
create policy loc_stock_member_select on public.loc_stock for select to authenticated using (public.is_member());
create policy loc_stock_member_insert on public.loc_stock for insert to authenticated with check (public.is_member());
create policy loc_stock_member_update on public.loc_stock for update to authenticated using (public.is_member()) with check (public.is_member());
revoke all on public.loc_stock from anon;

-- Usual milk (litre) a delivery customer takes (owner, 17/12). Empty = the app works it out from the last 30 days.
alter table public.customers add column if not exists uq numeric;

-- Old printed register order (owner, 17/12): copy of ord before the route was rearranged. A write without ro keeps the old one.
alter table public.customers add column if not exists ro numeric;
create or replace function public.customers_keep_ro() returns trigger language plpgsql set search_path to '' as $$
begin
  if new.ro is null then new.ro := old.ro; end if;
  return new;
end $$;
drop trigger if exists customers_keep_ro on public.customers;
create trigger customers_keep_ro before update on public.customers for each row execute function public.customers_keep_ro();
update public.customers set ro = ord where ro is null and ord is not null;

-- Token App (token-app/): which items are sold by token, and their counter rate for today.
-- Staff may read the rate of these items only, never cost or any other price. Only the owner adds an item here.
create table if not exists public.token_items (
  item_id text primary key references public.items(id)
);
alter table public.token_items enable row level security;
create policy token_items_owner_select on public.token_items for select to authenticated using (public.is_owner());
create policy token_items_owner_insert on public.token_items for insert to authenticated with check (public.is_owner());
revoke all on public.token_items from anon, authenticated;
grant select, insert on public.token_items to authenticated;

-- The counter's shared login (phone number or name). Made only by the owner through the token-shop edge function; it has
-- no members row, so every Hisaab App policy refuses it. Hisaab App staff get nothing in the Token App.
create table if not exists public.token_shop (
  user_id uuid primary key references auth.users(id) on delete cascade,
  login text not null unique,
  created_at timestamptz not null default now()
);
alter table public.token_shop enable row level security;
create policy token_shop_select on public.token_shop for select to authenticated using (public.is_owner());
revoke all on public.token_shop from anon, authenticated;
grant select on public.token_shop to authenticated;
create or replace function public.token_role() returns text
language sql stable security definer set search_path = '' as $$
  select case when public.is_owner() then 'owner'
    when exists (select 1 from public.token_shop where user_id = auth.uid()) then 'shop' end
$$;
revoke all on function public.token_role() from public, anon;
grant execute on function public.token_role() to authenticated;

-- Same rule as rateOf() in index.html: the latest day rate up to today, else the item's normal rate.
create or replace function public.token_rates() returns table (id text, name text, rate numeric)
language sql stable security definer set search_path = '' as $$
  select i.id, i.name, coalesce(
    (select d.rt from public.day_stock d where d.item_id = i.id and d.rt is not null
       and d.day <= (now() at time zone 'Asia/Karachi')::date order by d.day desc limit 1), p.rate)
  from public.items i join public.prices p on p.item_id = i.id
  where not coalesce(i.off, false) and not coalesce(i.cn, false)
    and (public.is_owner() or (public.token_role() = 'shop' and exists (select 1 from public.token_items t where t.item_id = i.id)))
  order by i.ord, i.name
$$;
revoke all on function public.token_rates() from public, anon;
grant execute on function public.token_rates() to authenticated;

-- ---- Token App: tokens and shifts, shared by all devices. Not linked to the Hisaab App's stock or sale.
-- id = start date ('-2' for a second shift that date). del = started by mistake and taken back.
create table if not exists public.token_shifts (
  id text primary key check (id ~ '^\d{4}-\d\d-\d\d(-\d+)?$'),
  start_at bigint not null, end_at bigint,
  del boolean not null default false,
  u bigint not null, sa timestamptz not null default clock_timestamp(), by uuid
);
-- i = lines [name, unit, qty, rate, (main item 'name|unit', main rate)]; at = time printed (ms). Deleted tokens stay, marked del.
create table if not exists public.tokens (
  id text primary key check (id ~ '^[a-z0-9]{8,30}$'),
  shift text not null check (shift ~ '^\d{4}-\d\d-\d\d(-\d+)?$'),
  n int not null check (n > 0), at bigint not null,
  i jsonb not null check (jsonb_typeof(i) = 'array'),
  del boolean not null default false,
  u bigint not null, sa timestamptz not null default clock_timestamp(), by uuid
);
create index if not exists token_shifts_sa on public.token_shifts (sa, id);
create index if not exists tokens_sa on public.tokens (sa, id);
create trigger token_shifts_lww before insert or update on public.token_shifts for each row execute function public.lww();
create trigger tokens_lww before insert or update on public.tokens for each row execute function public.lww();
alter table public.token_shifts enable row level security;
alter table public.tokens enable row level security;
-- Owner and shop add tokens and run shifts; only the owner may mark a token deleted. Nobody can remove a row.
create policy token_shifts_select on public.token_shifts for select to authenticated using (public.token_role() is not null);
create policy token_shifts_insert on public.token_shifts for insert to authenticated with check (public.token_role() is not null);
create policy token_shifts_update on public.token_shifts for update to authenticated using (public.token_role() is not null) with check (public.token_role() is not null);
create policy tokens_select on public.tokens for select to authenticated using (public.token_role() is not null);
create policy tokens_insert on public.tokens for insert to authenticated with check (public.token_role() is not null and not del);
create policy tokens_update on public.tokens for update to authenticated using (public.is_owner()) with check (public.is_owner());
revoke all on public.token_shifts, public.tokens from anon, authenticated;
grant select, insert, update on public.token_shifts to authenticated;
grant select, insert on public.tokens to authenticated;
grant update (del, u) on public.tokens to authenticated;

-- ---- Token App: the item list the owner edits, shared by all devices. data = {n name, u unit, r rate, c kind, p photo,
-- h Hisaab App item id, m main item id}; the rate of a linked item still comes from token_rates(). Removed items stay, marked off.
create table if not exists public.token_list (
  id text primary key check (id ~ '^[a-z0-9]{1,30}$'),
  data jsonb not null check (jsonb_typeof(data) = 'object' and length(data::text) < 200000),
  ord int not null default 0,
  off boolean not null default false,
  u bigint not null, sa timestamptz not null default clock_timestamp(), by uuid
);
create index if not exists token_list_sa on public.token_list (sa, id);
create trigger token_list_lww before insert or update on public.token_list for each row execute function public.lww();
alter table public.token_list enable row level security;
create policy token_list_select on public.token_list for select to authenticated using (public.token_role() is not null);
create policy token_list_insert on public.token_list for insert to authenticated with check (public.is_owner());
create policy token_list_update on public.token_list for update to authenticated using (public.is_owner()) with check (public.is_owner());
revoke all on public.token_list from anon, authenticated;
grant select, insert, update on public.token_list to authenticated;

-- ---- Token App: the date a shift counts for, when it is not the date it was started (started after midnight, say).
alter table public.token_shifts add column if not exists day text check (day ~ '^\d{4}-\d\d-\d\d$');

-- ---- Token App: how the shop's printer is doing, told by the tablet about once a minute, so the owner sees it from home.
-- One row per device that has a printer; miss = numbers of the tokens of that shift whose slip did not print.
create table if not exists public.token_printer (
  id text primary key check (id ~ '^[a-z0-9]{8,30}$'),
  s text not null check (s in ('on','off','bt','perm','no','none')),
  name text not null default '' check (length(name) <= 60),
  shift text not null default '' check (length(shift) <= 20),
  miss int[] not null default '{}' check (cardinality(miss) <= 50),
  sa timestamptz not null default clock_timestamp(), by uuid
);
alter table public.token_printer enable row level security;
revoke all on public.token_printer from anon, authenticated;
create or replace function public.token_printer_set(i text, st text, nm text, sh text, ms int[]) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if public.token_role() is null then raise exception 'not allowed' using errcode = '42501'; end if;
  insert into public.token_printer as p (id, s, name, shift, miss, sa, by) values (i, st, left(nm, 60), sh, ms, clock_timestamp(), auth.uid())
  on conflict (id) do update set s = excluded.s, name = excluded.name, shift = excluded.shift, miss = excluded.miss, sa = excluded.sa, by = excluded.by;
end $$;
create or replace function public.token_printer_get() returns table (s text, name text, shift text, miss int[], age int, at bigint)
language sql stable security definer set search_path = '' as $$
  select p.s, p.name, p.shift, p.miss, extract(epoch from now() - p.sa)::int, (extract(epoch from p.sa) * 1000)::bigint
  from public.token_printer p where public.token_role() is not null order by p.sa desc limit 1
$$;
revoke all on function public.token_printer_set(text, text, text, text, int[]) from public, anon;
revoke all on function public.token_printer_get() from public, anon;
grant execute on function public.token_printer_set(text, text, text, text, int[]) to authenticated;
grant execute on function public.token_printer_get() to authenticated;

-- ---- Token counts for the Hisaab App (owner, 30/12): an item sold by token has its sale counted from the tokens, so its closing
-- is worked out by itself. token_names = every name an item ever had in the Token App (a rename must not lose old tokens), with the
-- Hisaab item it belongs to and how much of it one is (0.25 kg of ghee). token_links = from which day (until which day, not included)
-- an item's sale comes from tokens; z = never has stock (Garam Doodh, Doodh Jalebi): purchase = sale = tokens, closing 0.
-- Both are filled only by the trigger on token_list; nobody reads or writes them directly.
create table if not exists public.token_names (name text not null, unit text not null, item_id text not null, part numeric not null default 1, primary key (name, unit));
create table if not exists public.token_links (item_id text not null, since date not null, until date, z boolean not null default false, primary key (item_id, since));
alter table public.token_names enable row level security;
alter table public.token_links enable row level security;
revoke all on public.token_names, public.token_links from anon, authenticated;
create or replace function public.token_link_of(d jsonb, out item_id text, out part numeric)
language sql immutable set search_path = '' as $$
  select coalesce(nullif(d->>'h', ''), nullif(split_part(coalesce(d->>'hk', ''), '*', 1), '')),
    case when coalesce(d->>'h', '') = '' and split_part(coalesce(d->>'hk', ''), '*', 2) ~ '^[0-9]+(\.[0-9]+)?$' then split_part(d->>'hk', '*', 2)::numeric else 1 end
$$;
create or replace function public.token_link_sync() returns trigger
language plpgsql security definer set search_path = '' as $$
declare t date := (now() at time zone 'Asia/Karachi')::date;
begin
  insert into public.token_names (name, unit, item_id, part)
    select l.data->>'n', coalesce(l.data->>'u', ''), k.item_id, k.part from public.token_list l, lateral public.token_link_of(l.data) k
    where l.id = new.id and not l.off and k.item_id is not null and l.data->>'n' is not null
    on conflict (name, unit) do update set item_id = excluded.item_id, part = excluded.part;
  -- No token item points to it any more: from today its closing is written by hand again.
  update public.token_links a set until = t where a.until is null
    and not exists (select 1 from public.token_list l, lateral public.token_link_of(l.data) k where not l.off and k.item_id = a.item_id);
  -- Newly linked: from tomorrow, because today's earlier sale had no tokens.
  insert into public.token_links (item_id, since, z)
    select distinct k.item_id, t + 1, coalesce((select b.z from public.token_links b where b.item_id = k.item_id order by b.since desc limit 1), false)
    from public.token_list l, lateral public.token_link_of(l.data) k
    where not l.off and k.item_id is not null and not exists (select 1 from public.token_links a where a.item_id = k.item_id and a.until is null)
    on conflict (item_id, since) do update set until = null;
  return null;
end $$;
drop trigger if exists token_list_links on public.token_list;
create trigger token_list_links after insert or update on public.token_list for each row execute function public.token_link_sync();
insert into public.token_names (name, unit, item_id, part)
  select l.data->>'n', coalesce(l.data->>'u', ''), k.item_id, k.part from public.token_list l, lateral public.token_link_of(l.data) k
  where not l.off and k.item_id is not null on conflict do nothing;
insert into public.token_links (item_id, since, z)
  select distinct k.item_id, date '2026-12-28', k.item_id in ('i1795478046876', 'i1795478062946') from public.token_list l, lateral public.token_link_of(l.data) k
  where not l.off and k.item_id is not null on conflict do nothing;

-- One row per day and linked item: q = sold by token (small servings as money / main rate, rounded once per shift like the Token App's
-- Sale Summary), dv = went out on delivery (shop staff cannot read deliveries), run = that day's shift is still open.
create or replace function public.token_counts(d0 date) returns table (day text, item_id text, q numeric, dv numeric, z boolean, run boolean)
language sql stable security definer set search_path = '' as $$
  with s as (select id, coalesce(day, left(id, 10))::date d, end_at is null run from public.token_shifts
      where not del and public.is_member() and coalesce(day, left(id, 10))::date >= d0),
    x as (select s.id, s.d, e.v from s join public.tokens t on t.shift = s.id and not t.del, lateral jsonb_array_elements(t.i) e(v)),
    c as (select x.d, m.item_id, (x.v->>2)::numeric * m.part q from x join public.token_names m on m.name = x.v->>0 and m.unit = coalesce(x.v->>1, '')
        where x.v->>5 is null
      union all
      select x.d, m.item_id, round(round(sum(round((x.v->>2)::numeric * (x.v->>3)::numeric) / nullif((x.v->>5)::numeric, 0)), 6)) * m.part
        from x join public.token_names m on m.name || '|' || m.unit = x.v->>4 where x.v->>5 is not null group by x.id, x.d, m.item_id, m.part),
    days as (select d, bool_or(run) run from s group by d)
  select days.d::text, l.item_id, coalesce((select sum(c.q) from c where c.d = days.d and c.item_id = l.item_id), 0),
    coalesce((select sum(v.qty) from public.deliveries v where v.day = days.d and v.item_id = l.item_id and not v.deleted), 0), l.z, days.run
  from days join public.token_links l on days.d >= l.since and (l.until is null or days.d < l.until)
  order by 1, 2
$$;
revoke all on function public.token_counts(date) from public, anon;
grant execute on function public.token_counts(date) to authenticated;

-- Only the owner may write a closing by hand for such an item (or a purchase for one that never has stock); staff rows keep what was there.
create or replace function public.day_stock_token_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
declare k boolean;
begin
  if auth.uid() is null or public.is_owner() then return new; end if;
  select z into k from public.token_links where item_id = new.item_id and new.day >= since and (until is null or new.day < until);
  if found then
    new.cl := case when tg_op = 'UPDATE' then old.cl end;
    if k then new.pu := case when tg_op = 'UPDATE' then old.pu end; end if;
  end if;
  return new;
end $$;
drop trigger if exists day_stock_token on public.day_stock;
create trigger day_stock_token before insert or update on public.day_stock for each row execute function public.day_stock_token_guard();
revoke all on function public.token_link_sync(), public.day_stock_token_guard(), public.token_link_of(jsonb) from public, anon, authenticated;

-- ---- Lassi (owner, 30/12): glasses are filled a little up and down, so its closing stays hand-written (h) and tokens are only compared.
alter table public.token_links add column if not exists h boolean not null default false;
update public.token_links set h = true where item_id = 'i10';
drop function if exists public.token_counts(date);
create or replace function public.token_counts(d0 date) returns table (day text, item_id text, q numeric, dv numeric, z boolean, run boolean, h boolean)
language sql stable security definer set search_path = '' as $$
  with s as (select id, coalesce(day, left(id, 10))::date d, end_at is null run from public.token_shifts
      where not del and public.is_member() and coalesce(day, left(id, 10))::date >= d0),
    x as (select s.id, s.d, e.v from s join public.tokens t on t.shift = s.id and not t.del, lateral jsonb_array_elements(t.i) e(v)),
    c as (select x.d, m.item_id, (x.v->>2)::numeric * m.part q from x join public.token_names m on m.name = x.v->>0 and m.unit = coalesce(x.v->>1, '')
        where x.v->>5 is null
      union all
      select x.d, m.item_id, round(round(sum(round((x.v->>2)::numeric * (x.v->>3)::numeric) / nullif((x.v->>5)::numeric, 0)), 6)) * m.part
        from x join public.token_names m on m.name || '|' || m.unit = x.v->>4 where x.v->>5 is not null group by x.id, x.d, m.item_id, m.part),
    days as (select d, bool_or(run) run from s group by d)
  select days.d::text, l.item_id, coalesce((select sum(c.q) from c where c.d = days.d and c.item_id = l.item_id), 0),
    coalesce((select sum(v.qty) from public.deliveries v where v.day = days.d and v.item_id = l.item_id and not v.deleted), 0), l.z, days.run, l.h
  from days join public.token_links l on days.d >= l.since and (l.until is null or days.d < l.until)
  order by 1, 2
$$;
revoke all on function public.token_counts(date) from public, anon;
grant execute on function public.token_counts(date) to authenticated;
create or replace function public.day_stock_token_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
declare k boolean;
begin
  if auth.uid() is null or public.is_owner() then return new; end if;
  select z into k from public.token_links where item_id = new.item_id and not h and new.day >= since and (until is null or new.day < until);
  if found then
    new.cl := case when tg_op = 'UPDATE' then old.cl end;
    if k then new.pu := case when tg_op = 'UPDATE' then old.pu end; end if;
  end if;
  return new;
end $$;
create or replace function public.token_link_sync() returns trigger
language plpgsql security definer set search_path = '' as $$
declare t date := (now() at time zone 'Asia/Karachi')::date;
begin
  insert into public.token_names (name, unit, item_id, part)
    select l.data->>'n', coalesce(l.data->>'u', ''), k.item_id, k.part from public.token_list l, lateral public.token_link_of(l.data) k
    where l.id = new.id and not l.off and k.item_id is not null and l.data->>'n' is not null
    on conflict (name, unit) do update set item_id = excluded.item_id, part = excluded.part;
  -- No token item points to it any more: from today its closing is written by hand again.
  update public.token_links a set until = t where a.until is null
    and not exists (select 1 from public.token_list l, lateral public.token_link_of(l.data) k where not l.off and k.item_id = a.item_id);
  -- Newly linked: from tomorrow, because today's earlier sale had no tokens.
  insert into public.token_links (item_id, since, z, h)
    select distinct k.item_id, t + 1, coalesce((select b.z from public.token_links b where b.item_id = k.item_id order by b.since desc limit 1), false),
      coalesce((select b.h from public.token_links b where b.item_id = k.item_id order by b.since desc limit 1), false)
    from public.token_list l, lateral public.token_link_of(l.data) k
    where not l.off and k.item_id is not null and not exists (select 1 from public.token_links a where a.item_id = k.item_id and a.until is null)
    on conflict (item_id, since) do update set until = null;
  return null;
end $$;

-- Delivery routes (owner, 30/12/2026): settings key 'routes' = {v:[{to}]}, the last serial of each route. The rider's phone may
-- read this one settings row; everything else in settings stays owner only, and only the owner writes it.
create policy settings_routes_dlv_select on public.settings for select to authenticated using (key = 'routes' and public.is_dlv());

-- Last day a staff or delivery login may write (owner, 01/01/2027: they stay on 2026 until the owner gives access).
-- members.upto null = no limit; the owner is never limited. An error, not a silent skip, so a phone keeps the row in its queue.
alter table public.members add column upto date default '2026-12-31';
update public.members set upto = null where role = 'owner';
create or replace function public.day_limit() returns trigger
language plpgsql security definer set search_path = '' as $$
declare l date;
begin
  if auth.uid() is null then return new; end if;
  select upto into l from public.members where user_id = auth.uid() and role <> 'owner';
  if l is not null and new.day > l then
    raise exception 'DAY_LIMIT: this login may write only up to %', l using errcode = '42501';
  end if;
  return new;
end $$;
revoke execute on function public.day_limit() from public, anon, authenticated;
do $$ declare t text; begin
  foreach t in array array['day_stock','entries','cash','production','deliveries','attendance','loc_stock'] loop
    execute format('create trigger a_day_limit before insert or update on public.%I for each row execute function public.day_limit()', t);
  end loop; end $$;

-- ---- 2027 app (folder app2027, owner 01/01/2027) ----
-- Staff and the rider write days from 01/01/2027 only when the owner gives access (members.y27); members.upto keeps working for 2026 days.
alter table public.members add column if not exists y27 boolean not null default false;
create or replace function public.day_limit() returns trigger
language plpgsql security definer set search_path = '' as $$
declare l date; y boolean;
begin
  if auth.uid() is null then return new; end if;
  select upto, y27 into l, y from public.members where user_id = auth.uid() and role <> 'owner';
  if y and new.day >= date '2027-01-01' then return new; end if;
  if l is not null and new.day > l then
    raise exception 'DAY_LIMIT: this login may write only up to %', l using errcode = '42501';
  end if;
  return new;
end $$;
-- Shopper, bag and lassi glass of 2027: started afresh. op = stock apart from the counter, co = on the counter, both on 01/01/2027.
-- Day rows are loc_stock with loc 'n' {pu purchase, us taken out, cl counter closing}; rates are in costs and settings (owner only).
create table if not exists public.sh_items (
  id text primary key, name text not null, g text not null check (g in ('p','s','o')), un text not null default 'kg',
  ord numeric, off boolean not null default false, lo numeric, op numeric, co numeric, u bigint not null default 0,
  sa timestamptz not null default now(), by uuid);
create index if not exists sh_items_sa_idx on public.sh_items (sa);
alter table public.sh_items enable row level security;
create policy sh_items_select on public.sh_items for select to authenticated using (public.is_member());
create policy sh_items_insert on public.sh_items for insert to authenticated with check (public.is_owner());
create policy sh_items_update on public.sh_items for update to authenticated using (public.is_owner()) with check (public.is_owner());
revoke all on public.sh_items from anon;
grant select, insert, update on public.sh_items to authenticated;
create trigger sh_items_lww before insert or update on public.sh_items for each row execute function public.lww();
insert into public.sh_items (id, name, g, un, ord, lo, u) values
 ('n27_p_b_pao','PRINTED MILK SHOPPER BHAINS PAO','p','kg',1,5,1),
 ('n27_p_b_half','PRINTED MILK SHOPPER BHAINS HALF KG','p','kg',2,5,1),
 ('n27_p_b_1','PRINTED MILK SHOPPER BHAINS 1 KG','p','kg',3,10,1),
 ('n27_p_b_15','PRINTED MILK SHOPPER BHAINS 1.5 KG','p','kg',4,5,1),
 ('n27_p_b_3','PRINTED MILK SHOPPER BHAINS 3 KG','p','kg',5,5,1),
 ('n27_p_c_half','PRINTED MILK SHOPPER COW HALF KG','p','kg',6,5,1),
 ('n27_p_c_1','PRINTED MILK SHOPPER COW 1 KG','p','kg',7,5,1),
 ('n27_p_g_1014','PRINTED SHOPPING BAG 10/14','p','kg',8,10,1),
 ('n27_p_g_1216','PRINTED SHOPPING BAG 12/16','p','kg',9,10,1),
 ('n27_p_g_1418','PRINTED SHOPPING BAG 14/18','p','kg',10,10,1),
 ('n27_s_milk','SADA MILK SHOPPER','s','kg',11,5,1),
 ('n27_s_g_811','SADA SHOPPING BAG 8/11','s','kg',12,5,1),
 ('n27_s_g_1014','SADA SHOPPING BAG 10/14','s','kg',13,5,1),
 ('n27_s_g_1216','SADA SHOPPING BAG 12/16','s','kg',14,5,1),
 ('n27_s_g_1418','SADA SHOPPING BAG 14/18','s','kg',15,5,1),
 ('n27_o_lgp','PRINTED LASSI GLASS','o','piece',16,100,1),
 ('n27_o_lgs','SADA LASSI GLASS','o','piece',17,100,1)
on conflict (id) do nothing;
-- Leak printed shoppers, kept apart to give back to the maker (owner, 01/01/2027).
insert into public.sh_items (id, name, g, un, ord, u) values ('n27_p_leak','PRINTED SHOPPER LEAK','p','kg',10.5,1) on conflict (id) do nothing;

-- 2027 app: staff write "Udhaar diya" and "Cash wasool", so they need the names in the owner's udhaar opening (never the amounts).
create or replace function public.ud_names() returns setof text
language sql stable security definer set search_path = public as $$
  select substr(key,8) from public.settings where key like 'y27:ud:%' and coalesce(value->>'v','')<>'' and public.is_member() order by 1
$$;
revoke all on function public.ud_names() from public, anon;
grant execute on function public.ud_names() to authenticated;
