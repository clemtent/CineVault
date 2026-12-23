'use strict';
const {test}=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path'),vm=require('node:vm');
const source=fs.readFileSync(path.join(__dirname,'../main.js'),'utf8');
const code=source.slice(source.indexOf('function registerIpc() {'),source.indexOf('\nconst LEARN_SCRIPT'));
const tick=()=>new Promise(r=>setImmediate(r));
function runtime(){
 const handlers=new Map(),requests=[],opens=[],stops=[];let trusted=true;
 const player={canOpen:id=>id==='telequebec',open:async(...args)=>{opens.push(args);return {ok:true}},stop:()=>stops.push(true),resize:async()=>({ok:true})};
 const context={ipcMain:{handle:(key,fn)=>handlers.set(key,fn),on(){}},isRemote:event=>trusted&&event.allowed===true,isLocal:()=>false,
  nativeTv:null,nativeTvRequest:0,mainWindow:{isDestroyed:()=>false,webContents:{send(){}}},app:{isPackaged:false,getPath:()=>'/test/profile'},ROOT:'/test/app',path,
  activeUrl:'http://127.0.0.1:5174',process:{platform:'win32'},AbortSignal,URL,
  require:name=>{assert.equal(name,'./native-tv');return {create:()=>player}},
  net:{fetch:(_url,options)=>new Promise((resolve,reject)=>{assert.equal(_url,'http://127.0.0.1:5174/api/auth/me');assert.equal(options.redirect,'error');requests.push({resolve:identity=>resolve({ok:true,json:async()=>identity}),reject})})}
 };
 vm.runInNewContext(code+'\nregisterIpc();',context);
 const event={allowed:true,sender:{executeJavaScript:async()=> 'fixture-token'}};
 return {handlers,requests,opens,stops,context,event,untrust:()=>trusted=false,open:()=>handlers.get('cv:tv-open')(event,{id:'telequebec',rect:{x:10,y:20,width:500,height:300}})};
}
test('TV IPC rejects untrusted frames and unknown channel IDs before reading account credentials',async()=>{
 const r=runtime();assert.equal((await r.handlers.get('cv:tv-open')({allowed:false},{id:'telequebec'})).error,'untrusted_origin');assert.equal(r.context.nativeTv,null);
 assert.equal((await r.handlers.get('cv:tv-open')(r.event,{id:'https://evil.invalid'})).error,'unknown_channel');assert.equal(r.requests.length,0);assert.equal(r.opens.length,0);
});
test('TV profile identity comes from the authenticated server response, never a renderer account ID',async()=>{
 const r=runtime(),pending=r.open();await tick();r.requests[0].resolve({ok:true,user:{id:7}});assert.equal((await pending).ok,true);assert.equal(r.opens[0][0],'telequebec');assert.equal(r.opens[0][2],'http://127.0.0.1:5174:7');
});
test('Closing during account validation prevents a late native player from opening',async()=>{
 const r=runtime(),pending=r.open();await tick();r.handlers.get('cv:tv-close')(r.event);r.requests[0].resolve({ok:true,user:{id:7}});assert.equal((await pending).error,'stale_request');assert.equal(r.opens.length,0);
});
test('A newer request supersedes a slower older request',async()=>{
 const r=runtime(),first=r.open();await tick();const second=r.open();await tick();r.requests[1].resolve({ok:true,user:{id:7}});assert.equal((await second).ok,true);r.requests[0].resolve({ok:true,user:{id:7}});assert.equal((await first).error,'stale_request');assert.equal(r.opens.length,1);
});
test('Navigation away during account validation cannot open TV over another page',async()=>{
 const r=runtime(),pending=r.open();await tick();r.untrust();r.requests[0].resolve({ok:true,user:{id:7}});assert.equal((await pending).error,'stale_request');assert.equal(r.opens.length,0);
});
test('Unauthenticated accounts and network failures do not create a player; legacy TV does not launch a browser',async()=>{
 const r=runtime(),pending=r.open();await tick();r.requests[0].resolve({ok:false});assert.equal((await pending).error,'authentication_required');assert.equal(r.opens.length,0);
 const s=runtime(),failed=s.open();await tick();s.requests[0].reject(new Error('offline'));assert.equal((await failed).error,'embedded_player_unavailable');assert.equal(s.opens.length,0);
 assert.equal((await s.handlers.get('cv:official-tv')(s.event,'telequebec')).error,'reload_site_for_embedded_player');
});
