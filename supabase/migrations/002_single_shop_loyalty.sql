-- MYM Loyalty: migrate from the original QR/multi-shop model to one barber shop.
begin;

alter table profiles add column if not exists phone text;
alter table profiles add column if not exists role text not null default 'customer' check (role in ('customer', 'admin'));

-- Preserve customer identity before removing the old tenant tables.
update profiles p set
  full_name = coalesce(nullif(p.full_name, ''), c.full_name),
  phone = coalesce(p.phone, c.phone)
from customers c where c.user_id = p.id;
update profiles set role = 'admin'
where id in (select user_id from shop_members where role in ('owner', 'staff'));

alter table visits rename to legacy_visits;
alter table rewards rename to legacy_rewards;
alter table customers rename to legacy_customers;

create table haircut_requests (
  id uuid primary key default gen_random_uuid(),
  customer_id uuid not null references profiles(id) on delete cascade,
  status text not null default 'pending' check (status in ('pending', 'confirmed', 'rejected')),
  submitted_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reviewed_by uuid references profiles(id),
  unique (id, customer_id)
);
create index haircut_requests_status_date on haircut_requests(status, submitted_at desc);

create table visits (
  id uuid primary key default gen_random_uuid(),
  customer_id uuid not null references profiles(id) on delete cascade,
  request_id uuid not null unique references haircut_requests(id) on delete restrict,
  confirmed_by uuid not null references profiles(id),
  confirmed_at timestamptz not null default now()
);

create table rewards (
  id uuid primary key default gen_random_uuid(),
  reward_type text not null default 'free_haircut' check (reward_type in ('free_haircut', 'discount')),
  discount_percent int check (discount_percent between 1 and 100),
  threshold int not null default 5 check (threshold between 1 and 50),
  active boolean not null default true,
  updated_at timestamptz not null default now()
);

create table reward_redemptions (
  id uuid primary key default gen_random_uuid(),
  customer_id uuid not null references profiles(id) on delete cascade,
  reward_id uuid not null references rewards(id) on delete restrict,
  request_id uuid not null unique references haircut_requests(id) on delete restrict,
  redeemed_by uuid references profiles(id),
  redeemed_at timestamptz
);

-- Transfer the old records without carrying tenant identifiers into the new model.
insert into haircut_requests(id, customer_id, status, submitted_at, reviewed_at, reviewed_by)
select v.id, c.user_id, case when v.status = 'confirmed' then 'confirmed' else 'pending' end,
       v.created_at, v.confirmed_at, v.confirmed_by
from legacy_visits v join legacy_customers c on c.id = v.customer_id
on conflict (id) do nothing;
insert into visits(id, customer_id, request_id, confirmed_by, confirmed_at)
select v.id, c.user_id, v.id, v.confirmed_by, coalesce(v.confirmed_at, v.created_at)
from legacy_visits v join legacy_customers c on c.id = v.customer_id
where v.status = 'confirmed' and v.confirmed_by is not null
on conflict (request_id) do nothing;
insert into rewards(reward_type, discount_percent, threshold)
select case when type = 'free_haircut' then 'free_haircut' else 'discount' end,
       case when type = 'percent' then value::int else null end, threshold
from legacy_rewards where active limit 1;
insert into rewards(reward_type, threshold) select 'free_haircut', 5
where not exists (select 1 from rewards);

drop table if exists qr_codes, shop_members, barber_shops, customer_rewards, activity_logs,
  legacy_visits, legacy_rewards, legacy_customers cascade;

alter table profiles enable row level security;
alter table haircut_requests enable row level security;
alter table visits enable row level security;
alter table rewards enable row level security;
alter table reward_redemptions enable row level security;

create or replace function is_admin() returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from profiles where id = auth.uid() and role = 'admin');
$$;
create or replace function confirmed_visit_count(p_customer uuid) returns int language sql stable security definer set search_path = public as $$
  select count(*)::int from visits where customer_id = p_customer;
$$;

drop policy if exists own on profiles;
drop policy if exists own_up on profiles;
create policy profiles_self_or_admin on profiles for select using (id = auth.uid() or is_admin());
create policy profiles_self_update on profiles for update using (id = auth.uid()) with check (id = auth.uid() and role = 'customer');
create policy requests_self_or_admin on haircut_requests for select using (customer_id = auth.uid() or is_admin());
create policy visits_self_or_admin on visits for select using (customer_id = auth.uid() or is_admin());
create policy rewards_visible on rewards for select using (auth.uid() is not null);
create policy redemptions_self_or_admin on reward_redemptions for select using (customer_id = auth.uid() or is_admin());

create or replace function submit_haircut_request() returns haircut_requests language plpgsql security definer set search_path = public as $$
declare result haircut_requests;
begin
  if auth.uid() is null or is_admin() then raise exception 'Customers only'; end if;
  if exists (select 1 from haircut_requests where customer_id = auth.uid() and status = 'pending') then
    raise exception 'You already have a pending request';
  end if;
  insert into haircut_requests(customer_id) values (auth.uid()) returning * into result;
  return result;
end $$;

create or replace function review_haircut_request(p_request uuid, p_confirm boolean) returns void language plpgsql security definer set search_path = public as $$
declare req haircut_requests; setting rewards; next_count int;
begin
  if not is_admin() then raise exception 'Admin access required'; end if;
  select * into req from haircut_requests where id = p_request for update;
  if req.id is null then raise exception 'Request not found'; end if;
  if req.status <> 'pending' then raise exception 'Request already reviewed'; end if;
  update haircut_requests set status = case when p_confirm then 'confirmed' else 'rejected' end,
    reviewed_at = now(), reviewed_by = auth.uid() where id = req.id;
  if not p_confirm then return; end if;
  insert into visits(customer_id, request_id, confirmed_by) values(req.customer_id, req.id, auth.uid());
  select * into setting from rewards where active order by updated_at desc limit 1;
  select count(*)::int into next_count from visits where customer_id = req.customer_id;
  if setting.id is not null and next_count % setting.threshold = 0 then
    insert into reward_redemptions(customer_id, reward_id, request_id, redeemed_by)
      values(req.customer_id, setting.id, req.id, null);
  end if;
end $$;

create or replace function redeem_reward(p_redemption uuid) returns void language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Admin access required'; end if;
  update reward_redemptions set redeemed_at = now(), redeemed_by = auth.uid()
  where id = p_redemption and redeemed_at is null;
  if not found then raise exception 'Reward already redeemed or not found'; end if;
end $$;

create or replace function save_loyalty_settings(p_threshold int, p_type text, p_discount int default null) returns void language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Admin access required'; end if;
  if p_threshold < 1 or p_threshold > 50 then raise exception 'Invalid threshold'; end if;
  if p_type not in ('free_haircut', 'discount') then raise exception 'Invalid reward type'; end if;
  if p_type = 'discount' and (p_discount is null or p_discount < 1 or p_discount > 100) then raise exception 'Invalid discount'; end if;
  update rewards set threshold = p_threshold, reward_type = p_type, discount_percent = p_discount, updated_at = now() where active;
  if not found then insert into rewards(threshold, reward_type, discount_percent) values(p_threshold, p_type, p_discount); end if;
end $$;

revoke all on function submit_haircut_request, review_haircut_request, redeem_reward, save_loyalty_settings from public, anon;
grant execute on function submit_haircut_request, review_haircut_request, redeem_reward, save_loyalty_settings to authenticated;

create or replace function handle_new_user() returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into profiles(id, phone) values(new.id, new.phone) on conflict (id) do update set phone = excluded.phone;
  return new;
end $$;

commit;
