-- Executed by the customer read authority. No wallet creation, pricing writes or settlement.
BEGIN READ ONLY;
SET LOCAL statement_timeout = '5s';
SET LOCAL TIME ZONE 'UTC';
SELECT json_build_object(
  'operation',u.operation_id,'request',u.request_id,'issuer',u.issuer,
  'tenant',u.tenant,'provider',u.owner_org,'binding',u.binding_ref,'revision',u.revision_ref,
  'service',u.service_ref,'payer',a.owner_ref,'wallet',a.id,'subscription',s.id,
  'price',p.id,'rate',r.id,'meter',u.meter_code,'quantity',u.quantity,
  'start',u.observed_at,'end',u.observed_at + interval '1 microsecond')
FROM eighti.delegated_read_usage u
JOIN eighti.operations o ON o.operation_id=u.operation_id AND o.tenant=u.tenant
JOIN eighti.active_read_grants g ON (g.tenant,g.owner_org,g.binding_ref,g.revision_ref)=
  (u.tenant,u.owner_org,u.binding_ref,u.revision_ref)
JOIN billing.services v ON v.service_ref=u.service_ref AND v.owner_tenant_ref=u.owner_org
JOIN billing.subscriptions s ON s.service_ref=v.service_ref AND s.consumer_tenant_ref='re8ch'
JOIN billing.accounts a ON a.id=s.account_id AND a.owner_kind='organization'
  AND a.owner_ref=s.consumer_tenant_ref AND a.unit='CREDITS'
JOIN LATERAL (SELECT * FROM billing.price_versions WHERE service_ref=v.service_ref
  AND effective_at<=u.observed_at ORDER BY effective_at DESC LIMIT 1) p ON true
JOIN billing.price_components c ON c.price_version_id=p.id AND c.meter_code=u.meter_code
JOIN LATERAL (SELECT * FROM billing.purchase_rates WHERE currency='CNY'
  AND effective_at<=u.observed_at ORDER BY effective_at DESC LIMIT 1) r ON true
WHERE current_database()='re8ch_billing'
  AND u.issuer='https://tools.service.re8ch.com/invocation' AND s.status='active' AND s.starts_at<=u.observed_at
  AND (s.ends_at IS NULL OR s.ends_at>now()) AND u.observed_at<=now()
  AND EXISTS (SELECT FROM billing.entitlements e WHERE e.subscription_id=s.id
    AND e.service_ref=s.service_ref AND e.status='active' AND e.starts_at<=o.created_at
    AND (e.ends_at IS NULL OR e.ends_at>now()))
  AND u.owner_org='8iops' AND u.tenant='8iops' AND g.audience='https://eighti.service.re8ch.com'
  AND v.lifecycle='published' AND v.provider_healthy
  AND o.state='Completed' AND o.status=200 AND o.method='GET' AND o.finished_at IS NOT NULL
  AND o.created_at>=s.starts_at AND o.finished_at>=o.created_at AND o.finished_at<=now()
  AND ((u.service_ref='8iops/agent-runtime.v1' AND o.path='/v1/agents'
       AND g.tool_ref='tool://8iops/agent-directory' AND g.scope='agents.read')
    OR (u.service_ref='8iops/tool-catalog.v1' AND o.path='/v1/catalog'
       AND g.tool_ref='tool://8iops/tool-catalog' AND g.scope='catalog.read'))
  AND p.currency='CNY' AND p.fixed_amount_minor IS NULL
  AND p.source_ref='catalog/'||u.service_ref||'/successful-call-v1'
  AND u.meter_code='successful_calls' AND u.quantity=1
  AND c.amount_minor=1 AND c.bundle_quantity=1 AND r.credits_numerator=r.minor_denominator
  AND r.credits_numerator>0
ORDER BY u.service_ref LIMIT 3;
ROLLBACK;
