// Only inspect the public home page. Do not sign in, follow links, record
// page contents, take screenshots or interact with a verification prompt.
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {spawn} = require('node:child_process');
const {setTimeout: wait} = require('node:timers/promises');
const mode = process.argv[2];
assert(['normal','inprivate'].includes(mode));
assert.equal(process.env.RUNNER_ENVIRONMENT,'github-hosted');
assert.equal(process.env.GITHUB_REPOSITORY,'xydadada/cockpit-tools');
assert.equal(process.env.GITHUB_REF,'refs/heads/codex/edge-public-page');
const profile = fs.mkdtempSync(path.join(process.env.RUNNER_TEMP,'public-home-'));
const exe = path.join(process.env['ProgramFiles(x86)'],'Microsoft/Edge/Application/msedge.exe');
const child = spawn(exe, [
  '--no-first-run','--disable-sync','--user-data-dir='+profile,
  '--remote-debugging-address=127.0.0.1','--remote-debugging-port=0',
  ...(mode === 'inprivate' ? ['--inprivate'] : []),'--new-window','https://chatgpt.com/'
], {stdio:'ignore'});
let ws, stage='launch';
const probe = () => {
  if (location.origin !== 'https://chatgpt.com') return 'outside-home-origin';
  const visible = el => el.getClientRects().length && getComputedStyle(el).visibility !== 'hidden';
  const content = document.body?.innerText || '';
  if (/just a moment|checking your browser|verify you are human|security verification|are you a robot|unusual activity|attention required/i.test(document.title+' '+content.slice(0,1000))
      || [...document.querySelectorAll('iframe[src*="challenges.cloudflare.com"]')].some(visible)) return 'challenge';
  if (/access denied|you have been blocked|unable to load site|blocked by your network/i.test(content.slice(0,1000))) return 'access-blocked';
  const entry=[...document.querySelectorAll('button,a,[role="button"]')].some(el =>
    visible(el) && (/^(log in|sign in|登录)$/i.test((el.innerText || el.getAttribute('aria-label') || '').trim())
      || el.getAttribute('data-testid')==='login-button'));
  return entry ? 'login-visible' : 'no-login-entry';
};
async function check(){
  let target,port;
  for(let i=0;i<65 && !target;i++){
    await wait(400);
    try{
      port=Number(fs.readFileSync(path.join(profile,'DevToolsActivePort'),'utf8').split(/\r?\n/)[0]);
      if(!Number.isInteger(port)||port<1024||port>65535) continue;
      const pages=await fetch('http://127.0.0.1:'+port+'/json/list',{redirect:'error',signal:AbortSignal.timeout(2000)}).then(r=>r.json());
      target=pages.find(p=>p.type==='page' && new URL(p.url).origin==='https://chatgpt.com');
    }catch{}
  }
  if(!target) throw Error('public page unavailable');
  stage='observe';
  assert(target.webSocketDebuggerUrl.startsWith('ws://127.0.0.1:'+port+'/devtools/page/'));
  ws=new WebSocket(target.webSocketDebuggerUrl);
  await new Promise((ok,no)=>{ws.onopen=ok;ws.onerror=()=>no(Error('socket'));});
  let result='loading';
  for(let id=1;id<=35;id++){
    const answer=await new Promise(resolve=>{
      const timeout=setTimeout(()=>resolve(null),1500);
      ws.onmessage=ev=>{
        const msg=JSON.parse(ev.data);
        if(msg.id===id){clearTimeout(timeout);resolve(msg.result?.result?.value);}
      };
      ws.send(JSON.stringify({id,method:'Runtime.evaluate',params:{expression:'('+probe.toString()+')()',returnByValue:true}}));
    });
    if(answer)result=answer;
    if(['login-visible','challenge','access-blocked'].includes(result))break;
    await wait(650);
  }
  console.log(JSON.stringify({mode,result,credentialsSupplied:false,clicked:false}));
  if(result!=='login-visible')process.exitCode=1;
}
check().catch(()=>{console.error('Public page check unavailable at '+stage);process.exitCode=1;})
  .finally(()=>{ws?.close();if(child.exitCode===null)child.kill();});
