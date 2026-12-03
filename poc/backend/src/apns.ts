import { connect } from 'node:http2';
import { createPrivateKey, sign } from 'node:crypto';
export interface Push { send(token:string):Promise<void> }
export class APNs implements Push {
  constructor(private key:string,private keyId:string,private team:string,private topic:string,private production=false) {}
  async send(token:string) {
    const encode=(x:object)=>Buffer.from(JSON.stringify(x)).toString('base64url');
    const content=`${encode({alg:'ES256',kid:this.keyId})}.${encode({iss:this.team,iat:Math.floor(Date.now()/1000)})}`;
    const jwt=`${content}.${sign('sha256',Buffer.from(content),{key:createPrivateKey(this.key),dsaEncoding:'ieee-p1363'}).toString('base64url')}`;
    const client=connect(this.production?'https://api.push.apple.com':'https://api.sandbox.push.apple.com');
    try {
      await new Promise<void>((resolve,reject)=>{
        const request=client.request({':method':'POST',':path':`/3/device/${token}`,authorization:`bearer ${jwt}`,
          'apns-topic':this.topic,'apns-push-type':'alert','apns-priority':'10','apns-expiration':`${Math.floor(Date.now()/1000)+60}`});
        let status=0;
        request.on('response',headers=>{status=Number(headers[':status']);});
        request.on('data',()=>{});
        request.on('end',()=>status===200?resolve():reject(new Error('APNs rejected notification')));
        request.on('error',reject);
        client.on('error',reject);
        request.setTimeout(5000,()=>{request.close();reject(new Error('APNs timeout'));});
        request.end(JSON.stringify({aps:{alert:{title:'Поруч',body:'Близька людина просить допомоги. Відкрийте «Поруч».'},sound:'default'}}));
      });
    } finally {client.close();}
  }
}
