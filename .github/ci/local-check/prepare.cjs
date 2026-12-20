'use strict';
const fs=require('node:fs');
const path=require('node:path');
const assert=require('node:assert/strict');
const crypto=require('node:crypto');
const cp=require('node:child_process');
const sha='fff21ba8a89ab9197f98d003ef56329416ab8b4b';
const root=path.resolve(__dirname,'../../..');
const repo=root;
const write=process.argv[2]==='prepare';
assert.equal(process.platform,'win32');
if(write){
  assert.equal(process.env.GITHUB_REPOSITORY,'xydadada/cockpit-tools');
  assert.equal(process.env.GITHUB_REF,'refs/heads/codex/qa-local-fff21ba8');
  assert.equal(process.env.RUNNER_ENVIRONMENT,'github-hosted');
  assert.equal(path.resolve(process.env.GITHUB_WORKSPACE),root);
  const git=(...args)=>cp.execFileSync('git',args,{cwd:root,encoding:'utf8'}).trim();
  assert.equal(git('rev-parse','HEAD'),process.env.GITHUB_SHA);
  assert.equal(git('merge-base',sha,'HEAD'),sha);
  assert.equal(git('status','--porcelain','--untracked-files=no'),'');
  assert.deepEqual(git('diff','--no-renames','--name-only',sha,'HEAD').split(/\r?\n/).sort(),[
    '.github/ci/local-check/fixture.rs','.github/ci/local-check/prepare.cjs','.github/workflows/local-check.yml'
  ]);
}else assert.equal(process.argv[2],'check');
const changes=new Map();
const hash=x=>crypto.createHash('sha256').update(x).digest('hex');
function fromProduct(file){
 const expected=cp.execFileSync('git',['-C',repo,'show',sha+':'+file],{maxBuffer:8*1024*1024});
 const f=path.join(root,file); assert.equal(fs.realpathSync(f),f);
 assert.deepEqual(hash(fs.readFileSync(f,'utf8').replaceAll('\r\n','\n')),hash(expected.toString('utf8').replaceAll('\r\n','\n')),file+' modified before test preparation');
 return expected.toString('utf8').replaceAll('\r\n','\n');
}
function edit(file,pairs){
 let text=changes.get(file)??fromProduct(file);
 for(const [a,b,n=1] of pairs){assert.equal(text.split(a).length-1,n,'Unexpected source '+file+' '+a);text=text.replaceAll(a,()=>b);}
 changes.set(file,text);
}
const src = 'src-tauri/src/';
const mod = src + 'modules/';
const hosted = 'http://127.0.0.1:18761';
const auth = 'http://127.0.0.1:18762';
const launch = '/codex/desktop-auth';
edit(mod+'codex_oauth.rs', [
  ['"https://auth.openai.com/oauth/authorize"', '"'+auth+'/oauth/authorize"', 2],
  ['"https://auth.openai.com/oauth/token"', '"'+auth+'/oauth/token"'],
  ['"https://chatgpt.com'+launch+'"', '"'+hosted+launch+'"'],
  ['link.scheme() != "https"\n        || link.host_str() != Some("chatgpt.com")', 'link.origin().ascii_serialization() != "'+hosted+'"'],
  ['mod callback;', 'mod callback;\n#[path = "local_flow_fixture.rs"]\npub(crate) mod local_flow_fixture;'],
  ['    let client = builder.build().map_err(|_| "PROXY_OAUTH_UNAVAILABLE")?;', '    let client = builder.no_proxy().redirect(reqwest::redirect::Policy::none()).build().map_err(|_| "PROXY_OAUTH_UNAVAILABLE")?;'],
  ['        std::process::Command::new(&path)\n            .creation_flags(0x08000000)\n            .args(kind.launch_args(auth_url))', '        if id != "edge" {return Err("Offline Edge only".into());}\n        std::process::Command::new(&path)\n            .creation_flags(0x08000000)\n            .args(local_flow_fixture::edge_args(auth_url,true)?)\n            .args(kind.launch_args(auth_url))'],
  ['let allowed = matches!(url.scheme(), "https" | "about");', 'let allowed = matches!(url.origin().ascii_serialization().as_str(), "'+hosted+'" | "'+auth+'") || url.as_str() == "about:blank";'],
]);
edit(mod+'codex_login_fields.rs', [
  ['url.scheme() == "https"\n        && url.host_str() == Some("auth.openai.com")\n        && url.port().is_none()', 'url.origin().ascii_serialization() == "'+auth+'"'],
]);
edit(mod+'codex_login_autofill.rs', [
  ['url.scheme() == "https"\n                    && url.host_str() == Some("chatgpt.com")\n                    && url.port().is_none()', 'url.origin().ascii_serialization() == "'+hosted+'"'],
  ['https://auth.openai.com',auth],
]);
for (const file of ['login-fields.js','selection.mjs','auth-worker.mjs']) {
  const pairs = [['https://auth.openai.com',auth],['"https:"','"http:"']];
  if (file === 'auth-worker.mjs') pairs.push(['https://chatgpt.com'+launch,hosted+launch]);
  edit('extensions/edge/'+file,pairs);
}
edit('extensions/edge/manifest.json', [
  ['"https://chatgpt.com/*",\n    "https://auth.openai.com/*"','"http://127.0.0.1/*"'],
  ['"https://auth.openai.com/*"','"http://127.0.0.1/*"'],
]);

edit(mod+'authorization_browser.rs', [
 ['    command\n        .arg(url.as_str())','    if id != "edge" {return Err(UNAVAILABLE.into());}\n    command.args(crate::modules::codex_oauth::local_flow_fixture::edge_args(url.as_str(),false)?);\n    command\n        .arg(url.as_str())']
]);
edit(mod+'codex_auth_diagnostic.rs', [['if !crate::modules::account::is_dev_profile() {','if true {']]);
for(const file of ['setup.js','auth-worker.mjs'])edit('extensions/edge/'+file,[['tools.cockpit.edge','tools.cockpit.test_focusoffline']]);
const main=src+'main.rs';fromProduct(main);
changes.set(main,`fn main() {
    if std::env::current_exe().ok().and_then(|p|p.file_name().map(|f| f.to_owned())).as_deref() != Some(std::ffi::OsStr::new("cockpit-tools.exe")) { std::process::exit(64); }
    if let Some(code) = antigravity_cockpit_tools_lib::try_run_edge_host() {
        std::process::exit(code);
    }
    antigravity_cockpit_tools_lib::run_local_flow();
}
`);
const lib=src+'lib.rs';changes.set(lib,fromProduct(lib)+'\npub fn run_local_flow() { modules::codex_oauth::local_flow_fixture::run(); }\n');
const fixture=mod+'local_flow_fixture.rs';assert(!fs.existsSync(path.join(root,fixture)));
changes.set(fixture,fs.readFileSync(path.join(__dirname,'fixture.rs'),'utf8'));
const manifest={revision:sha,files:{}};
for(const [file,text] of changes){
 const p=path.resolve(root,file);assert(p.startsWith(root+path.sep)); assert.equal(fs.realpathSync(path.dirname(p)),path.dirname(p));
 manifest.files[file]=hash(text);
 if(write)fs.writeFileSync(p,text);
}
if(write)fs.writeFileSync(path.join(process.env.RUNNER_TEMP,'generated.json'),JSON.stringify(manifest,null,2)+'\n',{flag:'wx'});
console.log(write?'Prepared':'Checked',changes.size,'offline-only substitutions against',sha);
