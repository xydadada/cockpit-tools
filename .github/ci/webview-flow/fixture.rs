//! Compiled only inside the disposable fork checkout. A real WebView2 receives
//! a synthetic record from the encrypted desktop store, follows a local form,
//! and navigates to the actual listener. Never exchange the fixture code.
use super::*;
use crate::modules::codex_account;
use std::{env, path::PathBuf, thread};
use tauri::Listener;

const EMAIL: &str = "local+flow@example.invalid";
const PASSWORD: &str = "offline-only-中文!";
const VECTOR: &str = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ";
const CODE: &str = "offline-receipt-only";

static ORIGIN: std::sync::OnceLock<String> = std::sync::OnceLock::new();

pub(crate) fn origin() -> &'static str {
    ORIGIN.get().expect("local server must be running")
}

pub(super) fn local_page(hosted: Url) -> Url {
    let (_, inner) = hosted
        .query_pairs()
        .find(|(k, _)| k == "authorize_url")
        .unwrap();
    let url = Url::parse(&inner).unwrap();
    assert!(url
        .query_pairs()
        .any(|(key, value)| key == "login_hint" && value == EMAIL));
    Url::parse(&format!("{}/log-in", origin())).unwrap()
}

fn form_server(server: tiny_http::Server, callback: String) {
    use tiny_http::{Header, Method, Response};
    let pages = [
        (
            "/log-in",
            r#"<input type="email" name="email" autocomplete="username">"#,
            "/log-in/password",
        ),
        (
            "/log-in/password",
            r#"<p>local+flow@example.invalid</p><input type="password" autocomplete="current-password">"#,
            "/mfa-challenge/totp",
        ),
        (
            "/mfa-challenge/totp",
            r#"<p>Authenticator app</p><input name="totp" inputmode="numeric" autocomplete="one-time-code">"#,
            callback.as_str(),
        ),
    ];
    let mut page = 0;
    for request in server.incoming_requests() {
        if request.url() == "/favicon.ico" {
            let _ = request.respond(Response::empty(204));
            continue;
        }
        if request.method() != &Method::Get || page >= pages.len() || request.url() != pages[page].0
        {
            eprintln!("WEBVIEW: unexpected navigation or submission at stage {page}");
            std::process::exit(4);
        }
        let (path, field, next) = pages[page];
        let body = include_str!("webview_form.html")
            .replace("__FIELD__", field)
            .replace("__NEXT__", &serde_json::to_string(next).unwrap());
        println!("WEBVIEW: {path}");
        request
            .respond(
                Response::from_string(body)
                    .with_header(
                        Header::from_bytes("Content-Type", "text/html; charset=utf-8").unwrap(),
                    )
                    .with_header(Header::from_bytes("Cache-Control", "no-store").unwrap()),
            )
            .unwrap();
        page += 1;
    }
}

pub(crate) fn run() {
    assert_eq!(env::var("RUNNER_ENVIRONMENT").unwrap(), "github-hosted");
    assert_eq!(
        env::var("GITHUB_REPOSITORY").unwrap(),
        "xydadada/cockpit-tools"
    );
    let dir = PathBuf::from(env::var_os("RUNNER_TEMP").unwrap()).join("webview-flow");
    assert!(dir.is_absolute() && !dir.exists());
    assert_eq!(crate::modules::account::resolve_data_dir().unwrap(), dir);
    assert_eq!(crate::modules::account::get_data_dir().unwrap(), dir);
    assert!(!dirs::data_local_dir()
        .unwrap()
        .join("com.antigravity.cockpit-tools")
        .exists());
    // Keep the OS-assigned port bound from discovery through the last page.
    let socket = TcpListener::bind(("127.0.0.1", 0)).expect("bind test listener");
    ORIGIN
        .set(format!("http://{}", socket.local_addr().unwrap()))
        .unwrap();
    let server = tiny_http::Server::from_listener(socket, None).expect("start form server");
    thread::spawn(|| {
        thread::sleep(Duration::from_secs(55));
        eprintln!("WEBVIEW: timed out before the desktop received a callback");
        std::process::exit(3);
    });
    let selected =
        codex_account::import_pasted_login(EMAIL.into(), PASSWORD.into(), VECTOR.into()).unwrap();
    assert!(!selected.existing);
    let bytes = fs::read_to_string(
        dir.join("codex_accounts")
            .join(format!("{}.json", selected.id)),
    )
    .unwrap();
    assert!(bytes.contains("ciphertext") && !bytes.contains(PASSWORD) && !bytes.contains(VECTOR));
    let mut context = crate::create_app_context();
    context.config_mut().identifier = "tools.cockpit.disposable-webview".into();
    context.config_mut().app.windows.clear();
    let app = tauri::Builder::default()
        .setup(move |app| {
            let handle = app.handle().clone();
            let choice = SavedLogin {
                id: selected.id.clone(),
                email: EMAIL.into(),
            };
            let login = tauri::async_runtime::block_on(start_oauth_login(
                handle.clone(),
                None,
                None,
                Some(choice.clone()),
            ))
            .unwrap();
            let callback = {
                let pending = OAUTH_STATE.lock().unwrap();
                let state = pending.as_ref().unwrap();
                assert_eq!(state.login_id, login.login_id);
                format!("{}?state={}&code={CODE}", state.redirect_uri, state.state)
            };
            thread::spawn(move || form_server(server, callback));
            let expected = login.login_id.clone();
            let done = handle.clone();
            handle.once("codex-oauth-login-completed", move |event| {
                let payload: serde_json::Value = serde_json::from_str(event.payload()).unwrap();
                assert_eq!(payload["loginId"], expected);
                {
                    let guard = OAUTH_STATE.lock().unwrap();
                    let state = guard.as_ref().unwrap();
                    assert_eq!(state.saved_login.as_ref(), Some(&choice));
                    assert_eq!(state.code.as_deref(), Some(CODE));
                }
                fs::write(
                    dir.join("receipt.txt"),
                    "selected account and callback matched",
                )
                .unwrap();
                println!(
                    "WEBVIEW: matched selected account, local code and desktop completion event"
                );
                done.exit(0);
            });
            open_incognito_oauth_window(&handle, &login.auth_url, Some(&selected.id)).unwrap();
            let window = handle.get_webview_window(OAUTH_WINDOW_LABEL).unwrap();
            window.set_focus()?;
            handle
                .get_webview(OAUTH_WINDOW_LABEL)
                .unwrap()
                .set_focus()?;
            Ok(())
        })
        .build(context)
        .unwrap();
    app.run(|_, _| {});
}
