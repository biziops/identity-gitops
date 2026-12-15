-- Disposable PostgreSQL only. The two fixture rows stand in for GoTrue-created
-- subjects. The transaction never promotes a contact or confirms an identity.
begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('a1a1a1a1-1111-4111-8111-111111111111',null,null),
 ('b2b2b2b2-2222-4222-8222-222222222222',null,null);
insert into auth.sessions(id,user_id) values
 ('aaaa1111-1111-4111-8111-111111111111','a1a1a1a1-1111-4111-8111-111111111111'),
 ('bbbb2222-2222-4222-8222-222222222222','b2b2b2b2-2222-4222-8222-222222222222');
insert into auth.refresh_tokens(session_id,revoked) values
 ('aaaa1111-1111-4111-8111-111111111111',false),
 ('bbbb2222-2222-4222-8222-222222222222',false);
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"a1a1a1a1-1111-4111-8111-111111111111","session_id":"aaaa1111-1111-4111-8111-111111111111"}',true);
do $$ begin
  if api.my_unverified_email() <> '{"email":null,"verified":false}'::jsonb then raise exception 'initial address'; end if;
  perform api.set_my_unverified_email('Optional@example.invalid');
  if api.my_unverified_email() <> '{"email":"optional@example.invalid","verified":false}'::jsonb then raise exception 'missing address'; end if;
  begin
    perform api.set_my_unverified_email('bad address');
    raise exception 'invalid address accepted';
  exception when invalid_parameter_value then null; end;
end $$;
reset role;
do $$ begin
  if exists(select from core.pending_contact_verifications where user_id=api.current_user_id())
     or api.email_hook_authorization(api.current_user_id(),'optional@example.invalid','email_change')
     or api.email_hook_authorization(api.current_user_id(),'optional@example.invalid','recovery')
     or api.email_hook_authorization(api.current_user_id(),'optional@example.invalid','magiclink')
     or has_function_privilege('anon','api.set_my_unverified_email(text)','execute')
     or has_function_privilege('anon','api.my_unverified_email()','execute')
  then raise exception 'unexpected optional address authority'; end if;
end $$;
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"b2b2b2b2-2222-4222-8222-222222222222","session_id":"bbbb2222-2222-4222-8222-222222222222"}',true);
do $$ begin
  if api.my_unverified_email()->>'email' is not null then raise exception 'cross-subject read';end if;
  perform api.set_my_unverified_email('optional@example.invalid');
  perform api.set_my_unverified_email('different@example.invalid');
  if api.my_unverified_email()->>'email' is distinct from 'different@example.invalid' then raise exception 'update failed'; end if;
  perform api.set_my_unverified_email(null);
  if api.my_unverified_email()->>'email' is not null then raise exception 'clear failed';end if;
end $$;
select set_config('request.jwt.claims','{"sub":"a1a1a1a1-1111-4111-8111-111111111111","session_id":"bbbb2222-2222-4222-8222-222222222222"}',true);
do $$ begin
  perform api.set_my_unverified_email(null);
  raise exception 'foreign session accepted';
exception when invalid_authorization_specification then null; end $$;
select set_config('request.jwt.claims','{"sub":"a1a1a1a1-1111-4111-8111-111111111111","session_id":"aaaa1111-1111-4111-8111-111111111111"}',true);
do $$ begin
  if api.my_unverified_email()->>'email' is distinct from 'optional@example.invalid' then raise exception 'cross-subject mutation'; end if;
end $$;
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
