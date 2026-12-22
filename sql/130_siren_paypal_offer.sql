begin;
-- RE8CH Billing, product PROD-6XB645962B158553X. Approval and paid events
-- remain separate prerequisites for access.
insert into payment.software_contract_offers
 (provider,provider_plan,service,plan,amount_minor,currency,period_months)
values
 ('paypal','P-13532321JF201520ENMVQ4GQ','siren-observer/observability.v1','siren-monthly-v1',900,'USD',1);
commit;
