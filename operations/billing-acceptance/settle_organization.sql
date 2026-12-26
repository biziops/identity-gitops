-- Non-cash experiment allocation to the organization, never a personal wallet.
-- Match both independently attested provider proofs from #490.
\set ON_ERROR_STOP on
BEGIN TRANSACTION ISOLATION LEVEL SERIALIZABLE;
SET LOCAL ROLE re8ch_billing_owner;
SET LOCAL search_path = pg_catalog,pg_temp;
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '15s';
SET LOCAL timezone = 'UTC';

DO $pair$
DECLARE

  source CONSTANT text := 're8ch:8i-read-acceptance-v1:';
  services CONSTANT text[] := ARRAY['8iops/agent-runtime.v1','8iops/tool-catalog.v1'];
  service text;
  event billing.usage_events;
  issuer uuid;
  payer uuid;
  opening bigint;
  price uuid;
  rate uuid;
  receipt jsonb;
  payout uuid;
BEGIN
  IF current_database() <> 're8ch_billing' OR current_user <> 're8ch_billing_owner' OR pg_is_in_recovery() THEN
    RAISE EXCEPTION 'unexpected target';
  END IF;
  SELECT id INTO STRICT issuer FROM billing.accounts WHERE owner_kind='system' AND owner_ref='issuance' AND unit='CREDITS';
  opening:=billing.gnc_balance(issuer);
  PERFORM pg_advisory_xact_lock(hashtextextended('biziops-gnucash-book',0));
  IF EXISTS (SELECT FROM billing.gnc_transfer_refs WHERE source_ref=source||'funding') THEN
    RAISE EXCEPTION 'sponsorship already consumed';
  END IF;
  FOREACH service IN ARRAY services LOOP
    SELECT * INTO STRICT event FROM billing.usage_events e
    WHERE e.event_id=source||service AND e.service_ref=service
      AND e.source_kind='platform_gateway' AND e.meter_code='successful_calls'
      AND e.quantity=1 AND e.period_end=e.period_start+interval '1 microsecond'
      AND e.period_end<=now() AND e.received_at>=e.period_end AND e.settled_at IS NULL
      AND e.settlement_attempted_at IS NULL AND e.settlement_error IS NULL
    FOR UPDATE;
    IF event.evidence_sha256 IS DISTINCT FROM (CASE service
      WHEN '8iops/agent-runtime.v1' THEN 'fe23441731f13e1b9b19a7e356d53f9186c30f08de9a031cae8038748716984f'
      WHEN '8iops/tool-catalog.v1' THEN '7e8a0ece0c561f9cf9ea65cd56838b990525f087bd2b848121c5c389bd8f5ec0'
    END) THEN RAISE EXCEPTION 'receipt mismatch'; END IF;
    SELECT p.id,r.id INTO STRICT price,rate
    FROM billing.subscriptions s
    JOIN billing.eighti_subscription_intents i ON i.subscription_id=s.id
      AND i.service_ref=s.service_ref AND i.account_id=s.account_id
    JOIN billing.accounts b ON b.id=s.account_id AND b.owner_ref='re8ch'
      AND b.owner_kind='organization' AND b.unit='CREDITS'
    JOIN billing.services v ON v.service_ref=s.service_ref AND v.owner_tenant_ref='8iops'
      AND v.lifecycle='published' AND v.provider_healthy AND v.pricing_mode='metered'
    JOIN LATERAL (SELECT * FROM billing.price_versions WHERE service_ref=s.service_ref
       AND effective_at<=event.period_start ORDER BY effective_at DESC LIMIT 1) p ON true
    JOIN billing.price_components c ON c.price_version_id=p.id AND c.meter_code=event.meter_code
    JOIN LATERAL (SELECT * FROM billing.purchase_rates WHERE currency='CNY'
       AND effective_at<=event.period_start ORDER BY effective_at DESC LIMIT 1) r ON true
    WHERE s.account_id=event.account_id AND s.service_ref=service AND s.consumer_tenant_ref='re8ch'
      AND s.status='active' AND s.starts_at<=event.period_start AND (s.ends_at IS NULL OR s.ends_at>now())
      AND EXISTS (SELECT FROM billing.entitlements t WHERE t.subscription_id=s.id
        AND t.service_ref=s.service_ref AND t.status='active' AND t.starts_at<=event.period_start
        AND (t.ends_at IS NULL OR t.ends_at>now()))
      AND p.id=i.price_version_id AND p.currency='CNY' AND p.fixed_amount_minor IS NULL
      AND p.source_ref='catalog/'||service||'/successful-call-v1'
      AND c.amount_minor=1 AND c.bundle_quantity=1 AND c.display_unit='call'
      AND r.credits_numerator=r.minor_denominator AND r.credits_numerator>0
      FOR SHARE OF s,i,b,v,c;
    IF EXISTS (SELECT FROM billing.gnc_transfer_refs
                  WHERE source_ref IN ('usage:'||event.event_id||':provider','usage:'||event.event_id||':platform'))
    THEN RAISE EXCEPTION 'duplicate settlement'; END IF;
    IF payer IS NULL THEN
      payer:=event.account_id;
      IF billing.gnc_balance(payer) IS DISTINCT FROM 0::bigint THEN RAISE EXCEPTION 'payer changed'; END IF;
      payout:=billing.gnc_post('adjustment',source||'funding',issuer,payer,100);
      IF billing.gnc_transfer_valid(payout) IS NOT TRUE
        THEN RAISE EXCEPTION 'invalid grant'; END IF;
    ELSIF payer<>event.account_id THEN RAISE EXCEPTION 'conflicting payer'; END IF;
    INSERT INTO billing.usage_ratings VALUES
      (event.event_id,service,price,event.meter_code,1,1,1,1,'rated',now());
    receipt:=billing.allocate_revenue('usage:'||event.event_id,service,payer,1,now());
    payout:=(receipt->>'providerTransferId')::uuid;
    IF billing.gnc_transfer_valid(payout) IS NOT TRUE OR (receipt->>'providerCredits')::bigint IS DISTINCT FROM 1
      OR (receipt->>'platformCredits')::bigint IS DISTINCT FROM 0 THEN
      RAISE EXCEPTION 'unexpected allocation';
    END IF;
    INSERT INTO billing.usage_charges VALUES(event.event_id,price,rate,1,1,payout,now());
    UPDATE billing.usage_ratings SET status='settled' WHERE event_id=event.event_id;
    UPDATE billing.usage_events SET settled_at=now(),settlement_attempted_at=now()
      WHERE event_id=event.event_id;
  END LOOP;
  IF billing.gnc_balance(payer) IS DISTINCT FROM 98::bigint
     OR billing.gnc_balance(issuer) IS DISTINCT FROM opening-100
     OR (SELECT count(*) FROM bifurcate_metering.service_postings
         WHERE org='8iops' AND ref=ANY(services) AND posted=now() AND gross=1 AND fee=0 AND refund=0)<>2
  THEN RAISE EXCEPTION 'unreconciled pair'; END IF;
  RAISE NOTICE 'verified 100 issued, 2 settled, 98 available';
END
$pair$;
\if :{?apply}
\else
\set apply false
\endif
\if :apply
COMMIT;
\else
ROLLBACK;
\endif
