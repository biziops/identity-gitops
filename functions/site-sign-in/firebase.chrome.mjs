// Only called explicitly against the isolated Spark trial. Never log credentials or browser bodies.
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
export async function firebaseDrill({page,base,key,request,primary,registry,globalId,assertClean}) {
  const call = async (op,body) => {
    const r=await request('https://identitytoolkit.googleapis.com/v1/accounts:'+op+'?key='+encodeURIComponent(key),
      {method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body),redirect:'error',signal:AbortSignal.timeout(15000)});
    if (!r.ok) throw Error(op+' failed '+r.status);
    return r.json();
  };
  const email='bz-drill-'+randomUUID()+'@example.com',password=randomUUID()+'aA1!';
  const created=await call('signUp',{email,password,returnSecureToken:true});
  try {
    const click=name=>page.getByRole('button',{name}).click();
    async function login(){
      await page.getByLabel('邮箱').fill(email);
      await page.getByLabel('密码').fill(password);
      const response=page.waitForResponse(r=>r.url()===base+'/auth/callback/firebase');
      await click('登录 Firebase');
      const r=await response; if(r.status()>=400) console.log('callback', (await r.json()).error); return r.status();
    }
    const session=async()=>page.evaluate(async()=> (await fetch('/auth/session')).json());
    const start=()=>page.goto(base+'/auth/start?source=re8ch&return_to=/home');
    primary(503);
    await start();
    assert.equal(await login(),403); assert.equal((await page.locator('body').innerText()).includes('unlinked_firebase_account'),true);
    await page.waitForURL('**/callback/firebase');
    assert.equal((await session()).user,null);
    console.log('PASS unlinked cloud account refused');
    primary(200);
    await page.goto(base+'/auth/link');
    await click('关联 Firebase');
    assert.equal(await login(),303);
    await page.getByRole('button',{name:'确认绑定'}).waitFor();
    assert.deepEqual(await page.locator('code').allTextContents(),['UUID-001',created.localId]);
    await click('确认绑定');
    assert.ok((await page.getByRole('status').innerText()).includes(globalId));
    console.log('PASS explicit third-provider link retained original Global ID');
    await start();
    assert.equal((await session()).user.source,'re8ch');
    primary(503);
    await start();
    const post=await page.context().request.post(base+'/auth/callback/firebase',{ignoreHTTPSErrors:true,headers:{Origin:base},form:{state:'wrong',idToken:'bad'}});
    assert.equal(post.status(),403);
    assert.equal(await login(),303);
    await page.waitForURL(base+'/home');
    const backup=(await session()).user;
    assert.equal(backup.source,'firebase');
    assert.equal(backup.subject,created.localId);
    assert.equal(backup.globalId,globalId);
    console.log('PASS outage -> Firebase cloud password, Google signature and account lookup, same Global ID');
    registry(true);
    assert.equal((await page.request.get(base+'/auth/session',{ignoreHTTPSErrors:true})).status(),503);
    registry(false);
    primary(403);
    assert.equal((await start()).status(),503);
    primary(200);
    assert.equal((await session()).user.source,'firebase');
    await start();
    const back=(await session()).user;
    assert.equal(back.source,'re8ch');
    assert.equal(back.globalId,globalId);
    assertClean();
    console.log('PASS registry failure closed, no fallback on denial, session preserved, new login returned to primary');
  } finally {
    await call('delete',{idToken:created.idToken});
    console.log('PASS temporary Firebase account deleted');
  }
}
