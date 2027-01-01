// The two read endpoints of the bifurcate protocol (bifurcate docs/protocol/v0.md).
// They show the active organization only, and never return prices or credentials.
import {createHash} from 'node:crypto';

export const readScope='bifurcate.read';
export const readPaths={applications:'/oauth/bifurcate/applications',usage:'/oauth/bifurcate/usage'};
const dayMs=86400000;

export async function applications(call) {
  const rows=await call('my_oauth_applications');
  return {applications:rows.filter(a=>a.lifecycle==='active')
    .map(a=>({id:a.application_id,name:a.name,...(a.client_uri && {url:a.client_uri})}))};
}

// One whole UTC day, so that events of two days never overlap and a repeated read gives the same IDs.
export async function usage(call, now=Date.now()) {
  const end=Math.floor(now/dayMs)*dayMs;
  const periodStart=new Date(end-dayMs).toISOString(), periodEnd=new Date(end).toISOString();
  const [contexts,report]=await Promise.all([call('my_tenant_runtime_contexts'),
    call('bifurcate_resource_usage',{p_start:periodStart,p_end:periodEnd})]);
  const active=contexts.find(c=>c.is_active)?.tenant_ref;
  return {events:report.items.filter(x=>active && x.tenant_ref===active).map(x=>({
    eventId:createHash('sha256').update(JSON.stringify([x.tenant_ref,x.resource_ref,x.meter,x.measurement_unit,periodStart])).digest('base64url'),
    resourceRef:x.resource_ref,meter:x.meter,quantity:Number(x.quantity),unit:x.measurement_unit,periodStart,periodEnd}))};
}
