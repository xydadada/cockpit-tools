// Isolated development check of this repository's status page only. No web
// navigation, user profile, registry writes or permission changes.
const fs = require('node:fs');
const path = require('node:path');
const {createHash} = require('node:crypto');
const {spawn} = require('node:child_process');
if (process.env.GITHUB_ACTIONS !== 'true' || process.env.RUNNER_ENVIRONMENT !== 'github-hosted' ||
    process.env.GITHUB_REPOSITORY !== 'xydadada/cockpit-tools') throw Error('Run this check on the fork hosted runner only.');
const upgrade = process.env.EDGE_TEST === 'upgrade';
const extension = path.resolve(process.env.RUNNER_TEMP,'preview/resources/cockpit-edge');
const updated = path.resolve('extensions/edge');
const assert = require('node:assert/strict');
const desired = JSON.parse(fs.readFileSync(path.join(updated,'manifest.json'),'utf8'));
assert.equal(desired.version,'0.2.11');
const install = () => {
  for (const name of ['auth-worker.mjs','content.js','manifest.json','login-fields.js','setup.js','setup.html']) {
    let source=fs.readFileSync(path.join(updated,name),'utf8');
    if(name==='auth-worker.mjs'||name==='setup.js'){
      assert.equal(source.split('tools.cockpit.edge').length,2);
      source=source.replace('tools.cockpit.edge','tools.cockpit.preview');
    }
    fs.writeFileSync(path.join(extension,name),source);
  }
};
assert(!upgrade);
install();
// Keep requests on loopback. Exercise the same tab lookup and worker
// status path against a document outside any Cockpit authorization.
const local='http://127.0.0.1:18767';
const setup=path.join(extension,'setup.js');
const original=fs.readFileSync(setup,'utf8');
assert.equal(original.split('https://auth.openai.com').length,2);
fs.writeFileSync(setup,original.replace('https://auth.openai.com',local));
const manifestPath=path.join(extension,'manifest.json');
const config=JSON.parse(fs.readFileSync(manifestPath,'utf8'));
config.host_permissions.push('http://127.0.0.1/*');
fs.writeFileSync(manifestPath,JSON.stringify(config));
const server=require('http').createServer((req,res)=>{
  if(req.url!=='/log-in-or-create-account'||req.headers.host!=='127.0.0.1:18767'){res.writeHead(404).end();return;}
  res.writeHead(200,{'Content-Type':'text/html','Content-Security-Policy':"default-src 'none'"}).end('<!doctype html><title>Local diagnostic test</title><input type="email">');
});
server.listen(18767,'127.0.0.1');
const host = process.env.BUILD_FLAVOR === 'preview' ? 'tools.cockpit.preview' : 'tools.cockpit.edge';
const out = path.join(process.env.RUNNER_TEMP,'edge-receipts');
fs.mkdirSync(out);
const manifest = JSON.parse(fs.readFileSync(path.join(extension,'manifest.json'),'utf8'));
if (manifest.options_page!=='setup.html' || manifest.permissions.join()!=='nativeMessaging,webRequest' ||
    manifest.host_permissions.join()!=='https://chatgpt.com/*,https://auth.openai.com/*,http://127.0.0.1/*' ||
    manifest.content_scripts.length!==1 || manifest.content_scripts[0].matches.join()!=='https://auth.openai.com/*') throw Error('Unexpected preview extension manifest');
const id = createHash('sha256').update(Buffer.from(manifest.key, 'base64')).digest('hex').slice(0,32)
    .replace(/./g, n => String.fromCharCode(97 + parseInt(n,16)));
const expected = 'chrome-extension://'+id+'/setup.html';
const root = fs.mkdtempSync(path.join(process.env.RUNNER_TEMP,'edge-diagnostic-'));
const binary = ['ProgramFiles(x86)','ProgramFiles'].map(name=>path.join(process.env[name], 'Microsoft/Edge/Application/msedge.exe')).find(p=>fs.existsSync(p));
if(!binary) throw Error('Edge stable not installed on this runner');
const child = spawn(binary, [
  '--headless=new','--disable-gpu','--no-first-run','--disable-background-networking','--disable-sync',
  '--disable-component-update','--disable-default-apps','--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1','--no-proxy-server',
  '--remote-debugging-address=127.0.0.1','--remote-debugging-port=0','--user-data-dir='+root,
  '--disable-extensions-except='+extension,'--load-extension='+extension,'about:blank',
],{windowsHide:true,stdio:'ignore'});
const wait = ms => new Promise(r => setTimeout(r,ms));
let ws,send,sequence=0;
const receipt = {scope:'Fresh, offline Edge profile, project connection diagnostic only. No permission changes or account access.',optionsOpened:false};
async function verify(){
  let page, port;
  for(let i=0;i<80;i++){
    await wait(175);
    try{
      port = parseInt(fs.readFileSync(path.join(root,'DevToolsActivePort'),'utf8'));
      if (!Number.isInteger(port) || port<1024 || port>65535) throw Error('Bad isolated endpoint');
      const pages = await (await fetch('http://127.0.0.1:'+port+'/json',{redirect:'error'})).json();
      page = pages.find(p=>p.type==='page' && p.url==='about:blank');
      receipt.workerSeen ||= pages.some(p=>p.type==='service_worker' && p.url==='chrome-extension://'+id+'/auth-worker.mjs');
      if(page && receipt.workerSeen) break;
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
  if(upgrade){
    assert.equal(manifest.version,'0.2.10');
    assert(receipt.workerSeen);
    install();
    console.log('Updated unpacked files with previous worker still active');
  }
  await send('Page.navigate',{url:expected});
  receipt.optionsOpened=true;
  const inspect = async () => (await send('Runtime.evaluate',{returnByValue:true,expression:
    '(()=>{if(location.href!=='+JSON.stringify(expected)+')return null;const byId=id=>document.getElementById(id);return {version:chrome.runtime.getManifest().version,label:byId("installed").textContent.includes(chrome.runtime.getManifest().version),next:byId("workerHint").textContent.includes("0.2.11"),connection:byId("connection").dataset.state,privateAccess:byId("state").dataset.state,setupComplete:!byId("configure").disabled,showsScope:!!byId("scope").textContent,repairVisible:!byId("repair").hidden,extensionContext:!!chrome.runtime?.id,autofill:byId("done").dataset.state,reloadVisible:!byId("reload").hidden};})()'
  })).result.value;
  for(let i=0;i<70;i++){
    // Navigation may replace the blank document while the context is queried.
    const status=await inspect().catch(()=>null);
    if(status?.setupComplete){Object.assign(receipt,status);break;}
    await wait(125);
  }
  if (!receipt.workerSeen || !receipt.setupComplete || !receipt.extensionContext || !receipt.showsScope) throw Error('Setup did not become ready.');
  assert(receipt.label);
  if(upgrade){
    assert.equal(receipt.version,'0.2.10');
    assert.equal(receipt.autofill,'stale');
    assert(receipt.reloadVisible && receipt.next);
    console.log('Verified version mismatch and reload action in real Edge');
  }else{
    assert.equal(receipt.version,'0.2.11');
    assert.equal(receipt.autofill,'on');
    assert(!receipt.reloadVisible);
  }
  if(receipt.connection!=='on' || receipt.repairVisible || receipt.privateAccess!=='off')throw Error('No response from isolated native host');
  // Query the provisioned temporary native host from the extension's own
  // status page. Confirm the exact installed version, not only protocol support.
  const expectedVersion=JSON.parse(fs.readFileSync('package.json','utf8')).version;
  if(!/^\d+\.\d+\.\d+$/.test(expectedVersion))throw Error('No expected release version');
  const native=await send('Runtime.evaluate',{returnByValue:true,awaitPromise:true,expression:
    'location.href==='+JSON.stringify(expected)+' ? chrome.runtime.sendNativeMessage('+
      JSON.stringify(host)+', {action:"status"}) : null'});
  const reply=native.result?.value;
  if(reply?.ok!==true||reply.protocol!==2||reply.version!==expectedVersion)throw Error('Installed host version mismatch');
  receipt.nativeVersion=reply.version;
  receipt.nativeProtocol=reply.protocol;
  await send('Emulation.setDeviceMetricsOverride',{width:780,height:740,deviceScaleFactor:1,mobile:false});
  await wait(100);
  const screenshot=await send('Page.captureScreenshot',{format:'png'});
  fs.writeFileSync(path.join(out,'edge-diagnostic.png'),Buffer.from(screenshot.data,'base64'));
  const version=await (await fetch('http://127.0.0.1:'+port+'/json/version',{redirect:'error'})).json();
  if(upgrade){
    // Keep the original browser alive while runtime.reload tears down its own page.
    const spare=await send('Target.createTarget',{url:'about:blank',background:true});
    assert(spare.targetId);
    await send('Page.bringToFront');
    await wait(550);
    await send('Runtime.enable');
    const prior=ws.onmessage;
    ws.onmessage=e=>{
      const m=JSON.parse(e.data);
      if(m.method==='Runtime.consoleAPICalled'){
        const tag=m.params.args[0]?.value;
        if(['qa-click','qa-reload','qa-failed'].includes(tag))console.log(tag);
      }
      prior(e);
    };
    await send('Runtime.evaluate',{expression:'document.getElementById("reload").addEventListener("click",()=>console.log("qa-click"),true)'});
    const rect=(await send('Runtime.evaluate',{returnByValue:true,expression:
      '(()=>{if(location.href!=='+JSON.stringify(expected)+')return null;const btn=document.getElementById("reload"); if(!btn||btn.hidden||btn.disabled)return null;const r=btn.getBoundingClientRect();const x=r.x+r.width/2,y=r.y+r.height/2; if(document.elementFromPoint(x,y)!==btn)return null;return {x,y};})()'})).result.value;
    assert(rect && rect.x>0 && rect.y>0 && rect.y<740 && rect.x<780);
    await send('Input.dispatchMouseEvent',{type:'mouseMoved',...rect});
    await wait(100);
    await send('Input.dispatchMouseEvent',{type:'mousePressed',...rect,button:'left',clickCount:1});
    await Promise.race([send('Input.dispatchMouseEvent',{type:'mouseReleased',...rect,button:'left',clickCount:1}).catch(()=>{}),wait(700)]);
    await wait(3600);
    const post=await Promise.race([inspect().catch(()=>null),wait(500)]);
    if(post)console.log('Original page after click',JSON.stringify(post));
    const pages=await (await fetch('http://127.0.0.1:'+port+'/json',{redirect:'error'})).json();
    const tab=pages.find(p=>p.id===spare.targetId && p.type==='page' && p.url==='about:blank');
    assert(tab && tab.webSocketDebuggerUrl.startsWith('ws://127.0.0.1:'+port+'/devtools/page/'));
    ws.close();
    ws=new WebSocket(tab.webSocketDebuggerUrl);
    await new Promise((r,j)=>{ws.onopen=r;ws.onerror=j;});
    ws.onmessage=e=>{
      const m=JSON.parse(e.data), call=pending.get(m.id);
      if(!call)return;
      pending.delete(m.id);
      m.error?call.reject(Error('Request failed')):call.resolve(m.result);
    };
    await send('Page.navigate',{url:expected});
    let status;
    for(let i=0;i<80;i++){
      await wait(150);
      status=await inspect().catch(()=>null);
      if(status?.setupComplete && status.version==='0.2.11')break;
    }
    console.log('New page after reload',JSON.stringify(status));
    assert.equal(status?.version,'0.2.11');
    assert.equal(status?.autofill,'on');
    assert.equal(status?.connection,'on');
    assert.equal(status?.privateAccess,'off');
    assert(!status.reloadVisible && status.label);
    receipt.upgradeChecked=true;
    console.log('Confirmed worker and host ready at 0.2.11 after in-browser reload, with private access unchanged');
  }
  const readStatus=async()=> (await send('Runtime.evaluate',{returnByValue:true,awaitPromise:true,expression:
    '(async()=>{if(location.href!=='+JSON.stringify(expected)+')return null;await check();const n=document.getElementById("pageStatus");return {visible:!n.hidden,inactive:/No active sign-in for this tab|本页没有有效的登录会话/.test(n.textContent),noLink:!n.textContent.includes("http")};})()'
  })).result.value;
  const off=await readStatus();
  assert(off&&!off.visible);
  const testTab=await send('Target.createTarget',{url:local+'/log-in-or-create-account',background:false});
  await wait(900);
  await send('Target.activateTarget',{targetId:testTab.targetId});
  await wait(400);
  const live=await readStatus();
  assert(live?.visible && live.inactive && live.noLink);
  console.log('Confirmed current-tab diagnostic in Edge for an unbound sign-in document');
  await send('Target.closeTarget',{targetId:testTab.targetId});
  await wait(300);
  const hidden=await readStatus();
  assert(hidden&&!hidden.visible);
  console.log('Confirmed the status clears on return to another tab');
  receipt.browser=version.Browser;receipt.checked=true;
}
const timer=setTimeout(()=>{child.kill();process.exit(2)},55000);
verify().catch(e=>{receipt.error=e.message;process.exitCode=1}).finally(async()=>{
  if(send) await Promise.race([send('Browser.close').catch(()=>{}),wait(700)]);
  ws?.close();await wait(500);
  if(child.exitCode===null) child.kill();
  clearTimeout(timer);server.close();
  fs.writeFileSync(path.join(out,'edge-diagnostic.json'),JSON.stringify(receipt,null,2));
  console.log(JSON.stringify(receipt));
});
