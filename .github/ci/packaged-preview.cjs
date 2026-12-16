// Fork-only UI regression against the untouched CI archive. Never point this
// at an installed application, real profile, browser login or external website.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {spawn} = require('node:child_process');
const {execFileSync} = require('node:child_process');
const {createHash,createHmac} = require('node:crypto');
const {setTimeout:wait} = require('node:timers/promises');
const env = process.env;
assert.equal(env.GITHUB_REPOSITORY,'xydadada/cockpit-tools');
assert.equal(env.GITHUB_REF,'refs/heads/codex/preview-ui-19f0');
assert.equal(env.RUNNER_ENVIRONMENT,'github-hosted');
assert.equal(process.platform,'win32');
const temp = env.RUNNER_TEMP;
const {chromium} = require(path.join(temp,'driver/package'));
const folder = path.join(temp,'preview');
const exe = path.join(folder,'cockpit-tools.exe');
const meta = JSON.parse(fs.readFileSync(path.join(folder,'preview.json'),'utf8'));
const sha = file => createHash('sha256').update(fs.readFileSync(file)).digest('hex');
assert.equal(meta.source,'19f0b21d968689adf5c3bfdc7d10bb2e56a682c7');
assert.equal(meta.identifier,'com.jlcodes.cockpit-tools.local-preview');
assert.equal(sha(exe),'126c320b89d8996609fb5529e49cb200f174a7c18e5c683dfc3d7e7af3f984e8');
assert.equal(Object.keys(meta.files).length,36);
for(const [file,digest] of Object.entries(meta.files)) {
  const target = path.resolve(folder,file);
  assert(target.startsWith(folder+path.sep));
  assert.equal(sha(target),digest);
}
console.log('Verified preview',meta.source,sha(exe));
const root = fs.mkdtempSync(path.join(temp,'ui-check-'));
const data = path.join(root,'Cockpit Tools Preview','Data');
const details = path.join(data,'codex_accounts');
// Microsoft documents an application-scoped value as an alternative to a
// process environment flag. Only set it on this disposable hosted machine.
function configureTestProcess(port) {
  const cmd=String.raw`
    $ErrorActionPreference='Stop'
    if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted') {throw 'Hosted Windows only'}
    $key=[Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Software\Policies\Microsoft\Edge\WebView2\AdditionalBrowserArguments')
    try {
      $name='cockpit-tools.exe'
      $arg='--remote-debugging-port='+$env:PREVIEW_TEST_PORT
      if ($env:PREVIEW_TEST_DONE -eq 'yes') {
        if ($key.GetValue($name) -cne $arg) {throw 'Value changed'}
        $key.DeleteValue($name)
      } else {
        if ($key.GetValueNames() -contains $name) {throw 'Existing configuration'}
        $key.SetValue($name,$arg)
      }
    } finally { $key.Dispose() }
  `;
  return done=>execFileSync('pwsh',['-NoProfile','-Command',cmd],{stdio:'pipe',env:{...env,PREVIEW_TEST_PORT:String(port),PREVIEW_TEST_DONE:done?'yes':'no'}});
}
const group = 'Preview test group';
const a = ['amber-ui@example.invalid','offline-first-qa','JBSWY3DPEHPK3PXP'];
const b = ['birch-ui@example.invalid','offline-second-qa','GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ'];
const row = item => item.join('----');
const login = '.codex-account-add-modal';
let stage = 'launch', count = 0;
function pass(label) { console.log('PASS',++count,label); }
function checkDisk(){
  const files=fs.readdirSync(details).filter(f=>f.endsWith('.json')).sort();
  assert.equal(files.length,2);
  for(const file of files) {
    const body = fs.readFileSync(path.join(details,file),'utf8');
    assert(body.includes('ciphertext'));
    for (const text of [a[1],a[2],b[1],b[2]]) assert(!body.includes(text));
  }
  assert(fs.existsSync(path.join(data,'codex_accounts.sqlite')));
  return files;
}
async function run(phase){
  stage='start '+phase;
  const profile=path.join(root,'webview-'+phase);
  fs.mkdirSync(profile);
  const socket=require('node:net').createServer();
  await new Promise((resolve,reject)=>socket.once('error',reject).listen(0,'127.0.0.1',resolve));
  const port=socket.address().port;
  await new Promise(resolve=>socket.close(resolve));
  const configure=configureTestProcess(port);
  configure(false);
  const child=spawn(exe,[],{cwd:folder,windowsHide:true,stdio:'ignore',env:{
    ...env,LOCALAPPDATA:root,WEBVIEW2_USER_DATA_FOLDER:profile
  }});
  let browser,page;
  const stopped = new Promise(resolve=>child.once('exit',resolve));
  try {
    stage='local preview webview '+phase;
    let ready=false, endpoint, diagnostic='not reached';
    for(let n=0;n<120;n++) {
      if(child.exitCode!==null) throw Error('preview exited');
      try {
        const info=await fetch('http://127.0.0.1:'+port+'/json/version',{redirect:'error',signal:AbortSignal.timeout(1000)});
        diagnostic='HTTP '+info.status;
        const config=await info.json();
        diagnostic+=' socket '+typeof config.webSocketDebuggerUrl;
        const address=new URL(config.webSocketDebuggerUrl);
        const base=address.pathname.split('/').slice(0,3).join('/');
        diagnostic+=' '+address.protocol+' loopback '+['127.0.0.1','localhost'].includes(address.hostname)+' port match '+(Number(address.port)===port)+' browser '+(base==='/devtools/browser');
        if(address.protocol==='ws:' && ['127.0.0.1','localhost'].includes(address.hostname) && Number(address.port)===port && base==='/devtools/browser') {
          address.hostname='127.0.0.1';endpoint=address.href;ready=true;break;
        }
      } catch (err) { diagnostic=err.name+' '+(err.cause?.code||diagnostic); }
      await wait(200);
    }
    console.log('Started own preview',phase,'profile initialized',fs.readdirSync(profile).length>0,'data initialized',fs.existsSync(data),'endpoint ready',ready,diagnostic.slice(0,150));
    if(!ready){
      const cmd="$p = @(Get-CimInstance Win32_Process -Filter \"Name='msedgewebview2.exe'\"); [PSCustomObject]@{runtime=$p.Count;withTestPort=@($p|Where-Object { $_.CommandLine -match '--remote-debugging-port="+port+"( |$)' }).Count;listening=@(Get-NetTCPConnection -LocalPort "+port+" -State Listen -ErrorAction SilentlyContinue).Count;inProfile=@($p|Where-Object { $_.CommandLine -like '*ui-check-*' }).Count;version=($p|Select-Object -First 1|ForEach-Object {(Get-Item $_.ExecutablePath).VersionInfo.FileVersion})} | ConvertTo-Json -Compress";
      console.log('Diagnostics',require('node:child_process').execFileSync('pwsh',['-NoProfile','-Command',cmd],{encoding:'utf8'}).trim());
    }
    assert(ready);
    stage='attach to local WebView2 '+phase;
    browser=await chromium.connectOverCDP(endpoint,{timeout:15000});
    stage='locate bundled app '+phase;
    for(let n=0;n<150;n++){
      const pages=browser.contexts().flatMap(c=>c.pages());
      page=pages.find(p=>/^https?:\/\/tauri\.localhost\/(?:index\.html)?(?:[?#]|$)/.test(p.url()));
      if(page) break;
      await wait(200);
    }
    assert(page);
    await page.context().route(/^https?:\/\/(?!tauri\.localhost\/|ipc\.localhost\/)/,route=>route.abort());
    page.setDefaultTimeout(12000);
    const ui=sel=>page.locator(sel);
    stage='open Codex '+phase;
    const nav=ui('.nav-item[title="Codex"]:visible').first();
    await nav.waitFor();
    await wait(800);
    const dismiss=async sel=>{const btn=ui(sel).first();if(await btn.isVisible())await btn.click();};
    await dismiss('.announcement-modal-overlay .modal-close');
    if(!await ui('.toolbar-right [data-guide-add]:visible').count() || !await ui('.nav-item.active[title="Codex"]').count()) await nav.click();
    const pasteButton=ui('.toolbar-right button:has(svg.lucide-clipboard-paste):visible').first();
    await pasteButton.waitFor();
    await wait(500);
    await dismiss('.account-guide-heading button:visible');
    pass('opened Codex in packaged desktop '+phase);
    stage='paste shortcut '+phase;
    await pasteButton.click();
    const input=ui('#codex-paste-accounts');
    await input.waitFor();
    const submit=ui('.codex-account-paste > button.btn-primary');
    if(phase===1){
      stage='malformed line';
      await input.fill(row(a)+'\n\n'+b[0]+'----incomplete');
      await ui('#codex-paste-accounts[aria-invalid=true]').waitFor();
      assert(await submit.isDisabled());
      await ui('.codex-paste-locate').click();
      assert(await input.evaluate(el=>el.selectionStart===el.value.lastIndexOf('\n')+1 && el.selectionEnd===el.value.length));
      pass('invalid row blocked and located');
    }
    stage='input and duplicate preview '+phase;
    await input.fill((phase===1?[a,b,a]:[b,a,b]).map(row).join('\r\n\r\n'));
    await ui('.codex-paste-routing select').first().waitFor();
    assert.equal(await input.evaluate(el=>getComputedStyle(el).webkitTextSecurity),'disc');
    const pick=ui('.codex-paste-routing select').first();
    assert.equal(await pick.inputValue(),'-1');
    assert.equal(await pick.locator('option').count(),3);
    assert.equal(await ui('.codex-paste-routing select').count(),1);
    pass('masked three rows, two unique records, no automatic launch '+phase);
    if(phase===1) {
      stage='assign a new group';
      await ui('.codex-login-groups summary').click();
      await ui('.codex-login-create-group input').fill(group);
      await ui('.codex-login-create-group button').click();
      await ui('.codex-login-groups summary').filter({hasText:group}).waitFor();
      await ui('.codex-login-groups summary').click();
      pass('created and selected a new group');
    }
    stage='save without opening sign-in '+phase;
    await submit.click();
    await ui('.codex-paste-recent').waitFor();
    assert.equal(await input.inputValue(),'');
    assert.equal(await ui('.codex-paste-recent select').first().locator('option').count(),3);
    assert(await ui('.codex-paste-recent button.btn-primary').isDisabled());
    const modes=await ui('.codex-paste-recent select').last().locator('option').evaluateAll(items=>items.map(o=>o.value));
    assert(['cockpit','edge','edge-private'].every(s=>modes.includes(s)));
    pass('save-only completed and three launch choices present '+phase);
    stage='check encrypted files '+phase;
    const files=checkDisk();
    pass('two encrypted account details and SQLite index '+phase);
    await ui(login+' .modal-header .modal-close').click();
    if(phase===2){
      stage='open account chooser';
      await ui('.toolbar-right [data-guide-add]:visible').first().click();
      await ui(login+' [data-guide-methods] button').nth(1).click();
      const field=ui('.codex-login-picker input');
      await field.fill(group);
      const options=ui('.codex-login-options [role=option]');
      await options.first().waitFor();
      assert.equal(await options.count(),2);
      await field.fill('birch-ui');
      await page.waitForFunction(()=>document.querySelectorAll('.codex-login-options [role=option]').length===1);
      await options.first().click();
      await ui('.codex-selected-login .codex-login-groups summary').filter({hasText:group}).waitFor();
      pass('reopened account and searched by group then email');
      stage='check test-vector timer';
      const toggle=ui('.codex-login-otp button');
      await toggle.waitFor();
      assert.equal(await toggle.getAttribute('aria-pressed'),'false');
      await toggle.click();
      const code=ui('.codex-login-code strong');
      await code.waitFor();
      let first;
      for(let n=0;n<45;n++){
        const t=Math.floor(Date.now()/1000);
        if(t%30>0 && t%30<26){
          const buf=Buffer.alloc(8);
          buf.writeBigUInt64BE(BigInt(Math.floor(t/30)));
          const hash=createHmac('sha1',Buffer.from('12345678901234567890')).update(buf).digest();
          const expected=String((hash.readUInt32BE(hash[19]&15)&0x7fffffff)%1000000).padStart(6,'0');
          if((await code.textContent())===expected){
            const timer=await ui('.codex-login-code small').textContent();
            if(first && first!==timer) break;
            if(!first) first=timer;
          }
        }
        await wait(250);
        if(n===44) throw Error('timer check failed');
      }
      pass('independent public vector matched on two countdown ticks');
      await ui('.codex-selected-login .codex-login-selection button').click();
      await field.waitFor();
      assert.equal(await code.count(),0);
      pass('switching accounts cleared the displayed code');
      await ui(login+' .modal-header .modal-close').click();
    }
    return files;
  } catch(e) {
    // Do not print Playwright call arguments, UI values or application logs.
    console.error('Failure at',stage,'type',e.name);
    if(page && /^https?:\/\/tauri\.localhost\//.test(page.url())){
      const flags=await page.evaluate(()=>['.nav-item','.nav-item[title="Codex"]','.modal-overlay','[data-guide-add]','.toolbar-right','.account-guide-heading','.codex-account-add-modal','.codex-account-paste','.codex-paste-recent','.codex-login-picker','.codex-login-otp'].map(s=>[s,document.querySelectorAll(s).length])).catch(()=>[]);
      console.log('UI counts',JSON.stringify(flags));
    }
    throw Error('Preview regression not complete');
  } finally {
    if(browser) await browser.close().catch(()=>{});
    if(child.exitCode===null)child.kill();
    await Promise.race([stopped,wait(5000)]);
    configure(true);
  }
}
(async()=>{
  const files=await run(1);
  await wait(1700);
  const reopened=await run(2);
  assert.deepEqual(reopened,files);
  pass('same two record IDs survived process restart and reverse-order import');
  console.log('Complete:',count,'checks. No external sign-in or token exchange.');
})().catch(()=>{console.error('Incomplete at',stage);process.exitCode=1;});
