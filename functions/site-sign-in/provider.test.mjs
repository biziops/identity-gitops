import test from 'node:test';
import assert from 'node:assert/strict';
import {selectProvider,chooseLogin} from './provider.mjs';

test('Lean route table and JS inputs agree on every combination',()=>{
  for (const mask of Array.from({length:16},(_,i)=>i)) {
    const [up,outage,healthy,denied]=[1,2,4,8].map(x=>!!(mask&x));
    assert.equal(selectProvider(up,outage,healthy,denied),
      denied ? '-' : up ? 'P' : outage && healthy ? 'F' : '-');
  }
});

test('a failure is distinct from a denial, wrong issuer, or wrong project',async t=>{
  const config={sources:{re8ch:{issuer:'https://primary.test'}},firebaseKey:'fixture',firebaseNumber:'123456'};
  let status=503, projectId='123456', calls=0;
  t.mock.method(globalThis,'fetch',async url=>{
    if(url.startsWith('https://primary.test/')) return Response.json({issuer:'https://other.test'},{status});
    calls++;
    return Response.json({projectId});
  });
  assert.equal(await chooseLogin(config),'F');
  projectId='123457';
  assert.equal(await chooseLogin(config),'-');
  for (status of [200,401,403,429]) assert.equal(await chooseLogin(config),'-');
  assert.equal(calls,2);
});
