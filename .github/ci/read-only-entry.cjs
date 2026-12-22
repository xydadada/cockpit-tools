// Inspect field recognition only on the public entry. Never interact with an account or login challenge.
const fs = require('node:fs');
const path = require('node:path');
const {createHash} = require('node:crypto');
const {spawn} = require('node:child_process');
if (process.env.GITHUB_ACTIONS !== 'true' || process.env.RUNNER_ENVIRONMENT !== 'github-hosted' ||
    process.env.GITHUB_REPOSITORY !== 'xydadada/cockpit-tools') throw Error('Run this check on the fork hosted runner only.');
const root = fs.mkdtempSync(path.join(process.env.RUNNER_TEMP,'edge-diagnostic-'));
const binary = ['ProgramFiles(x86)','ProgramFiles'].map(name=>path.join(process.env[name], 'Microsoft/Edge/Application/msedge.exe')).find(p=>fs.existsSync(p));
if(!binary) throw Error('Edge stable not installed on this runner');
const child = spawn(binary, [
  '--no-first-run','--disable-background-networking','--disable-sync',
  '--disable-component-update','--disable-default-apps',
  '--remote-debugging-address=127.0.0.1','--remote-debugging-port=0','--user-data-dir='+root,
  '--disable-extensions','about:blank',
],{windowsHide:true,stdio:'ignore'});
const wait = ms => new Promise(r => setTimeout(r,ms));
let ws,send,sequence=0;
async function verify(){
  let page, port;
  for(let i=0;i<80;i++){
    await wait(175);
    try{
      port = parseInt(fs.readFileSync(path.join(root,'DevToolsActivePort'),'utf8'));
      if (!Number.isInteger(port) || port<1024 || port>65535) throw Error('Bad isolated endpoint');
      const pages = await (await fetch('http://127.0.0.1:'+port+'/json',{redirect:'error'})).json();
      page = pages.find(p=>p.type==='page' && p.url==='about:blank');
      if(page)break;
    }catch{}
  }
  if(!page) throw Error('No isolated blank tab available for the setup diagnostic.');
  if(!page.webSocketDebuggerUrl.startsWith('ws://127.0.0.1:'+port+'/devtools/page/')) throw Error('Unexpected target');
  ws = new WebSocket(page.webSocketDebuggerUrl);
  await new Promise((r,j)=>{ws.onopen=r;ws.onerror=j;});
  const pending = new Map();
  ws.onmessage = e=>{
    const msg=JSON.parse(e.data), call=pending.get(msg.id);
    if(!call)return;
    pending.delete(msg.id);
    msg.error?call.reject(Error('DevTools request failed')):call.resolve(msg.result);
  };
  send=(method,params={})=>new Promise((resolve,reject)=>{
    const id=++sequence;
    pending.set(id,{resolve,reject});ws.send(JSON.stringify({id,method,params}));
  });
  // Open a single public page. No extension, identity, typing or submission.
  const entry='https://auth.openai.com/log-in-or-create-account';
  const reader=fs.readFileSync('extensions/edge/login-fields.js','utf8').split('  function fill(')[0]+'  return { inspect }; }';
  if (reader.includes('dispatchEvent') || reader.includes('function fill(')) throw Error('Non-read-only detector');
  let statusCode;
  const original=ws.onmessage;
  ws.onmessage=e=>{
    const event=JSON.parse(e.data);
    if(event.method==='Network.responseReceived' && event.params.type==='Document')statusCode=event.params.response.status;
    original(e);
  };
  await send('Network.enable');
  await send('Page.bringToFront');
  const nav=await send('Page.navigate',{url:entry});
  if(nav.errorText)throw Error('Public entry unavailable');
  let status;
  for(let n=0;n<20;n++) {
    await wait(750);
    const frame=(await send('Page.getFrameTree')).frameTree.frame;
    if(frame.url==='about:blank')continue;
    const u=new URL(frame.url);
    if(u.origin!==new URL(entry).origin || u.pathname!==new URL(entry).pathname) {status={redirected:true};break;}
    const world=await send('Page.createIsolatedWorld',{frameId:frame.id,worldName:'ReadOnlyEntry'});
    const result=await send('Runtime.evaluate',{contextId:world.executionContextId,returnByValue:true,expression:
      '(()=>{const available=('+reader+')().inspect();return {recognizedEmail:available?.step==="email",anyInput:!!document.querySelector("input:not([type=hidden])"),hasForm:!!document.querySelector("form"),challenge:!!document.querySelector("#challenge-stage, #challenge-form, [name=cf-turnstile-response]"),emailControl:!!document.querySelector("input[type=email],input[autocomplete=username],input[name=email]"),focused:document.hasFocus(),visible:document.visibilityState==="visible",ready:document.readyState==="complete"}})()'});
    status=result.result.value;
    if(status?.recognizedEmail || status?.challenge || statusCode>=400)break;
  }
  console.log('Read-only first-page observation:',JSON.stringify({statusCode,...status}));
  if(!status?.recognizedEmail)console.log('No positive live-page evidence. No further interaction attempted.');
}
const timer=setTimeout(()=>{child.kill();process.exit(2)},50000);
verify().catch(()=>{console.error('Public page inspection unavailable');process.exitCode=1}).finally(async()=>{
  if(send) await Promise.race([send('Browser.close').catch(()=>{}),wait(700)]);
  ws?.close();await wait(500);
  if(child.exitCode===null) child.kill();
  clearTimeout(timer);
});
