// Serve the unmodified launch page only. No OAuth provider, profiles or secrets.
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const assert = require('node:assert/strict');
const env=process.env;
assert.equal(env.GITHUB_REPOSITORY,'xydadada/cockpit-tools');
assert.equal(env.RUNNER_ENVIRONMENT,'github-hosted');
assert.equal(env.GITHUB_REF,'refs/heads/codex/edge-flyout-22561739');
const content=fs.readFileSync('src-tauri/src/modules/codex_edge_launch.rs','utf8');
const html=content.match(/const PAGE: &str = r#"([\s\S]*?)"#;/)[1].replace('__REMAINING_MS__','45000');
assert(html.includes('navigator.userActivation.isActive'));
const marker=path.join(env.RUNNER_TEMP,'edge-flyout-state');
let start;
const srv=http.createServer((req,res)=>{
  const h=req.headers;
  const valid=h.host==='127.0.0.1:18771' && req.method==='GET' && h['sec-fetch-mode']==='navigate' && h['sec-fetch-dest']==='document';
  const send=(status,body)=>res.writeHead(status,{'content-type':'text/html; charset=utf-8','cache-control':'no-store','referrer-policy':'no-referrer','content-security-policy':"default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; form-action 'none'; base-uri 'none'; frame-ancestors 'none'"}).end(body);
  if(valid && !start && req.url==='/qa/' && h['sec-fetch-site']==='none'){
    start=Date.now(); fs.writeFileSync(marker,'waiting'); return send(200,html);
  }
  if(valid && start && req.url==='/qa/continue' && h['sec-fetch-site']==='same-origin'){
    const wait=Date.now()-start;
    fs.writeFileSync(marker, wait>8000 && wait<45000 && fs.readFileSync(marker,'utf8')==='waiting'?'continued':'unexpected');
    return send(200,'<!doctype html><title>Offline recovery finished</title>Done');
  }
  send(404,'');
});
srv.listen(18771,'127.0.0.1',()=>fs.writeFileSync(marker,'ready'));
setTimeout(()=>process.exit(1),80000);
