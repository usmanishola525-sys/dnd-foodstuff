-- DND Foodstuff order intake and owner order management
-- Run once in the Supabase SQL Editor for project palatmcjvrgtkgtmdkdo.
create table if not exists public.orders (
  id uuid primary key default gen_random_uuid(),
  customer_name text not null check (char_length(customer_name) between 2 and 120),
  customer_phone text not null check (char_length(customer_phone) between 7 and 30),
  delivery_address text not null check (char_length(delivery_address) between 3 and 1000),
  payment_method text not null check (payment_method in ('Bank transfer','Cash on delivery')),
  items jsonb not null check (jsonb_typeof(items) = 'array' and jsonb_array_length(items) between 1 and 30),
  status text not null default 'pending' check (status in ('pending','confirmed','processing','ready','completed','cancelled')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.orders enable row level security;
drop policy if exists "DND admins can read orders" on public.orders;
create policy "DND admins can read orders" on public.orders
for select to authenticated
using (exists (select 1 from public.admin_users a where a.user_id = auth.uid()));
drop policy if exists "DND admins can update orders" on public.orders;
create policy "DND admins can update orders" on public.orders
for update to authenticated
using (exists (select 1 from public.admin_users a where a.user_id = auth.uid()))
with check (exists (select 1 from public.admin_users a where a.user_id = auth.uid()));
revoke all on public.orders from anon, authenticated;
grant select, update on public.orders to authenticated;

create or replace function public.submit_customer_order(
  p_customer_name text,
  p_customer_phone text,
  p_delivery_address text,
  p_payment_method text,
  p_items jsonb
) returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare new_order_id uuid;
begin
  if p_customer_name is null or char_length(trim(p_customer_name)) not between 2 and 120 then
    raise exception 'Please enter a valid customer name';
  end if;
  if p_customer_phone is null or char_length(trim(p_customer_phone)) not between 7 and 30 then
    raise exception 'Please enter a valid phone number';
  end if;
  if p_delivery_address is null or char_length(trim(p_delivery_address)) not between 3 and 1000 then
    raise exception 'Please enter a delivery address or pickup preference';
  end if;
  if p_payment_method not in ('Bank transfer','Cash on delivery') then
    raise exception 'Unsupported payment method';
  end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array'
     or jsonb_array_length(p_items) not between 1 and 30 then
    raise exception 'Your basket is empty or invalid';
  end if;
  if exists (
    select 1 from jsonb_array_elements(p_items) item
    where coalesce(item->>'name','') = ''
       or length(item->>'name') > 120
       or coalesce((item->>'quantity')::integer,0) not between 1 and 999
  ) then
    raise exception 'One or more basket items are invalid';
  end if;
  insert into public.orders(customer_name,customer_phone,delivery_address,payment_method,items)
  values(trim(p_customer_name),trim(p_customer_phone),trim(p_delivery_address),p_payment_method,p_items)
  returning id into new_order_id;
  return new_order_id;
end;
$$;
revoke all on function public.submit_customer_order(text,text,text,text,jsonb) from public;
grant execute on function public.submit_customer_order(text,text,text,text,jsonb) to anon, authenticated;
