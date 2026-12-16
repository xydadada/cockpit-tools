// Disposable fork job only. The checkout is never packaged or uploaded.
// Use the real account store, login window, field routines, session, loopback
// listener and desktop event. The identity-provider pages are local fixtures.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const root = path.resolve(__dirname, "../../..");
const write = process.argv[2] === "prepare";
if (write) {
  assert.equal(process.env.RUNNER_ENVIRONMENT, "github-hosted");
  assert.equal(process.env.GITHUB_REPOSITORY, "xydadada/cockpit-tools");
  assert.equal(process.env.GITHUB_REF, "refs/heads/codex/password-manager-windows-ci");
  assert.equal(process.env.GITHUB_EVENT_NAME, "push");
  assert.equal(path.resolve(process.env.GITHUB_WORKSPACE), root);
  assert.equal(process.platform, "win32");
} else {
  assert.equal(process.argv[2], "check");
}
const read = name => fs.readFileSync(path.join(root, name), "utf8").replaceAll("\r\n", "\n");
const save = (name, text) => { if (write) fs.writeFileSync(path.join(root, name), text); };
function edit(file, pairs) {
  let content = read(file);
  for (const [before, after] of pairs) {
    assert.equal(content.split(before).length, 2, "Unexpected source " + file + ": " + before);
    content = content.replace(before, () => after);
  }
  save(file, content);
}
const origin = "crate::modules::codex_oauth::webview_fixture::origin()";
const src = "src-tauri/src/";
const mod = src + "modules/";
const fixture = ".github/ci/webview-flow/";
save(src + "main.rs", "fn main() { antigravity_cockpit_tools_lib::run_offline_webview() }\n");
save(src + "lib.rs", read(src + "lib.rs") +
  "\npub fn run_offline_webview() { modules::codex_oauth::webview_fixture::run() }\n");
save(mod + "webview_fixture.rs", read(fixture + "fixture.rs"));
save(mod + "webview_form.html", read(fixture + "form.html"));
edit(mod + "codex_oauth.rs", [
  ['mod callback;', 'mod callback;\n#[path = "webview_fixture.rs"]\npub(crate) mod webview_fixture;'],
  // Only substitute the destination after checking the selection and the
  // generated, hinted authorization URL. No external page can navigate.
  ['        "Codex OAuth",\n        parsed,', '        "Offline WebView2 test",\n        webview_fixture::local_page(parsed),'],
  ['let allowed = matches!(url.scheme(), "https" | "about");',
    'let allowed = url.origin().ascii_serialization() == webview_fixture::origin() || url.as_str() == "about:blank";'],
]);
edit(mod + "codex_login_fields.rs", [
  ['url.scheme() == "https"', 'url.scheme() == "http"'],
  ['Some("auth.openai.com")', 'Some("127.0.0.1")'],
  ['url.port().is_none()', 'url.origin().ascii_serialization() == ' + origin],
]);
// Use the exact same ephemeral origin for native and DOM checks.
const fieldSource = 'let fields = FIELDS.replace("https://auth.openai.com", ' + origin + ');';
edit(mod + "codex_login_autofill.rs", [
  ['let inspect = format!(', fieldSource + '\n        let inspect = format!('],
  ['let require_email = self.email.is_some();',
    'let require_email = self.email.is_some();\n        ' + fieldSource + '\n        let local = ' + origin + ';'],
  ["location.origin !== 'https://auth.openai.com'", "location.origin !== '{local}'"],
  ['({FIELDS})(); const target', '({fields})(); const target'],
  ['({FIELDS})(); return {clock}', '({fields})(); return {clock}'],
]);
edit("extensions/edge/login-fields.js", [
  ['current.protocol !== "https:"', 'current.protocol !== "http:"'],
]);
console.log("WebView2 fixture source boundaries checked. No hosted login or token exchange.");
