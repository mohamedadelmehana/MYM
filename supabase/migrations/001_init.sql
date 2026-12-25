create table profiles(id uuid primary key references auth.users on delete cascade, full_name text, is_super_admin boolean not null default false, created_at timestamptz default now());
create table barber_shops(id uuid primary key default gen_random_uuid(), name text not null, logo_url text, contact text, created_at timestamptz default now());
create table shop_members(id uuid primary key default gen_random_uuid(), shop_id uuid not null references barber_shops on delete cascade, user_id uuid not null references profiles on delete cascade, role text not null check(role in('owner','staff')), created_at timestamptz default now(), unique(shop_id,user_id));
create table customers(id uuid primary key default gen_random_uuid(), shop_id uuid not null references barber_shops on delete cascade, user_id uuid not null references profiles, full_name text not null check(length(trim(full_name))>1), phone text not null, email text, progress int not null default 0 check(progress>=0), created_at timestamptz default now(), unique(shop_id,user_id), unique(id,shop_id));
create table qr_codes(id uuid primary key default gen_random_uuid(), shop_id uuid not null references barber_shops on delete cascade, token uuid not null unique default gen_random_uuid(), active boolean not null default true, created_at timestamptz default now());
create table rewards(id uuid primary key default gen_random_uuid(), shop_id uuid not null references barber_shops on delete cascade, type text not null default 'free_haircut' check(type in('free_haircut','percent','fixed')), value numeric check(value>0), threshold int not null default 5 check(threshold between 1 and 50), active boolean not null default true, created_at timestamptz default now());
create unique index on rewards(shop_id) where active;
create table visits(id uuid primary key default gen_random_uuid(), shop_id uuid not null, customer_id uuid not null, status text not null default 'pending' check(status in('pending','confirmed')), confirmed_by uuid references profiles, created_at timestamptz default now(), confirmed_at timestamptz, foreign key(customer_id,shop_id) references customers(id,shop_id) on delete cascade);
create unique index one_pending on visits(customer_id) where status='pending';
create index on visits(shop_id,created_at desc);
create table customer_rewards(id uuid primary key default gen_random_uuid(), shop_id uuid not null, customer_id uuid not null, reward_id uuid not null references rewards, visit_id uuid not null unique references visits, redeemed_at timestamptz, created_at timestamptz default now(), foreign key(customer_id,shop_id) references customers(id,shop_id) on delete cascade);
create table reward_redemptions(id uuid primary key default gen_random_uuid(), shop_id uuid not null references barber_shops, customer_reward_id uuid not null unique references customer_rewards, redeemed_by uuid not null references profiles, created_at timestamptz default now());
create table activity_logs(id uuid primary key default gen_random_uuid(), shop_id uuid not null references barber_shops on delete cascade, actor uuid, action text not null, target uuid, created_at timestamptz default now());

create function handle_new_user() returns trigger language plpgsql security definer set search_path=public as $$
begin insert into profiles(id) values(new.id); return new; end $$;
create trigger on_signup after insert on auth.users for each row execute function handle_new_user();

create function is_member(s uuid, owner_only boolean default false) returns boolean language sql stable security definer set search_path=public as $$
select exists(select 1 from shop_members where shop_id=s and user_id=auth.uid() and (not owner_only or role='owner'))
 or exists(select 1 from profiles where id=auth.uid() and is_super_admin) $$;
create function is_customer(s uuid) returns boolean language sql stable security definer set search_path=public as $$
select exists(select 1 from customers where shop_id=s and user_id=auth.uid()) $$;

do $$ declare t text; begin foreach t in array array['profiles','barber_shops','shop_members','customers','qr_codes','rewards','visits','customer_rewards','reward_redemptions','activity_logs'] loop execute format('alter table %I enable row level security',t); end loop; end $$;
create policy own on profiles for select using(id=auth.uid());
create policy own_up on profiles for update using(id=auth.uid());
revoke update on profiles from anon, authenticated; grant update(full_name) on profiles to authenticated;
create policy r on barber_shops for select using(is_member(id) or is_customer(id));
create policy w on barber_shops for update using(is_member(id,true));
create policy r on shop_members for select using(user_id=auth.uid() or is_member(shop_id,true));
create policy r on customers for select using(user_id=auth.uid() or is_member(shop_id));
create policy r on qr_codes for select using(is_member(shop_id));
create policy r on rewards for select using(is_member(shop_id) or is_customer(shop_id));
create policy r on visits for select using(is_member(shop_id) or exists(select 1 from customers c where c.id=customer_id and c.user_id=auth.uid()));
create policy r on customer_rewards for select using(is_member(shop_id) or exists(select 1 from customers c where c.id=customer_id and c.user_id=auth.uid()));
create policy r on reward_redemptions for select using(is_member(shop_id));
create policy r on activity_logs for select using(is_member(shop_id,true));

-- All critical writes go through these functions.
create function join_shop(p_token uuid, p_name text) returns uuid language plpgsql security definer set search_path=public as $$
declare s uuid; c uuid; ph text;
begin
 select shop_id into s from qr_codes where token=p_token and active;
 if s is null then raise exception 'This QR code is no longer valid'; end if;
 select phone into ph from auth.users where id=auth.uid();
 if ph is null then raise exception 'Sign in with your phone first'; end if;
 insert into customers(shop_id,user_id,full_name,phone) values(s,auth.uid(),p_name,ph)
 on conflict(shop_id,user_id) do update set full_name=excluded.full_name returning id into c;
 return c;
end $$;

create function request_visit(p_token uuid) returns void language plpgsql security definer set search_path=public as $$
declare c customers;
begin
 select cu.* into c from customers cu join qr_codes q on q.shop_id=cu.shop_id where q.token=p_token and q.active and cu.user_id=auth.uid();
 if c.id is null then raise exception 'Register at this shop first'; end if;
 if exists(select 1 from visits where customer_id=c.id and confirmed_at>now()-interval '12 hours') then raise exception 'A visit was already recorded in the last 12 hours'; end if;
 insert into visits(shop_id,customer_id) values(c.shop_id,c.id) on conflict do nothing;
end $$;

create function confirm_visit(p_visit uuid) returns void language plpgsql security definer set search_path=public as $$
declare v visits; c customers; r rewards;
begin
 select * into v from visits where id=p_visit;
 if v.id is null or not is_member(v.shop_id) then raise exception 'Not allowed'; end if;
 select * into c from customers where id=v.customer_id for update;
 if c.user_id=auth.uid() then raise exception 'You cannot confirm your own visit'; end if;
 select * into v from visits where id=p_visit for update;
 if v.status<>'pending' then raise exception 'Already confirmed'; end if;
 if exists(select 1 from visits where customer_id=c.id and confirmed_at>now()-interval '12 hours') then raise exception 'Duplicate visit'; end if;
 select * into r from rewards where shop_id=v.shop_id and active;
 if r.id is null then raise exception 'Set up a reward first'; end if;
 update visits set status='confirmed',confirmed_by=auth.uid(),confirmed_at=now() where id=v.id;
 if c.progress+1>=r.threshold then
  insert into customer_rewards(shop_id,customer_id,reward_id,visit_id) values(v.shop_id,c.id,r.id,v.id);
  update customers set progress=0 where id=c.id;
 else update customers set progress=progress+1 where id=c.id; end if;
 insert into activity_logs(shop_id,actor,action,target) values(v.shop_id,auth.uid(),'visit_confirmed',v.id);
end $$;

create function redeem_reward(p_reward uuid) returns void language plpgsql security definer set search_path=public as $$
declare x customer_rewards;
begin
 select * into x from customer_rewards where id=p_reward for update;
 if x.id is null or not is_member(x.shop_id) then raise exception 'Not allowed'; end if;
 if x.redeemed_at is not null then raise exception 'Already redeemed'; end if;
 update customer_rewards set redeemed_at=now() where id=x.id;
 insert into reward_redemptions(shop_id,customer_reward_id,redeemed_by) values(x.shop_id,x.id,auth.uid());
 insert into activity_logs(shop_id,actor,action,target) values(x.shop_id,auth.uid(),'reward_redeemed',x.id);
end $$;
revoke execute on function join_shop, request_visit, confirm_visit, redeem_reward from public, anon;
grant execute on function join_shop, request_visit, confirm_visit, redeem_reward to authenticated;
