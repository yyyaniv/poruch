import { createHash, randomBytes, randomUUID } from 'node:crypto';
import type { Database, Query } from './db.ts';
export type Device = { id: string; name: string; role: 'recipient' | 'helper' };
export class APIError extends Error { constructor(public status: number, message: string) { super(message); } }
export const hash = (token: string) => createHash('sha256').update(token).digest('hex');
const secret = () => randomBytes(32).toString('hex');
const first = async (q: Query, sql: string, params: any[] = []) => (await q.query(sql, params)).rows[0];
const must = (value: any, status = 403, message = 'Access denied') => { if (!value) throw new APIError(status, message); return value; };
export class Store {
  constructor(public db: Database, public now = Date.now) {}
  private date(offset = 0) { return new Date(this.now() + offset); }
  private async mutation<T>(fn: (q: Query) => Promise<T>): Promise<T> {
    return this.db.transaction(async q => {
      await q.query('SELECT id FROM mutation_lock WHERE id=1 FOR UPDATE');
      const expired = (await q.query("UPDATE requests SET state='expired' WHERE state='pending' AND expires_at <= $1 RETURNING id,family_id", [this.date()])).rows;
      for (const request of expired) await this.event(q,request.family_id,'requestExpired',request.id);
      return fn(q);
    });
  }
  async enrollment(role: string, name: string) {
    must(['recipient','helper'].includes(role) && name.trim().length > 0 && name.length <= 80, 400, 'Invalid role or name');
    const token = secret();
    await this.db.query('INSERT INTO enrollments VALUES ($1,$2,$3,$4)', [hash(token),role,name.trim(),this.date(600_000)]);
    return token;
  }
  async enroll(token: string): Promise<{device: Device; token: string}> {
    return this.mutation(async q => {
      const entry = must(await first(q,'DELETE FROM enrollments WHERE token_hash=$1 AND expires_at > $2 RETURNING *',[hash(token),this.date()]),403,'Enrollment expired or already used');
      const device: Device = { id: randomUUID(), name: entry.name, role: entry.role };
      const credential = secret();
      await q.query('INSERT INTO devices(id,name,role,token_hash) VALUES($1,$2,$3,$4)',[device.id,device.name,device.role,hash(credential)]);
      return { device, token: credential };
    });
  }
  async authenticate(token: string): Promise<Device> {
    return must(await first(this.db,'SELECT id,name,role FROM devices WHERE token_hash=$1 AND revoked_at IS NULL',[hash(token)]),401,'Invalid device credential');
  }
  private async active(q: Query, d: Device) { must(await first(q,'SELECT id FROM devices WHERE id=$1 AND revoked_at IS NULL',[d.id])); }
  private async access(q: Query, d: Device, familyId: string, owner = false) {
    await this.active(q,d);
    const family = must(await first(q,'SELECT * FROM families WHERE id=$1',[familyId]),404,'Family unavailable');
    if (family.owner_id === d.id) return family;
    must(!owner);
    if (!family.owner_id && family.creator_id === d.id) return family;
    must(await first(q,'SELECT 1 FROM memberships WHERE family_id=$1 AND helper_id=$2 AND confirmed=true AND revoked_at IS NULL',[familyId,d.id]));
    return family;
  }
  private async event(q: Query, family: string, type: string, entity: string | null = null) {
    await q.query('INSERT INTO events(family_id,type,entity_id,created_at) VALUES($1,$2,$3,$4)',[family,type,entity,this.date()]);
    await q.query('UPDATE mutation_lock SET revision=revision+1 WHERE id=1');
  }
  async createFamily(d: Device) {
    return this.mutation(async q => {
      await this.active(q,d); must(d.role==='helper');
      const existing = await first(q,'SELECT * FROM families WHERE creator_id=$1 AND owner_id IS NULL',[d.id]);
      if (existing) return existing;
      const id = randomUUID();
      await q.query('INSERT INTO families(id,creator_id) VALUES($1,$2)',[id,d.id]);
      await q.query('INSERT INTO memberships(family_id,helper_id) VALUES($1,$2)',[id,d.id]);
      await this.event(q,id,'familyCreated',id);
      return first(q,'SELECT * FROM families WHERE id=$1',[id]);
    });
  }
  async invite(d: Device, familyId: string) {
    return this.mutation(async q => {
      const family = await this.access(q,d,familyId);
      must(family.owner_id === d.id || (!family.owner_id && family.creator_id===d.id));
      const token = secret(); const expiresAt = this.date(600_000);
      await q.query('INSERT INTO invites(token_hash,family_id,kind,expires_at) VALUES($1,$2,$3,$4)',[hash(token),familyId,family.owner_id?'helper':'recipient',expiresAt]);
      return { token, expiresAt, familyId };
    });
  }
  async previewInvite(d: Device, token: string) {
    const invite = must(await first(this.db,'SELECT i.family_id, i.kind, i.expires_at, d.name AS helper_name FROM invites i JOIN families f ON f.id=i.family_id JOIN devices d ON d.id=f.creator_id WHERE i.token_hash=$1 AND i.used_at IS NULL AND i.expires_at>$2',[hash(token),this.date()]),404,'Invite unavailable');
    must(invite.kind===d.role,403,'Invite is for another role');
    return invite;
  }
  async claim(d: Device, token: string) {
    return this.mutation(async q => {
      await this.active(q,d);
      const invite = must(await first(q,'SELECT * FROM invites WHERE token_hash=$1 AND used_at IS NULL AND expires_at>$2',[hash(token),this.date()]),409,'Invite expired or already used');
      must(invite.kind===d.role);
      const family = must(await first(q,'SELECT * FROM families WHERE id=$1',[invite.family_id]));
      if (d.role==='recipient') {
        must(!family.owner_id,409,'Family already linked');
        must(!await first(q,'SELECT 1 FROM families WHERE owner_id=$1',[d.id]),409,'Recipient already linked');
        await q.query('UPDATE families SET owner_id=$1 WHERE id=$2',[d.id,family.id]);
        await q.query('UPDATE memberships SET confirmed=true WHERE family_id=$1 AND helper_id=$2',[family.id,family.creator_id]);
      } else {
        must(family.owner_id && family.creator_id!==d.id);
        const member = await first(q,'SELECT * FROM memberships WHERE family_id=$1 AND helper_id=$2',[family.id,d.id]);
        must(!member || member.revoked_at,409,'Membership already exists');
        await q.query('INSERT INTO memberships(family_id,helper_id) VALUES($1,$2) ON CONFLICT(family_id,helper_id) DO UPDATE SET confirmed=false,revoked_at=NULL',[family.id,d.id]);
      }
      await q.query('UPDATE invites SET used_at=$1 WHERE token_hash=$2',[this.date(),hash(token)]);
      await this.event(q,family.id,'membershipChanged',d.id);
      return { familyId: family.id, confirmed: d.role==='recipient' };
    });
  }
  async membership(d: Device, familyId: string, helperId: string, action: 'confirm'|'revoke') {
    return this.mutation(async q => {
      if (action==='revoke' && helperId===d.id) await this.access(q,d,familyId);
      else await this.access(q,d,familyId,true);
      must(await first(q,'SELECT 1 FROM memberships WHERE family_id=$1 AND helper_id=$2',[familyId,helperId]),404,'Helper unavailable');
      if (action==='confirm') await q.query('UPDATE memberships SET confirmed=true WHERE family_id=$1 AND helper_id=$2 AND revoked_at IS NULL',[familyId,helperId]);
      else {
        await q.query('UPDATE memberships SET revoked_at=$1 WHERE family_id=$2 AND helper_id=$3',[this.date(),familyId,helperId]);
        await q.query("UPDATE sessions SET state='ended',ended_at=$1 WHERE family_id=$2 AND helper_id=$3 AND ended_at IS NULL",[this.date(),familyId,helperId]);
      }
      await this.event(q,familyId,'membershipChanged',helperId);
      return { ok: true };
    });
  }
  async createRequest(d: Device, familyId: string, key: string) {
    return this.mutation(async q => {
      await this.access(q,d,familyId,true);
      const prior = await first(q,'SELECT * FROM requests WHERE recipient_id=$1 AND idempotency_key=$2',[d.id,key]);
      if (prior) return {...prior,newlyCreated:false};
      must(!await first(q,'SELECT 1 FROM sessions WHERE recipient_id=$1 AND ended_at IS NULL',[d.id]),409,'Session already active');
      const pending = await first(q,"SELECT * FROM requests WHERE recipient_id=$1 AND state='pending'",[d.id]);
      if (pending) return {...pending,newlyCreated:false};
      const id=randomUUID();
      await q.query("INSERT INTO requests(id,family_id,recipient_id,state,idempotency_key,expires_at) VALUES($1,$2,$3,'pending',$4,$5)",[id,familyId,d.id,key,this.date(60_000)]);
      await this.event(q,familyId,'requestCreated',id);
      return {...await first(q,'SELECT * FROM requests WHERE id=$1',[id]),newlyCreated:true};
    });
  }
  async cancel(d: Device, id: string) {
    return this.mutation(async q => {
      const request = must(await first(q,'SELECT * FROM requests WHERE id=$1',[id]),404,'Request unavailable');
      await this.access(q,d,request.family_id,true);
      must(request.state!=='accepted',409,'Request already accepted; end session instead');
      await q.query("UPDATE requests SET state='cancelled' WHERE id=$1 AND state='pending'",[id]);
      await this.event(q,request.family_id,'requestChanged',id);
      return { ok:true };
    });
  }
  async accept(d: Device, id: string) {
    return this.mutation(async q => {
      const request = must(await first(q,'SELECT * FROM requests WHERE id=$1',[id]),404,'Request unavailable');
      await this.access(q,d,request.family_id); must(d.role==='helper');
      if (request.state==='accepted' && request.accepted_by===d.id) return first(q,'SELECT * FROM sessions WHERE request_id=$1',[id]);
      must(request.state==='pending' && new Date(request.expires_at).getTime()>this.now(),409,'Request no longer pending');
      must(!await first(q,'SELECT 1 FROM request_declines WHERE request_id=$1 AND helper_id=$2',[id,d.id]),409,'Helper declined');
      const sessionId = randomUUID();
      await q.query("UPDATE requests SET state='accepted',accepted_by=$1 WHERE id=$2",[d.id,id]);
      await q.query("INSERT INTO sessions(id,request_id,family_id,recipient_id,helper_id,state,expires_at) VALUES($1,$2,$3,$4,$5,'awaitingRecipient',$6)",[sessionId,id,request.family_id,request.recipient_id,d.id,this.date(30*60_000)]);
      await this.event(q,request.family_id,'requestAccepted',id);
      return first(q,'SELECT * FROM sessions WHERE id=$1',[sessionId]);
    });
  }
  async decline(d: Device, id: string) {
    return this.mutation(async q => {
      const request = must(await first(q,'SELECT * FROM requests WHERE id=$1',[id]),404,'Request unavailable');
      await this.access(q,d,request.family_id); must(d.role==='helper');
      must(request.state==='pending' && new Date(request.expires_at).getTime()>this.now(),409,'Request no longer pending');
      const decline = await first(q,`INSERT INTO request_declines(request_id,helper_id) VALUES($1,$2)
        ON CONFLICT DO NOTHING RETURNING helper_id`,[id,d.id]);
      const closed = await first(q,`UPDATE requests SET state='declined' WHERE id=$1 AND NOT EXISTS (
        SELECT 1 FROM memberships m JOIN devices d ON d.id=m.helper_id
        WHERE m.family_id=$2 AND m.confirmed=true AND m.revoked_at IS NULL AND d.revoked_at IS NULL
          AND NOT EXISTS (SELECT 1 FROM request_declines rd WHERE rd.request_id=$1 AND rd.helper_id=m.helper_id)
      ) RETURNING id`,[id,request.family_id]);
      if (decline || closed) await this.event(q,request.family_id,'requestDeclined',id);
      return {ok:true};
    });
  }
  async session(d: Device, id: string) {
    await this.cleanup();
    const session = must(await first(this.db,'SELECT * FROM sessions WHERE id=$1',[id]),404,'Session unavailable');
    await this.access(this.db,d,session.family_id);
    must([session.recipient_id,session.helper_id].includes(d.id));
    must(!session.ended_at,409,'Session ended');
    return session;
  }
  async markSession(id: string, state: 'connecting'|'active'|'ended', event?: string) {
    return this.mutation(async q => {
      const session=must(await first(q,'SELECT * FROM sessions WHERE id=$1',[id]),404);
      if (session.ended_at || (session.state===state && !event)) return;
      const rank:Record<string,number>={awaitingRecipient:0,connecting:1,active:2,ended:3,failed:3};
      const next=rank[state]>=rank[session.state]?state:session.state;
      await q.query('UPDATE sessions SET state=$1,ended_at=$2 WHERE id=$3',[next,next==='ended'?this.date():null,id]);
      await this.event(q,session.family_id,event??'sessionChanged',id);
    });
  }
  async end(d: Device,id:string) {
    const s=must(await first(this.db,'SELECT * FROM sessions WHERE id=$1',[id]),404);
    await this.access(this.db,d,s.family_id);
    must([s.recipient_id,s.helper_id].includes(d.id));
    await this.markSession(id,'ended');
    return {ok:true};
  }
  async snapshot(d: Device) {
    await this.cleanup();
    return this.mutation(async q => {
    const families = (await q.query('SELECT DISTINCT f.* FROM families f LEFT JOIN memberships m ON m.family_id=f.id WHERE f.owner_id=$1 OR (f.creator_id=$1 AND f.owner_id IS NULL) OR (m.helper_id=$1 AND m.revoked_at IS NULL)',[d.id])).rows;
    const values=[];
    for (const family of families) {
      const member = d.role==='helper' ? await first(q,'SELECT confirmed FROM memberships WHERE family_id=$1 AND helper_id=$2 AND revoked_at IS NULL',[family.id,d.id]) : null;
      const authorized=family.owner_id===d.id || member?.confirmed || (!family.owner_id&&family.creator_id===d.id);
      const helpers=(await q.query('SELECT d.id,d.name,m.confirmed FROM memberships m JOIN devices d ON d.id=m.helper_id WHERE m.family_id=$1 AND m.revoked_at IS NULL',[family.id])).rows;
      const recipient=family.owner_id ? await first(q,'SELECT id,name FROM devices WHERE id=$1',[family.owner_id]) : null;
      const requests=authorized?(await q.query('SELECT * FROM requests WHERE family_id=$1 ORDER BY created_at DESC LIMIT 10',[family.id])).rows:[];
      for (const request of requests) request.declinedBy=(await q.query('SELECT rd.helper_id FROM request_declines rd JOIN memberships m ON m.helper_id=rd.helper_id AND m.family_id=$2 AND m.confirmed=true AND m.revoked_at IS NULL WHERE rd.request_id=$1',[request.id,family.id])).rows.map(row=>row.helper_id);
      const sessions=authorized?(await q.query('SELECT * FROM sessions WHERE family_id=$1 AND ended_at IS NULL',[family.id])).rows:[];
      values.push({...family,recipient,helpers:authorized?helpers:[],requests,sessions,pendingConfirmation:!authorized});
    }
    const revision=Number((await first(q,'SELECT revision FROM mutation_lock WHERE id=1')).revision);
    return {device:d,families:values,revision};
    });
  }
  async revokeDevice(d:Device) {
    return this.mutation(async q=>{
      await this.active(q,d);
      await q.query('UPDATE devices SET revoked_at=$1,push_token=NULL WHERE id=$2',[this.date(),d.id]);
      await q.query('UPDATE memberships SET revoked_at=$1 WHERE helper_id=$2',[this.date(),d.id]);
      const sessions=(await q.query("UPDATE sessions SET state='ended',ended_at=$1 WHERE ended_at IS NULL AND (recipient_id=$2 OR helper_id=$2) RETURNING id,family_id",[this.date(),d.id])).rows;
      for(const session of sessions)await this.event(q,session.family_id,'deviceRevoked',session.id);
      return {ok:true};
    });
  }
  async pushToken(d:Device,token:string) { await this.db.query('UPDATE devices SET push_token=$1 WHERE id=$2',[token,d.id]); return {ok:true}; }
  async pushTargets(familyId:string) {
    return (await this.db.query('SELECT d.push_token FROM memberships m JOIN devices d ON d.id=m.helper_id WHERE m.family_id=$1 AND m.confirmed=true AND m.revoked_at IS NULL AND d.revoked_at IS NULL AND d.push_token IS NOT NULL',[familyId])).rows.map(r=>r.push_token as string);
  }
  async cleanup() {
    await this.mutation(async q=>{
      const expiredSessions=(await q.query("UPDATE sessions SET state='ended',ended_at=$1 WHERE ended_at IS NULL AND expires_at<=$1 RETURNING id,family_id",[this.date()])).rows;
      for(const session of expiredSessions)await this.event(q,session.family_id,'sessionExpired',session.id);
      await q.query('DELETE FROM events WHERE created_at<$1',[this.date(-7*86400_000)]);
      await q.query('DELETE FROM sessions WHERE ended_at<$1',[this.date(-7*86400_000)]);
      await q.query("DELETE FROM request_declines WHERE request_id IN (SELECT id FROM requests WHERE created_at<$1 AND state<>'pending' AND NOT EXISTS(SELECT 1 FROM sessions s WHERE s.request_id=requests.id))",[this.date(-7*86400_000)]);
      await q.query("DELETE FROM requests WHERE created_at<$1 AND state<>'pending' AND NOT EXISTS(SELECT 1 FROM sessions s WHERE s.request_id=requests.id)",[this.date(-7*86400_000)]);
      await q.query('DELETE FROM enrollments WHERE expires_at<=$1',[this.date()]);
      await q.query('DELETE FROM invites WHERE expires_at<=$1',[this.date()]);
    });
  }
  async endAfterRestart() { await this.db.query("UPDATE sessions SET state='ended',ended_at=$1 WHERE ended_at IS NULL",[this.date()]); }
}
