'use strict';
// Local Edge + real native port + test desktop. RFC 6238 public test vector only.
if (process.env.GITHUB_ACTIONS !== 'true' || process.env.RUNNER_ENVIRONMENT !== 'github-hosted' ||
    process.env.GITHUB_REPOSITORY !== 'xydadada/cockpit-tools' ||
    process.env.GITHUB_REF !== 'refs/heads/codex/password-manager-windows-ci') throw Error('Fork CI only');
const fs = require('node:fs');
const path = require('node:path');
const http = require('node:http');
const { spawn } = require('node:child_process');
const { createHash, randomBytes } = require('node:crypto');
const assert = require('node:assert/strict');
const wait = ms => new Promise(resolve => setTimeout(resolve, ms));
const key = () => randomBytes(16).toString('hex');
const sha = value => createHash('sha256').update(value).digest('hex');
const source = path.resolve(__dirname,'../../../extensions/edge');
const temp = fs.mkdtempSync(path.join(process.env.RUNNER_TEMP,'offline-forms-'));
const extension = path.join(temp,'extension');
const profile = path.join(temp,'profile');
fs.mkdirSync(extension); fs.mkdirSync(profile);
const results = {
  scope:'Real Edge, native port with Windows process verification, same-exe IPC and production grant and field routines. Local fixture sites and test selection, no external accounts or InPrivate permissions.',
  fixtures:[], errors:[], files:[], verdict:'incomplete',
};
const values = {email:'fixture+local@example.invalid', password:'only-local-493!', totp:'384612'};
const stages = ['email','password','totp'];
const spec=['normal','dynamic','split','password-first','unidentified-first','single-page','tab-switch','wrong-email','wrong-launch','direct','skip-password','otp-by-email','otp-by-sms','edit-email','cross-action','registration','read-only','ambiguous','otp-mismatch'];
const exe = path.resolve(__dirname,'target/debug/edge-native-check.exe');
const testHost = process.env.COCKPIT_TEMPORARY_NATIVE_TEST;
assert(/^tools[.]cockpit[.]test_[a-f0-9]{32}$/.test(testHost));
const desktop = spawn(exe,['--offline-desktop'],{stdio:['pipe','pipe','ignore'],windowsHide:true});
async function arm(url) {
  await new Promise((resolve,reject)=>{
    const timer=setTimeout(()=>reject(Error('no desktop response')),3000);
    desktop.stdout.once('data',data=>{clearTimeout(timer);if(data.toString().trim()==='READY')resolve();else reject(Error('not ready'))});
    desktop.stdin.write(JSON.stringify({url,incognito:false})+'\n');
  });
}
function publicVector() {
  const counter=Buffer.alloc(8);counter.writeBigUInt64BE(BigInt(Math.floor(Date.now()/30000)));
  const tag=require('node:crypto').createHmac('sha1','12345678901234567890').update(counter).digest();
  return String((tag.readUInt32BE(tag[19]&15)&0x7fffffff)%1000000).padStart(6,'0');
}

let browser, edgePort, auth, hosted, current, page;
const servers = [], channels = [];
function serve(fn){
  return new Promise((resolve,reject)=>{
    const server = http.createServer((req,res)=>{
      res.setHeader('Cache-Control','no-store');
      res.setHeader('X-Content-Type-Options','nosniff');
      res.setHeader('Referrer-Policy','no-referrer');
      if (req.socket.remoteAddress !== '127.0.0.1' || req.headers.host !== '127.0.0.1:'+server.address().port) { res.writeHead(403).end(); return; }
      Promise.resolve(fn(req,res)).catch(e=>{results.errors.push(e.message);if(!res.headersSent)res.writeHead(500);res.end()});
    });
    servers.push(server); server.on('error',reject);
    server.listen(0,'127.0.0.1',()=>resolve('http://127.0.0.1:'+server.address().port));
  });
}
function mark(s){current.events.push(s)}
function form(req,res){

  const url=new URL(req.url,auth);
  if(!current || req.method!=='GET' || url.searchParams.get('local')!==current.ref){res.writeHead(404).end();return}
  const name=current.name, route=url.pathname;
  const step=({'/log-in':'email','/log-in/password':'password','/mfa-challenge':'totp','/create-account/password':'registration','/email-verification':'mail'})[route];
  if(!step){res.writeHead(404).end();return}
  const target={'email':name==='registration'?'/create-account/password':name==='skip-password'?'/mfa-challenge':'/log-in/password',password:name==='otp-by-email'?'/email-verification':'/mfa-challenge'}[step];
  const label={email:'Email address',password:'Enter your password',totp:name==='otp-by-sms'?'Enter the SMS code':name==='split'?'请输入身份验证器中的验证码':'Enter a code from your authenticator app',mail:'We sent a code to your email',registration:'Create your account'}[step];
  const id = step==='email'?'username':step==='password'||step==='registration'?'password':'code';
  const type = step==='email'?'email':id==='password'?'password':'text';
  const hint = {email:'username',password:'current-password',totp:'one-time-code',mail:'one-time-code',registration:'new-password'}[step];
  const input=name==='split'&&step==='totp'?'<div style="display:flex">'+Array.from({length:6},(_,i)=>'<input name="digit'+i+'" type="text" maxlength="1" inputmode="numeric" style="min-width:0;width:22px">').join('')+'</div>':
    '<label for="'+id+'">'+label+'</label><input type="'+type+'" id="'+id+'" autocomplete="'+hint+'" name="'+id+'" '+(id==='code'?'inputmode="numeric" maxlength="6"':'')+(name==='read-only'&&step==='password'?' readonly':'')+'>';
  const addr = name==='wrong-email'||name==='otp-mismatch'&&step==='totp'?'someone-else@example.invalid':values.email;
  const action=name==='cross-action'&&step==='password'?hosted+'/blocked':route;
  const content = '<h1>'+label+'</h1>'+(step!=='email'&&name!=='unidentified-first'?'<p id="account">'+addr+'</p>':'')+'<form action="'+action+'" method="post">'+input+
    (name==='ambiguous'&&step==='password'?'<input type="password" autocomplete="current-password" name="other">':'')+
    '<button type="submit" id="go">Continue</button></form>';
  mark('opened:'+step);
  current.documents.add(route);
  res.writeHead(200,{'Content-Type':'text/html; charset=utf-8','Content-Security-Policy':"default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; form-action 'none'; frame-ancestors 'none'; base-uri 'none'"});
  res.end('<!doctype html><html lang="en"><meta charset="utf-8"><title>Offline fixture</title>'+
    '<style>body{font:16px system-ui;margin:60px auto;max-width:540px}input,button,label{display:block;padding:10px;margin:8px 0;font:inherit}input{min-width:320px}button{color:white;background:#126b73;border:0;border-radius:6px}h1{font-size:24px}</style>'+
    '<body><small>OFFLINE FIXTURE · '+name+'</small><main></main><script>'+
    'window.stats={step:'+JSON.stringify(step)+',inputs:0,changes:0,submits:0,approved:false};'+
    'function mount(){document.querySelector("main").innerHTML='+JSON.stringify(content)+';'+
    'for(const el of document.querySelectorAll("input")){el.addEventListener("input",()=>stats.inputs++);el.addEventListener("change",()=>stats.changes++)}'+
    'document.querySelector("form").addEventListener("submit",e=>{ e.preventDefault(); stats.submits++; if(stats.approved&&'+JSON.stringify(!!target)+')location.assign('+JSON.stringify(target+'?local='+current.ref)+');});'+
    (name==='single-page'?('window.fixtureContinue=()=>{const toPassword=stats.step==="email";history.pushState({}, "", (toPassword?"/log-in/password":"/mfa-challenge")+location.search);'+
      'stats={step:toPassword?"password":"totp",inputs:0,changes:0,submits:0,approved:false};'+
      'document.querySelector("main").innerHTML="<p>"+'+JSON.stringify(values.email)+'+"</p><h1>"+(toPassword?"Password":"Authenticator app")+"</h1><form><input "+(toPassword?"type=password autocomplete=current-password":"name=totp type=text inputmode=numeric maxlength=6 autocomplete=one-time-code")+"><button>Continue</button></form>";'+
      'const i=document.querySelector("input");i.addEventListener("input",()=>stats.inputs++);i.addEventListener("change",()=>stats.changes++);i.form.addEventListener("submit",e=>{stats.submits++;e.preventDefault()});};'):
      'window.fixtureContinue=()=>{stats.approved=true;document.querySelector("#go").click()};')+
    (name==='delayed-mismatch'&&step==='password'?'setTimeout(()=>{document.getElementById("account").textContent="different@example.invalid"},260);':'')+
    (name==='identity-removed'&&step==='password'?'setTimeout(()=>{document.getElementById("account").remove()},260);':'')+
    '}setTimeout(mount,'+(name==='dynamic'?500:0)+');</script></body></html>');
}
function launch(req,res){
  if(!current || req.method!=='GET' || req.url!==current.url.slice(hosted.length)) {res.writeHead(404).end();return}
  mark('hosted');
  res.writeHead(302,{Location:auth+(current.stages[0]==='password'?'/log-in/password':'/log-in')+'?local='+current.ref}).end();
}
function build(){
  const manifest = JSON.parse(fs.readFileSync(path.join(source,'manifest.json'),'utf8'));
  if(!manifest.content_scripts?.length) throw Error('Production extension is not ready yet');
  results.extensionId=sha(Buffer.from(manifest.key,'base64')).slice(0,32).replace(/./g,x=>String.fromCharCode(97+parseInt(x,16)));
  const name=testHost;
  for (const file of fs.readdirSync(source)) {
    if (!/^[a-z0-9._-]+$/i.test(file) || !fs.statSync(path.join(source,file)).isFile()) throw Error('unexpected source');
    const before=fs.readFileSync(path.join(source,file),'utf8');
    let text=before;
    const diff=[];
    function replace(a,b){
      let cursor=0,position;
      while((position=text.indexOf(a,cursor))!==-1){
        diff.push({position,a,b});
        text=text.slice(0,position)+b+text.slice(position+a.length);
        cursor=position+b.length;
      }
    }
    replace('tools.cockpit.edge',name);
    const useOrigin = text.includes('https://auth.openai.com') || text.includes('https://chatgpt.com');
    // Browser match patterns do not specify TCP ports. JS checks still use
    // distinct exact origins, which map to separate local servers.
    replace('https://auth.openai.com/*','http://127.0.0.1/*');
    replace('https://chatgpt.com/*','http://127.0.0.1/*');
    replace('https://auth.openai.com',auth);
    replace('https://chatgpt.com',hosted);
    if(useOrigin) replace('"https:"','"http:"');
    let reverse=text;
    for(const {position,a,b} of [...diff].reverse()) {
      assert.equal(reverse.slice(position,position+b.length),b);
      reverse=reverse.slice(0,position)+a+reverse.slice(position+b.length);
    }
    assert.equal(reverse,before);
    fs.writeFileSync(path.join(extension,file),text);
    results.files.push({file,source:sha(before),copy:sha(text),reversible:true,replacements:diff.length});
  }
  const copy=JSON.parse(fs.readFileSync(path.join(extension,'manifest.json')));
  assert(copy.host_permissions.every(x=>x.startsWith('http://127.0.0.1/')));
  assert(copy.content_scripts.every(rule=>rule.matches.every(x=>x.startsWith('http://127.0.0.1/'))));
}
async function poll(fn,why,ms=6500){
  const until=Date.now()+ms;
  do {const result=await fn(); if(result)return result; await wait(95)} while(Date.now()<until);
  throw Error('timeout: '+why);
}
async function channel(target){
  const endpoint=target.webSocketDebuggerUrl;
  if(!endpoint.startsWith('ws://127.0.0.1:'+edgePort+'/devtools/page/'))throw Error('unexpected dev profile target');
  const ws=new WebSocket(endpoint);
  channels.push(ws);
  await new Promise((ok,no)=>{ws.onopen=ok;ws.onerror=()=>no(Error('failed to open fixture channel'))});
  let seq=0; const pending = new Map();
  ws.onmessage=e=>{
    const m=JSON.parse(e.data);
    const p=pending.get(m.id);
    if(!p){
      if(m.method==='Runtime.exceptionThrown'){
        const d=m.params.exceptionDetails;
        const reason='Exception in '+(d.url||'fixture').split('/').pop().split('?')[0]+':'+d.lineNumber;
        if(current) current.events.push(reason);else results.errors.push(reason);
      }
      return;
    }
    pending.delete(m.id);
    clearTimeout(p.timer);
    if(m.error)p.no(Error(p.method+': '+m.error.message));else p.ok(m.result);
  };
  ws.onclose=()=>{for(const p of pending.values()){clearTimeout(p.timer);p.no(Error('test channel closed'))}pending.clear()};
  return (method,params={})=>new Promise((ok,no)=>{
    const id=++seq, timer=setTimeout(()=>{pending.delete(id);no(Error('timeout: '+method))},4200);
    pending.set(id,{ok,no,timer,method});ws.send(JSON.stringify({id,method,params}));
  });
}
let setup;
async function start(){
  const binary=['ProgramFiles(x86)','ProgramFiles'].map(key=>path.join(process.env[key],'Microsoft/Edge/Application/msedge.exe')).find(file=>fs.existsSync(file));
  const args=['--headless=new','--disable-gpu','--no-first-run','--disable-background-networking','--disable-sync',
    '--disable-component-update','--disable-default-apps','--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1','--no-proxy-server',
    '--remote-debugging-address=127.0.0.1','--remote-debugging-port=0','--user-data-dir='+profile,
    '--disable-extensions-except='+extension,'--load-extension='+extension,'about:blank'];
  assert(fs.existsSync(binary));
  browser=spawn(binary,args,{stdio:'ignore',windowsHide:true});
  const expected='chrome-extension://'+results.extensionId+'/';
  let blank,options,worker,created;
  await poll(async()=>{
    if(browser.exitCode!==null)throw Error('isolated Edge exited '+browser.exitCode);
    const active=path.join(profile,'DevToolsActivePort');
    if(!fs.existsSync(active))return false;
    const [port,endpoint]=fs.readFileSync(active,'utf8').trim().split(/\r?\n/);
    if(!endpoint)return false;
    edgePort=Number(port);
    assert(Number.isInteger(edgePort)&&edgePort>1024&&edgePort<=65535);
    const local='http://127.0.0.1:'+edgePort;
    const version=await (await fetch(local+'/json/version',{redirect:'error'})).json();
    assert.equal(version.webSocketDebuggerUrl,'ws://127.0.0.1:'+edgePort+endpoint);
    results.edge=version.Browser;
    const targets=await (await fetch(local+'/json',{redirect:'error'})).json();
    blank=targets.find(t=>t.type==='page' && t.url==='about:blank'&&(!created||t.id===created));
    options=targets.find(t=>t.type==='page'&&t.url===expected+'setup.html');
    worker=targets.find(t=>t.type==='service_worker'&&t.url.startsWith(expected));
    if(options&&worker&&!created&&!blank){
      setup=await channel(options);
      created=(await setup('Target.createTarget',{url:'about:blank'})).targetId;
      return false;
    }
    results.extension={started:!!worker,setup:!!options,blank:!!blank};
    return blank&&worker&&options;
  },'extension, setup and blank tab',16500);
  page=await channel(blank);setup??=await channel(options);
  await page('Page.enable');
  await page('Runtime.enable');
  await page('Page.bringToFront');await wait(380);
}
async function navigate(url){
  if(!(url==='about:blank'||url===current.url||url===auth+'/log-in?local='+current.ref))throw Error('outside fixture');
  const response=await page('Page.navigate',{url});
  if(response.errorText)throw Error('offline navigation failed: '+response.errorText);
}
async function inspect(expression) {
  const js='(()=>{if(location.origin!=='+JSON.stringify(auth)+'||new URL(location.href).searchParams.get("local")!=='+JSON.stringify(current.ref)+'||!window.stats||!window.fixtureContinue)return null; const inputs=Array.from(document.querySelectorAll("input"));return ('+expression+');})()';
  let answer;
  try {answer=await page('Runtime.evaluate',{expression:js,returnByValue:true})}
  catch(e){if(/cannot find context|context was destroyed/i.test(e.message))return null;throw e}
  if(answer.exceptionDetails)throw Error('local fixture assertion expression failed');
  return answer.result.value;
}
function state(step){
  const expected=JSON.stringify(step==="totp"?publicVector():values[step]||'never-fill-this');
  const count=current.name==='split'&&step==='totp'?6:1;
  return inspect('({...window.stats,visible:document.visibilityState==="visible",focused:document.hasFocus(),correct:inputs.length==='+count+'&&inputs.map(el=>el.value).join("")==='+expected+',blank:inputs.length>0&&inputs.every(el=>!el.value)})');
}
async function check(step,shouldFill){
  const record={step,shouldFill};
  current.checks.push(record);
  await poll(async()=>{
    const s=await state(step);if(s?.step!==step)return false;
    record.last=s;
    if(s.submits||s.approved)throw Error('unexpected automatic submission on '+step);
    if(!s.blank&&!s.correct)throw Error('incorrect value on '+step);
    return s.visible&&s.focused&&(!shouldFill||s.correct);
  },step+' '+(shouldFill?'fill':'visibility'),step==='totp'?10200:5000);
  await wait(shouldFill?180:1850);
  const s=await state(step);record.last=s;
  assert(s&&s.focused&&s.visible&&s.step===step,'expected active '+step+' form');
  assert.equal(s.submits,0,'unexpected automatic submission');
  assert.equal(s.approved,false);
  assert(shouldFill?s.correct:s.blank,'unexpected field state in '+step);
  const expectedEvents=shouldFill?(current.name==='split'&&step==='totp'?6:1):0;
  assert.equal(s.inputs,expectedEvents,'input event in '+step);
  assert.equal(s.changes,expectedEvents,'change event in '+step);
}
async function next(){
  const ok=await inspect('(window.fixtureContinue(),true)');
  assert(ok,'fixture expected at next step');
}
async function scenario(name){
  current={name,ref:key(),events:[],issued:[],documents:new Set(),checks:[],stages:name.endsWith('-first')?stages.slice(1):stages};
  const inner=auth+'/oauth/authorize?state='+current.ref+'&login_hint='+encodeURIComponent(values.email);
  current.url=hosted+'/codex/desktop-auth?authorize_url='+encodeURIComponent(inner)+'&codex_streamlined_login=true&no_universal_links=1';
  await page('Page.bringToFront');
  await navigate('about:blank');await wait(240);
  await arm(name==='wrong-launch'?current.url+'&mismatch=1':current.url);
  mark('granted-to-test-desktop');
  await navigate(name==='direct'?auth+'/log-in?local='+current.ref:current.url);
  if(['direct','wrong-launch'].includes(name)){await check('email',false);return;}
  if(name==='unidentified-first'){await check('password',false);return;}
  if(name!=='password-first')await check('email',true);
  if(name==='edit-email'){
    assert(await inspect('(inputs[0].focus(),inputs[0].select(),true)'));
    await page('Input.insertText',{text:'deliberate-change@example.invalid'});
    assert(await inspect('inputs[0].value==="deliberate-change@example.invalid"&&stats.inputs===2'));
    await wait(250);
  }
  if(name==='tab-switch'){
    await setup('Page.bringToFront');
    await poll(async()=>{const s=await state('email');return s&&!s.focused&&!s.visible},'inactive test page');
    await wait(350);
    await page('Page.bringToFront');
    await poll(async()=>{const s=await state('email');return s&&s.focused&&s.visible},'returned to test page');
  }
  if(name!=='password-first')await next();
  if(name==='registration'){await check('registration',false);return;}
  if(name==='skip-password'){await check('totp',false);return;}
  if(['wrong-email','tab-switch','edit-email','cross-action','read-only','ambiguous'].includes(name)){await check('password',false);return;}
  await check('password',true);
  await next();
  if(['otp-by-email','otp-by-sms','otp-mismatch'].includes(name)){await check(name==='otp-by-email'?'mail':'totp',false);return;}
  await check('totp',true);

  assert.equal(current.documents.size,name==='single-page'?1:current.stages.length,'unexpected number of page loads');

}
function write(){
  const json=JSON.stringify(results,null,2);
  fs.writeFileSync(path.join(temp,'results.json'),json);
  fs.writeFileSync(path.join(process.env.RUNNER_TEMP,'offline-forms.json'),json);
}
async function run(){
  auth=await serve(form);hosted=await serve(launch);
  build();await start();
  await poll(async()=>{
    const check = await setup('Runtime.evaluate',{expression:'document.getElementById("connection")?.dataset.state==="on" && document.getElementById("done")?.dataset.state==="on"',returnByValue:true});
    return check.result.value===true;
  },'extension and native host readiness',8500);
  results.nativeStatus='on';
  console.log('Native status:',results.nativeStatus);
  assert.equal(results.nativeStatus,'on','native host handshake');

  for(const name of spec){
    let error;
    try {
      await scenario(name);
      if(current.events.some(x=>x.startsWith('Exception in ')))throw Error('uncaught exception in fixture');
    }
    catch(e){error=e.message}
    const one={name,passed:!error,events:current.events,checks:current.checks,distinctDocuments:current.documents.size,error};
    results.fixtures.push(one);
    console.log(JSON.stringify({name,passed:one.passed,events:one.events,error}));
    current=undefined;
    write();
  }
  assert.equal(results.fixtures.length,19);
  results.verdict=results.fixtures.every(x=>x.passed)&&!results.errors.length?'passed':'failed';
}
const watchdog=setTimeout(()=>{browser?.kill();results.errors.push('test timeout');write();process.exit(2)},160000);
run().catch(e=>{results.errors.push(e.message);console.error(e.stack)}).finally(async()=>{
  desktop.stdin.end();
  if(page)await Promise.race([page('Browser.close').catch(()=>{}),wait(700)]);
  for(const ws of channels)ws.close();
  for(const server of servers){server.close();server.closeAllConnections()}
  await wait(550);
  if(browser&&browser.exitCode===null)browser.kill();
  clearTimeout(watchdog);
  write();
  console.log(JSON.stringify({verdict:results.verdict,receipt:path.join(temp,'results.json')}));
  if(results.verdict!=='passed')process.exitCode=1;
});
