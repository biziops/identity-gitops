-- Disposable PostgreSQL only. The two fixture rows stand in for GoTrue-created
-- subjects. The transaction never promotes a contact or confirms an identity.
begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('a1a1a1a1-1111-4111-8111-111111111111',null,null),
 ('b2b2b2b2-2222-4222-8222-222222222222',null,null);
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"a1a1a1a1-1111-4111-8111-111111111111"}',true);
select api.begin_contact_verification('Optional@Example.Invalid');
select set_config('request.jwt.claims','{"sub":"b2b2b2b2-2222-4222-8222-222222222222"}',true);
select api.begin_contact_verification('optional@example.invalid');
reset role;
do $$
declare
  a uuid := 'a1a1a1a1-1111-4111-8111-111111111111';
  b uuid := 'b2b2b2b2-2222-4222-8222-222222222222';
  address text := 'optional@example.invalid';
  action text;
begin
  if (select count(*) from core.user_profiles where user_id in (a,b)) <> 2
     or (select count(*) from core.pending_contact_verifications
         where user_id in (a,b) and email=address and expires_at>now()) <> 2 then
    raise exception 'UID profiles must allow non-exclusive pending contacts';
  end if;
  if exists(select 1 from auth.users where id in (a,b)
            and (email is not null or email_confirmed_at is not null))
     or exists(select 1 from core.verified_contacts where user_id in (a,b)) then
    raise exception 'pending contact affected login or verification state';
  end if;
  if not api.email_hook_authorization(a,address,'email_change')
     or api.email_hook_authorization(a,'different@example.invalid','email_change') then
    raise exception 'challenge not scoped to pending recipient';
  end if;
  foreach action in array array['magiclink','email','recovery','email_otp'] loop
    if api.email_hook_authorization(a,address,action) then
      raise exception 'pending address authorized for login or recovery';
    end if;
  end loop;
  update core.pending_contact_verifications set expires_at=now()-interval '1 second' where user_id=a;
  if api.email_hook_authorization(a,address,'email_change')
     or not api.email_hook_authorization(b,address,'email_change') then
    raise exception 'challenge lifetime or subject isolation failed';
  end if;
end $$;
rollback;
