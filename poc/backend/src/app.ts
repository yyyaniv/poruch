import http, { type IncomingMessage } from 'node:http';
import https from 'node:https';
import { randomBytes, createHmac, timingSafeEqual } from 'node:crypto';
import { WebSocketServer, WebSocket } from 'ws';
import { Store, APIError, type Device } from './store.ts';
import { attachStand } from '../../stand/relay.mjs';
import type { Push } from './apns.ts';
interface Configuration { publicURL:string; tls?:{cert:Buffer;key:Buffer}; trustedCertificate?:string; turnURL?:string; turnSecret?:string; relayOnly?:boolean; push?:Push }
const uuid=(v:unknown):string=> {if(typeof v!=='string'||!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(v))throw new APIError(400,'Invalid identifier');return v.toLowerCase();};
const token=(v:unknown):string=>{if(typeof v!=='string'||!/^[a-f0-9]{64}$/.test(v))throw new APIError(400,'Invalid token');return v;};
const bearer=(req:IncomingMessage)=>req.headers.authorization?.startsWith('Bearer ')?req.headers.authorization.slice(7):'';
const same=(a:string,b:string)=>{const x=Buffer.from(a),y=Buffer.from(b);return x.length===y.length&&timingSafeEqual(x,y);};
async function body(req:IncomingMessage):Promise<any>{let size=0;const chunks:Buffer[]=[];for await(const chunk of req){size+=chunk.length;if(size>32768)throw new APIError(413,'Payload too large');chunks.push(chunk);}try{const b=JSON.parse(Buffer.concat(chunks).toString());if(!b||typeof b!=='object'||Array.isArray(b))throw 0;return b;}catch{throw new APIError(400,'Invalid JSON');}}
export function createApp(store:Store,config:Configuration){
  if(config.relayOnly&&(!config.turnURL||!config.turnSecret))throw new Error('relay-only requires TURN');
  const eventServer=new WebSocketServer({noServer:true,maxPayload:1024});
  const watchers=new Map<WebSocket,Device>();
  const rooms=new Map<string,{room:ReturnType<typeof attachStand>;recipientToken:string;helperToken:string;recipient:Device;helper:Device}>();
  const limits=new Map<string,{count:number;start:number}>();
  let closing=false;
  const limit=(req:IncomingMessage)=>{const key=req.socket.remoteAddress??'local';let entry=limits.get(key);if(!entry||Date.now()-entry.start>60_000){entry={count:0,start:Date.now()};limits.set(key,entry);}if(++entry.count>180)throw new APIError(429,'Too many requests');if(limits.size>10000)limits.clear();};
  const publish=async()=>{
    for(const [ws,d]of watchers){try{await store.authenticate(bearerCredentials.get(ws)??'');if(ws.bufferedAmount>262144)ws.terminate();else if(ws.readyState===WebSocket.OPEN)ws.send(JSON.stringify({type:'snapshot',...(await store.snapshot(d))}));}catch{ws.close(1008,'Access revoked');}}
    for(const[id,entry]of rooms){if(entry.room.ended)continue;try{await store.session(entry.recipient,id);await store.session(entry.helper,id);}catch{entry.room.close();}}
  };
  const bearerCredentials=new Map<WebSocket,string>();
  const changed=()=>{void publish().catch(()=>{});};
  const handler: http.RequestListener=(req,res)=>{void(async()=>{
    res.setHeader('Cache-Control','no-store');res.setHeader('Content-Type','application/json; charset=utf-8');
    try{
      limit(req);
      const path=new URL(req.url??'/', 'http://localhost').pathname;
      let value:any;
      if(req.method==='POST'&&path==='/enroll'){value=await store.enroll(token((await body(req)).token));}
      else{
        const d=await store.authenticate(bearer(req));
        if(req.method==='GET'&&path==='/snapshot')value=await store.snapshot(d);
        else if(req.method==='DELETE'&&path==='/device')value=await store.revokeDevice(d);
        else if(req.method==='POST'&&path==='/families')value=await store.createFamily(d);
        else if(req.method==='POST'&&path==='/invites/preview')value=await store.previewInvite(d,token((await body(req)).token));
        else if(req.method==='POST'&&path==='/invites/claim')value=await store.claim(d,token((await body(req)).token));
        else if(req.method==='POST'&&path==='/push-token'){const t=(await body(req)).token;if(typeof t!=='string'||!/^[0-9a-f]{32,256}$/i.test(t))throw new APIError(400,'Invalid push token');value=await store.pushToken(d,t);}
        else{
          const parts=path.split('/').filter(Boolean);
          if(parts[0]==='families'&&req.method==='POST'&&parts[2]==='invites')value=await store.invite(d,uuid(parts[1]));
          else if(parts[0]==='families'&&req.method==='POST'&&parts[2]==='helpers'&&['confirm','revoke'].includes(parts[4]))value=await store.membership(d,uuid(parts[1]),uuid(parts[3]),parts[4] as 'confirm'|'revoke');
          else if(parts[0]==='families'&&req.method==='POST'&&parts[2]==='requests'){
            value=await store.createRequest(d,uuid(parts[1]),uuid((await body(req)).idempotencyKey));
            if(config.push&&value.state==='pending'&&value.newlyCreated)for(const t of await store.pushTargets(value.family_id)){void config.push.send(t).catch(()=>{});}
          }
          else if(parts[0]==='requests'&&req.method==='POST'&&parts[2]==='cancel')value=await store.cancel(d,uuid(parts[1]));
          else if(parts[0]==='requests'&&req.method==='POST'&&parts[2]==='accept')value=await store.accept(d,uuid(parts[1]));
          else if(parts[0]==='requests'&&req.method==='POST'&&parts[2]==='decline')value=await store.decline(d,uuid(parts[1]));
          else if(parts[0]==='sessions'&&req.method==='POST'&&parts[2]==='end'){
            const id=uuid(parts[1]);value=await store.end(d,id);rooms.get(id)?.room.close();
          }
          else if(parts[0]==='sessions'&&req.method==='POST'&&parts[2]==='join'){
            const id=uuid(parts[1]);const s=await store.session(d,id);
            const people=(await store.db.query('SELECT id,name,role FROM devices WHERE id=ANY($1::uuid[])',[[s.recipient_id,s.helper_id]])).rows;
            let entry=rooms.get(id);
            if(!entry){
              const recipient=people.find(p=>p.id===s.recipient_id) as Device, helper=people.find(p=>p.id===s.helper_id) as Device;
              const recipientToken=randomBytes(32).toString('hex'),helperToken=randomBytes(32).toString('hex');
              const room=attachStand(null,{recipientToken,helperToken,expiresAt:new Date(s.expires_at).getTime(),signalPath:`/signal/${id}`,
                onEnded:()=>{if(!closing)void store.markSession(id,'ended').then(changed).catch(()=>{});},
                onStarted:()=>{void store.markSession(id,'connecting','voiceConsent').then(changed).catch(()=>room.close());},
                onMediaConnected:()=>{void store.markSession(id,'active').then(changed).catch(()=>room.close());},
                onShare:(type:string)=>{void store.markSession(id,'active',type).then(changed).catch(()=>room.close());}});
              entry={room,recipientToken,helperToken,recipient,helper};rooms.set(id,entry);
            }
            if(entry.room.ended)throw new APIError(409,'Session ended');
            const role=d.id===s.recipient_id?'recipient':'helper';
            const username=`${Math.floor(new Date(s.expires_at).getTime()/1000)}:${d.id}`;
            const iceServers=config.turnURL&&config.turnSecret?[{urls:[config.turnURL],username,credential:createHmac('sha1',config.turnSecret).update(username).digest('base64')}]:[];
            const url=new URL(`/signal/${id}`,config.publicURL);url.protocol='wss:';
            value={server:url.href,token:role==='recipient'?entry.recipientToken:entry.helperToken,role,iceServers,relayOnly:!!config.relayOnly,trustedCertificate:config.trustedCertificate};
          }
          else throw new APIError(404,'Route not found');
        }
      }
      res.end(JSON.stringify(value));
      if(req.method==='POST')changed();
    }catch(error){res.statusCode=error instanceof APIError?error.status:500;res.end(JSON.stringify({error:error instanceof APIError?error.message:'Request failed'}));}
  })();};
  const server=config.tls?https.createServer({...config.tls,minVersion:'TLSv1.2'},handler):http.createServer(handler);
  server.on('upgrade',(req,socket,head)=>{void(async()=>{
    try{
      limit(req);
      if(req.url==='/events'){
        const credential=bearer(req),d=await store.authenticate(credential);
        if([...watchers.values()].filter(x=>x.id===d.id).length>=2)throw new APIError(429,'Too many event connections');
        eventServer.handleUpgrade(req,socket,head,ws=>{watchers.set(ws,d);bearerCredentials.set(ws,credential);ws.on('message',()=>ws.close(1008,'Read-only channel'));ws.on('error',()=>{});ws.on('close',()=>{watchers.delete(ws);bearerCredentials.delete(ws);});changed();});
      }else{
        const id=uuid(req.url?.split('/')[2]);const entry=rooms.get(id);
        if(!entry)throw new APIError(403,'Session unavailable');
        const credential=bearer(req);const d=same(credential,entry.recipientToken)?entry.recipient:same(credential,entry.helperToken)?entry.helper:null;
        if(!d)throw new APIError(403,'Invalid session token');
        await store.session(d,id);entry.room.handleUpgrade(req,socket,head);
      }
    }catch{socket.end('HTTP/1.1 403 Forbidden\r\nConnection: close\r\n\r\n');}
  })();});
  const timer=setInterval(()=>{void store.cleanup().then(publish).catch(()=>{});for(const[id,entry]of rooms)if(entry.room.ended)rooms.delete(id);},2000);
  const close=async()=>{closing=true;clearInterval(timer);for(const entry of rooms.values())entry.room.close();for(const ws of watchers.keys())ws.terminate();eventServer.close();await new Promise<void>(resolve=>server.close(()=>resolve()));};
  return{server,close};
}
