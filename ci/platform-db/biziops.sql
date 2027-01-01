create table billing.accounts(id uuid primary key,owner_kind text,owner_ref text,balance bigint,created_at timestamptz);
create table billing.purchase_rates(currency text,effective_at timestamptz);
insert into billing.accounts values (gen_random_uuid(),'personal','00000000-0000-4000-8000-000000000001',42,now());
