import { mkdirSync, writeFileSync, readFileSync } from 'node:fs';
import { X509Certificate } from 'node:crypto';
import { Postgres, migrate } from './db.ts';
import { Store } from './store.ts';
const [role,name]=process.argv.slice(2);
if(!process.env.DATABASE_URL||!process.env.PORUCH_PUBLIC_URL||!role||!name)throw new Error('Set DATABASE_URL, PORUCH_PUBLIC_URL; usage: npm run enroll -- helper NAME');
const db=new Postgres(process.env.DATABASE_URL);
try{await migrate(db);const enrollmentToken=await new Store(db).enrollment(role,name);mkdirSync('.local',{recursive:true,mode:0o700});const trustedCertificate=process.env.PORUCH_PIN_CERT==='1'&&process.env.PORUCH_TLS_CERT?new X509Certificate(readFileSync(process.env.PORUCH_TLS_CERT)).raw.toString('base64'):undefined;writeFileSync(`.local/${role}-enrollment.json`,JSON.stringify({api:process.env.PORUCH_PUBLIC_URL,enrollmentToken,role,trustedCertificate},null,2),{mode:0o600});console.log('Enrollment file created in .local; expires in 10 minutes. Keep it private.');}finally{await db.close();}
