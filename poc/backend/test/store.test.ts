import { test } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { Store, APIError, type Device } from '../src/store.ts';
import { migrate } from '../src/db.ts';
import { PGliteDatabase } from '../src/pglite.ts';
import { createApp } from '../src/app.ts';
import { WebSocket } from 'ws';
async function setup(t:any){
  const db=new PGliteDatabase();
  t.after(()=>db.close());
  await migrate(db);
  let time=Date.now();const store=new Store(db,()=>time);
  const enroll=async(role:string,name:string)=>store.enroll(await store.enrollment(role,name));
  const helper=await enroll('helper','Юрій');const recipient=await enroll('recipient','Олена');
  const family=await store.createFamily(helper.device);const invite=await store.invite(helper.device,family.id);
  await store.claim(recipient.device,invite.token);
  return {store,db,helper,recipient,family,enroll,advance:(ms:number)=>{time+=ms;}};
}
const denied=(promise:Promise<any>,status:number)=>assert.rejects(promise,(e:any)=>e instanceof APIError&&e.status===status);

test('enrollment and invite are single use; additional helper needs owner confirmation',async t=>{
  const f=await setup(t);const token=await f.store.enrollment('helper','Ірина');
  const second=await f.store.enroll(token);await denied(f.store.enroll(token),403);
  const invitation=await f.store.invite(f.recipient.device,f.family.id);
  assert.equal((await f.store.previewInvite(second.device,invitation.token)).kind,'helper');
  await f.store.claim(second.device,invitation.token);
  await denied(f.store.claim(second.device,invitation.token),409);
  const request=await f.store.createRequest(f.recipient.device,f.family.id,randomUUID());
  await denied(f.store.accept(second.device,request.id),403);
  assert.equal((await f.store.snapshot(second.device)).families[0].requests.length,0);
  await f.store.membership(f.recipient.device,f.family.id,second.device.id,'confirm');
  const session=await f.store.accept(second.device,request.id);
  assert.equal(session.helper_id,second.device.id);
});

test('duplicate request and competing accepts resolve to one request and one session',async t=>{
  const f=await setup(t);const second=await f.enroll('helper','Ірина');
  const invitation=await f.store.invite(f.recipient.device,f.family.id);await f.store.claim(second.device,invitation.token);
  await f.store.membership(f.recipient.device,f.family.id,second.device.id,'confirm');
  const requests=await Promise.all(Array.from({length:10},()=>f.store.createRequest(f.recipient.device,f.family.id,randomUUID())));
  assert.equal(new Set(requests.map(r=>r.id)).size,1);
  const results=await Promise.allSettled([f.store.accept(f.helper.device,requests[0].id),f.store.accept(second.device,requests[0].id)]);
  assert.equal(results.filter(r=>r.status==='fulfilled').length,1);
  assert.equal((await f.db.query('SELECT * FROM sessions')).rows.length,1);
  await denied(f.store.createRequest(f.recipient.device,f.family.id,randomUUID()),409);
});

test('cancel and expiry cannot be accepted; idempotency persists after terminal state',async t=>{
  const f=await setup(t);const key=randomUUID();const r=await f.store.createRequest(f.recipient.device,f.family.id,key);
  await f.store.cancel(f.recipient.device,r.id);await denied(f.store.accept(f.helper.device,r.id),409);
  assert.equal((await f.store.createRequest(f.recipient.device,f.family.id,key)).state,'cancelled');
  const next=await f.store.createRequest(f.recipient.device,f.family.id,randomUUID());f.advance(60_001);
  await denied(f.store.accept(f.helper.device,next.id),409);
  assert.equal((await f.store.snapshot(f.recipient.device)).families[0].requests[0].state,'expired');
});

test('cross-family access is denied and revocation terminates active session',async t=>{
  const f=await setup(t);const other=await f.enroll('helper','Сторонній');
  const request=await f.store.createRequest(f.recipient.device,f.family.id,randomUUID());
  await denied(f.store.accept(other.device,request.id),403);
  const s=await f.store.accept(f.helper.device,request.id);
  await denied(f.store.session(other.device,s.id),403);
  await f.store.membership(f.recipient.device,f.family.id,f.helper.device.id,'revoke');
  await denied(f.store.session(f.helper.device,s.id),403);
  assert.equal((await f.db.query('SELECT state FROM sessions WHERE id=$1',[s.id])).rows[0].state,'ended');
});

test('restart ends old sessions; stale media transition cannot revive them; expired invitations disappear',async t=>{
  const f=await setup(t);const invitation=await f.store.invite(f.recipient.device,f.family.id);
  const request=await f.store.createRequest(f.recipient.device,f.family.id,randomUUID());
  const s=await f.store.accept(f.helper.device,request.id);await f.store.endAfterRestart();
  await f.store.markSession(s.id,'active');await denied(f.store.session(f.recipient.device,s.id),409);
  f.advance(600_001);await f.store.cleanup();
  await denied(f.store.previewInvite(f.helper.device,invitation.token),404);
});

test('HTTP API refuses invalid auth and joins enforce the winning helper',async t=>{
  const f=await setup(t);const app=createApp(f.store,{publicURL:'https://example.test'});
  await new Promise<void>(resolve=>app.server.listen(0,'127.0.0.1',resolve));
  t.after(()=>app.close());
  const port=(app.server.address() as any).port;const base=`http://127.0.0.1:${port}`;
  const call=async(path:string,credential:string,body?:object)=>fetch(base+path,{method:body?'POST':'GET',headers:{Authorization:`Bearer ${credential}`,'Content-Type':'application/json'},body:body?JSON.stringify(body):undefined});
  assert.equal((await call('/snapshot','invalid')).status,401);
  assert.equal((await call('/families/not-a-uuid/requests',f.recipient.token,{idempotencyKey:randomUUID()})).status,400);
  const request=await (await call(`/families/${f.family.id}/requests`,f.recipient.token,{idempotencyKey:randomUUID()})).json() as any;
  const s=await(await call(`/requests/${request.id}/accept`,f.helper.token,{})).json()as any;
  const [a,b]=await Promise.all([call(`/sessions/${s.id}/join`,f.recipient.token,{}),call(`/sessions/${s.id}/join`,f.helper.token,{})]);
  const recipient=await a.json()as any,helper=await b.json()as any;
  assert.equal(recipient.role,'recipient');assert.equal(helper.role,'helper');assert.notEqual(recipient.token,helper.token);
  assert.deepEqual(recipient.iceServers,[]);assert.equal(recipient.relayOnly,false);
  assert.deepEqual(helper.iceServers,[]);assert.equal(helper.relayOnly,false);
  const url=`ws://127.0.0.1:${port}/signal/${s.id}`;
  const join=(token:string)=>new Promise<WebSocket>((resolve,reject)=>{const ws=new WebSocket(url,{headers:{Authorization:`Bearer ${token}`}});ws.once('open',()=>resolve(ws));ws.once('error',reject);});
  const ws=await join(recipient.token);ws.on('message',()=>{});t.after(()=>ws.terminate());
  const ended=await call(`/sessions/${s.id}/end`,f.recipient.token,{});assert.equal(ended.status,200);
  assert.equal((await call(`/sessions/${s.id}/join`,f.helper.token,{})).status,409);
});

test('device revocation invalidates credentials and closes sessions',async t=>{
  const f=await setup(t);const request=await f.store.createRequest(f.recipient.device,f.family.id,randomUUID());
  const session=await f.store.accept(f.helper.device,request.id);
  await f.store.revokeDevice(f.helper.device);
  await denied(f.store.authenticate(f.helper.token),401);
  assert.equal((await f.db.query('SELECT state FROM sessions WHERE id=$1',[session.id])).rows[0].state,'ended');
});

test('snapshot revision grows on timeout and retention does not roll it back',async t=>{
  const f=await setup(t);await f.store.createRequest(f.recipient.device,f.family.id,randomUUID());
  const before=await f.store.snapshot(f.recipient.device);f.advance(60_001);
  const after=await f.store.snapshot(f.recipient.device);assert.ok(after.revision>before.revision);
  f.advance(8*86400_000);await f.store.cleanup();
  assert.ok((await f.store.snapshot(f.recipient.device)).revision>=after.revision);
  assert.equal((await f.db.query('SELECT * FROM events')).rows.length,0);
});

test('event channel delivers authoritative snapshots and notifications deduplicate request retries',async t=>{
  const f=await setup(t);let notifications=0;
  await f.store.pushToken(f.helper.device,'a'.repeat(64));
  const app=createApp(f.store,{publicURL:'https://example.test',push:{send:async()=>{notifications++;}}});
  await new Promise<void>(resolve=>app.server.listen(0,'127.0.0.1',resolve));t.after(()=>app.close());
  const port=(app.server.address() as any).port;
  const ws=new WebSocket(`ws://127.0.0.1:${port}/events`,{headers:{Authorization:`Bearer ${f.helper.token}`}});
  const snapshots:any[]=[];ws.on('message',data=>snapshots.push(JSON.parse(data.toString())));
  await new Promise<void>((resolve,reject)=>{ws.once('open',resolve);ws.once('error',reject);});t.after(()=>ws.terminate());
  const wait=async(predicate:()=>boolean)=>{const until=Date.now()+2000;while(!predicate()){if(Date.now()>until)throw new Error('Snapshot missing');await new Promise(r=>setTimeout(r,5));}};
  await wait(()=>snapshots.length>0);
  const initial=snapshots[0].revision,key=randomUUID();
  for(let i=0;i<2;i++){
    const response=await fetch(`http://127.0.0.1:${port}/families/${f.family.id}/requests`,{method:'POST',headers:{Authorization:`Bearer ${f.recipient.token}`,'Content-Type':'application/json'},body:JSON.stringify({idempotencyKey:key})});
    assert.equal(response.status,200);await response.json();
  }
  await wait(()=>snapshots.some(s=>s.revision>initial&&s.families[0]?.requests.length===1));
  assert.equal(notifications,1);
  const response=await fetch(`http://127.0.0.1:${port}/families/${f.family.id}/helpers/${f.helper.device.id}/revoke`,{method:'POST',headers:{Authorization:`Bearer ${f.recipient.token}`,'Content-Type':'application/json'},body:'{}'});
  assert.equal(response.status,200);
  await wait(()=>snapshots.some(s=>s.families.length===0));
});

test('a helper can decline once while another accepts; declined helper cannot accept',async t=>{
  const f=await setup(t);const second=await f.enroll('helper','Ірина');
  const invitation=await f.store.invite(f.recipient.device,f.family.id);await f.store.claim(second.device,invitation.token);
  await f.store.membership(f.recipient.device,f.family.id,second.device.id,'confirm');
  const request=await f.store.createRequest(f.recipient.device,f.family.id,randomUUID());
  await f.store.decline(f.helper.device,request.id);
  const revision=(await f.store.snapshot(f.recipient.device)).revision;
  await f.store.decline(f.helper.device,request.id);
  assert.equal((await f.store.snapshot(f.recipient.device)).revision,revision);
  assert.equal((await f.store.snapshot(f.recipient.device)).families[0].requests[0].state,'pending');
  assert.deepEqual((await f.store.snapshot(f.recipient.device)).families[0].requests[0].declinedBy,[f.helper.device.id]);
  await denied(f.store.accept(f.helper.device,request.id),409);
  assert.equal((await f.store.accept(second.device,request.id)).helper_id,second.device.id);
});

test('all confirmed helpers declining closes the request before expiry and allows a new request',async t=>{
  const f=await setup(t);const second=await f.enroll('helper','Марія');
  const invitation=await f.store.invite(f.recipient.device,f.family.id);await f.store.claim(second.device,invitation.token);
  await f.store.membership(f.recipient.device,f.family.id,second.device.id,'confirm');
  const unconfirmed=await f.enroll('helper','Ірина');
  const extraInvite=await f.store.invite(f.recipient.device,f.family.id);await f.store.claim(unconfirmed.device,extraInvite.token);
  const revoked=await f.enroll('helper','Андрій');
  const revokedInvite=await f.store.invite(f.recipient.device,f.family.id);await f.store.claim(revoked.device,revokedInvite.token);
  await f.store.membership(f.recipient.device,f.family.id,revoked.device.id,'confirm');
  await f.store.membership(f.recipient.device,f.family.id,revoked.device.id,'revoke');

  const key=randomUUID();const request=await f.store.createRequest(f.recipient.device,f.family.id,key);
  await f.store.decline(f.helper.device,request.id);
  assert.equal((await f.store.snapshot(f.recipient.device)).families[0].requests[0].state,'pending');
  await f.store.decline(second.device,request.id);
  const closed=(await f.store.snapshot(f.recipient.device)).families[0].requests[0];
  assert.equal(closed.state,'declined');
  assert.ok(new Date(closed.expires_at).getTime()>f.store.now());
  assert.deepEqual(new Set(closed.declinedBy),new Set([f.helper.device.id,second.device.id]));
  assert.equal((await f.db.query("SELECT 1 FROM events WHERE entity_id=$1 AND type='requestDeclined'",[request.id])).rows.length,2);
  await denied(f.store.accept(second.device,request.id),409);
  await denied(f.store.decline(second.device,request.id),409);
  assert.equal((await f.store.createRequest(f.recipient.device,f.family.id,key)).id,request.id);

  const next=await f.store.createRequest(f.recipient.device,f.family.id,randomUUID());
  assert.notEqual(next.id,request.id);
  assert.equal(next.state,'pending');
  assert.equal(next.newlyCreated,true);
});

test('decline enforces membership, expiry, cancellation and retention',async t=>{
  const f=await setup(t);const outsider=await f.enroll('helper','Сторонній');
  const second=await f.enroll('helper','Ірина');
  const invitation=await f.store.invite(f.recipient.device,f.family.id);await f.store.claim(second.device,invitation.token);
  await f.store.membership(f.recipient.device,f.family.id,second.device.id,'confirm');
  const request=await f.store.createRequest(f.recipient.device,f.family.id,randomUUID());
  await denied(f.store.decline(outsider.device,request.id),403);
  await denied(f.store.decline(f.recipient.device,request.id),403);
  await f.store.decline(f.helper.device,request.id);
  await f.store.cancel(f.recipient.device,request.id);
  assert.equal((await f.store.snapshot(f.recipient.device)).families[0].requests[0].state,'cancelled');
  await denied(f.store.decline(f.helper.device,request.id),409);
  const next=await f.store.createRequest(f.recipient.device,f.family.id,randomUUID());
  f.advance(60_001);await denied(f.store.decline(f.helper.device,next.id),409);
  f.advance(8*86400_000);await f.store.cleanup();
  assert.equal((await f.db.query('SELECT * FROM request_declines')).rows.length,0);
});

test('revoked declined helper is removed from visible count and HTTP decline uses device auth',async t=>{
  const f=await setup(t);const request=await f.store.createRequest(f.recipient.device,f.family.id,randomUUID());
  const app=createApp(f.store,{publicURL:'https://example.test'});
  await new Promise<void>(resolve=>app.server.listen(0,'127.0.0.1',resolve));t.after(()=>app.close());
  const base=`http://127.0.0.1:${(app.server.address() as any).port}`;
  const decline=(credential:string)=>fetch(`${base}/requests/${request.id}/decline`,{method:'POST',headers:{Authorization:`Bearer ${credential}`,'Content-Type':'application/json'},body:'{}'});
  assert.equal((await decline('invalid')).status,401);
  assert.equal((await decline(f.recipient.token)).status,403);
  assert.equal((await decline(f.helper.token)).status,200);
  assert.deepEqual((await f.store.snapshot(f.recipient.device)).families[0].requests[0].declinedBy,[f.helper.device.id]);
  await f.store.membership(f.recipient.device,f.family.id,f.helper.device.id,'revoke');
  assert.deepEqual((await f.store.snapshot(f.recipient.device)).families[0].requests[0].declinedBy,[]);
  assert.equal((await decline(f.helper.token)).status,403);
});

test('accepting is idempotent for the winner and refused for a late second helper',async t=>{
  const f=await setup(t);const second=await f.enroll('helper','Ірина');
  const invitation=await f.store.invite(f.recipient.device,f.family.id);await f.store.claim(second.device,invitation.token);
  await f.store.membership(f.recipient.device,f.family.id,second.device.id,'confirm');
  const request=await f.store.createRequest(f.recipient.device,f.family.id,randomUUID());
  const first=await f.store.accept(f.helper.device,request.id);
  const again=await f.store.accept(f.helper.device,request.id);
  assert.equal(again.id,first.id);
  await denied(f.store.accept(second.device,request.id),409);
  assert.equal((await f.db.query('SELECT * FROM sessions')).rows.length,1);
});
