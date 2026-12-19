//! Disposable offline harness, outside the product and never packaged.
use super::*;
use crate::modules::{account, codex_account};
use std::{
    env,
    path::{Path, PathBuf},
    thread,
};
use tauri::Listener;

fn fixture_base() -> PathBuf {
    let exe = env::current_exe().unwrap();
    let base = exe.parent().unwrap().parent().unwrap();
    assert_eq!(exe, base.join("bin/cockpit-tools.exe"));
    assert_eq!(base.file_name().unwrap(), "local-flow-identity");
    checked_dir(base);
    base.to_path_buf()
}
fn private_profile() -> PathBuf {
    let base = fixture_base();
    let profile = PathBuf::from(env::var_os("COCKPIT_QA_PRIVATE_PROFILE").unwrap());
    checked_dir(&profile);
    assert_eq!(profile.file_name().unwrap(), "profile");
    let test = profile.parent().unwrap();
    assert!(test.file_name().unwrap().to_str().unwrap().starts_with("private-"));
    assert_eq!(test.parent().unwrap(), base.parent().unwrap().join("edge-flow"));
    assert!(test.join("results.json").is_file());
    profile
}
const EMAIL: [&str; 2] = ["amber-ui@example.invalid", "birch-ui@example.invalid"];
const PASS: [&str; 2] = ["offline-first-qa", "offline-second-qa"];
const KEYS: [&str; 2] = ["JBSWY3DPEHPK3PXP", "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"];
const TOKEN: &str = "offline-noncredential-fixture";
fn checked_dir(path: &Path) {
    assert!(path.is_absolute() && path.is_dir());
    let canon = path.canonicalize().unwrap();
    let text = canon.to_str().unwrap();
    assert_eq!(
        text.strip_prefix(r"\\?\").unwrap_or(text),
        path.to_str().unwrap()
    );
}
fn root() -> PathBuf {
    let path = PathBuf::from(env::var_os("COCKPIT_FLOW_CASE").unwrap());
    assert_eq!(path.parent(), Some(fixture_base().as_path()));
    assert!(regex::Regex::new("^run-[0-9a-f]{32}$")
        .unwrap()
        .is_match(path.file_name().unwrap().to_str().unwrap()));
    checked_dir(&path);
    path
}
fn mode() -> String {
    let mode = env::var("PREVIEW_WINDOW").unwrap();
    assert!(matches!(mode.as_str(), "cockpit" | "edge" | "edge-private"));
    mode
}
fn mark(value: &str) {
    use std::io::Write;
    let mut log = fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(root().join("checkpoints.txt"))
        .unwrap();
    writeln!(log, "{value}").unwrap();
}
fn configure() -> PathBuf {
    let run = root();
    let data = run.join("data");
    for name in [
        "data",
        "wv",
        "profile",
        "codex-home",
        "app-local",
        "app-roaming",
    ] {
        let dir = run.join(name);
        if dir.exists() {
            checked_dir(&dir);
        }
    }
    for name in [
        "COCKPIT_TOOLS_TEST_DATA_DIR",
        "COCKPIT_TEST_DATA_DIR",
        "CODEX_ELECTRON_USER_DATA_PATH",
        "TAURI_CONFIG",
        "HTTP_PROXY",
        "HTTPS_PROXY",
        "ALL_PROXY",
    ] {
        env::remove_var(name);
    }
    env::set_var("COCKPIT_TOOLS_DATA_DIR", &data);
    env::set_var("COCKPIT_TOOLS_PROFILE", "dev");
    env::set_var("LOCALAPPDATA", run.join("app-local"));
    env::set_var("APPDATA", run.join("app-roaming"));
    env::set_var("CODEX_HOME", run.join("codex-home"));
    env::set_var("NO_PROXY", "*");
    env::set_var("WEBVIEW2_USER_DATA_FOLDER", run.join("wv"));
    env::set_var(
        "WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS",
        r#"--disable-background-networking --disable-sync --no-proxy-server --host-resolver-rules="MAP * ~NOTFOUND, EXCLUDE 127.0.0.1, EXCLUDE localhost""#,
    );
    assert_eq!(account::resolve_data_dir().unwrap(), data);
    data
}
pub(crate) fn edge_args(url: &str, private: bool) -> Result<Vec<String>, String> {
    if !regex::Regex::new(r"^http://127\.0\.0\.1:145[57]/auth/edge/[0-9a-f]{32}/$")
        .unwrap()
        .is_match(url)
        || mode() != if private { "edge-private" } else { "edge" }
    {
        return Err("Unexpected fixture launch".to_string());
    }
    let profile = if private {
        private_profile()
    } else {
        root().join("profile")
    };
    let ext = fixture_base()
        .join("source")
        .join("extensions")
        .join("edge");
    checked_dir(&profile);
    checked_dir(&ext);
    mark(if private {
        "edge-private-launch"
    } else {
        "edge-launch"
    });
    let mut args: Vec<String> = [
        "--headless=new",
        "--disable-gpu",
        "--no-first-run",
        "--no-proxy-server",
        "--disable-background-networking",
        "--disable-sync",
        "--disable-component-update",
        "--disable-default-apps",
        "--remote-debugging-address=127.0.0.1",
        "--remote-debugging-port=0",
        "--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE localhost, EXCLUDE 127.0.0.1",
    ]
    .into_iter()
    .map(str::to_owned)
    .collect();
    args.extend([
        format!("--user-data-dir={}", profile.display()),
        format!("--disable-extensions-except={}", ext.display()),
        format!("--load-extension={}", ext.display()),
    ]);
    Ok(args)
}
fn encrypted_digest(id: &str) -> String {
    let file = root()
        .join("data/codex_accounts")
        .join(format!("{id}.json"));
    assert!(file.is_file() && !file.is_symlink());
    let raw = fs::read_to_string(file).unwrap();
    assert!(raw.contains("ciphertext"));
    for text in [PASS[0], PASS[1], KEYS[0], KEYS[1], TOKEN] {
        assert!(!raw.contains(text));
    }
    format!("{:x}", Sha256::digest(raw.as_bytes()))
}
fn validate(authorized: bool) -> SavedLogin {
    let rows = codex_account::list_accounts_checked().unwrap();
    assert_eq!(rows.len(), 2);
    let saved = fs::read_to_string(root().join("expected.txt")).unwrap();
    let ids: Vec<&str> = saved.lines().collect();
    assert_eq!(ids.len(), 4);
    assert_ne!(ids[0], ids[1]);
    for i in 0..2 {
        let row = rows.iter().find(|r| r.email == EMAIL[i]).unwrap();
        assert_eq!(row.id, ids[i]);
        assert!(row.account_password.as_deref() == Some(PASS[i]));
        assert!(row.two_factor_secret.as_deref() == Some(KEYS[i]));
        let changed = authorized && i == 1;
        assert_eq!(codex_account::is_pending_oauth_account(row), !changed);
        assert_eq!(encrypted_digest(&row.id) != ids[i + 2], changed);
        if changed {
            assert!(
                row.user_id.as_deref() == Some("offline-birch")
                    && row.account_id.as_deref() == Some("offline-workspace")
                    && row.tokens.access_token == TOKEN
            );
        } else {
            assert!(row.tokens.access_token.is_empty());
        }
    }
    SavedLogin {
        id: ids[1].to_owned(),
        email: EMAIL[1].into(),
    }
}
fn prepare(data: &Path) {
    let dir = root();
    assert!(!data.exists() && !dir.join("expected.txt").exists());
    let selected = [0, 1].map(|i| {
        let a = codex_account::import_pasted_login(EMAIL[i].into(), PASS[i].into(), KEYS[i].into())
            .unwrap();
        assert!(!a.existing && a.pending);
        a.id
    });
    fs::write(
        dir.join("expected.txt"),
        format!(
            "{}\n{}\n{}\n{}",
            selected[0],
            selected[1],
            encrypted_digest(&selected[0]),
            encrypted_digest(&selected[1])
        ),
    )
    .unwrap();
    validate(false);
    mark("prepared-encrypted-pair");
}
pub fn run() {
    let data = configure();
    let mode = mode();
    match env::args().nth(1).as_deref() {
        Some("--prepare-offline-store") => {
            prepare(&data);
            return;
        }
        Some("--verify-offline-store") => {
            validate(true);
            mark("verified-independent-restart");
            return;
        }
        None => (),
        _ => std::process::exit(64),
    }
    let choice = validate(false);
    assert_eq!(
        fs::read_to_string(root().join("local-flow.txt"))
            .unwrap()
            .trim(),
        "ready"
    );
    mark("reopened-selected-second");
    thread::spawn(|| {
        thread::sleep(Duration::from_secs(85));
        mark("timeout");
        std::process::exit(3)
    });
    let mut context = crate::create_app_context();
    context.config_mut().identifier = "tools.cockpit.disposable-focus".into();
    context.config_mut().app.windows.clear();
    let app = tauri::Builder::default()
        .setup(move |app| {
            let handle = app.handle().clone();
            let main = WebviewWindowBuilder::new(
                &handle,
                "main",
                WebviewUrl::External(Url::parse("about:blank").unwrap()),
            )
            .title("Cockpit QA launcher")
            .inner_size(520.0, 230.0)
            .visible(mode == "cockpit")
            .focused(mode == "cockpit")
            .on_navigation(|u| u.as_str() == "about:blank")
            .build()
            .unwrap();
            let request = tauri::async_runtime::block_on(start_oauth_login(
                handle.clone(),
                None,
                None,
                Some(choice.clone()),
            ))
            .unwrap();
            let link = Url::parse(&request.auth_url).unwrap();
            assert_eq!(
                link.origin().ascii_serialization(),
                "http://127.0.0.1:18761"
            );
            assert_eq!(link.path(), "/codex/desktop-auth");
            assert!(!request.auth_url.contains("@"));
            mark("created-local-session");
            let expected = request.login_id.clone();
            let second = choice.clone();
            let done = handle.clone();
            handle.once("codex-oauth-login-completed", move |event| {
                let payload: serde_json::Value = serde_json::from_str(event.payload()).unwrap();
                assert!(payload["loginId"] == expected);
                {
                    let guard = OAUTH_STATE.lock().unwrap();
                    let state = guard.as_ref().unwrap();
                    assert_eq!(state.saved_login.as_ref(), Some(&second));
                    assert!(state.code.as_ref().is_some_and(|code| code.len() == 48));
                }
                mark("callback-bound");
                tauri::async_runtime::spawn(async move {
                    let result = crate::commands::codex::codex_oauth_login_completed(
                        expected,
                        Some(second.id.clone()),
                    )
                    .await;
                    let Ok(row) = result else {
                        mark("exchange-or-save-failed");
                        done.exit(5);
                        return;
                    };
                    assert_eq!(row.id, second.id);
                    assert!(OAUTH_STATE.lock().unwrap().is_none());
                    validate(true);
                    mark("saved-selected-only");
                    done.exit(0);
                });
            });
            if mode == "cockpit" {
                // This is the simulated launcher. No test operation may focus the OAuth window.
                main.eval(r#"document.title='Cockpit QA launcher';document.body.style='font:18px system-ui;padding:24px';document.body.textContent='Cockpit 本机测试 · 正在打开独立测试窗口。无需输入账号。';"#).unwrap();
                let _ = main.set_focus();
                tauri::async_runtime::spawn(async move {
                    for _ in 0..150 {
                        tokio::time::sleep(Duration::from_millis(100)).await;
                        if login_menu::active_opener(&handle).is_some() {
                            fs::write(root().join("active-launcher.txt"),"main-foreground").unwrap();
                            let open = crate::commands::codex::codex_oauth_open_incognito_window(
                                main,handle.clone(),request.auth_url,Some(choice.id)
                            ).await;
                            if open.is_err() {
                                mark("window-failed");
                                handle.exit(8);
                                return;
                            }
                            mark("cockpit-launch");
                            return;
                        }
                    }
                    mark("launcher-not-foreground");
                    handle.exit(7);
                });
            } else {
                tauri::async_runtime::block_on(
                    crate::commands::codex::codex_open_saved_login_browser(
                        main,
                        handle,
                        request.login_id,
                        choice,
                        Some("edge".into()),
                        mode == "edge-private",
                    ),
                )
                .unwrap();
            }
            Ok(())
        })
        .build(context)
        .unwrap();
    app.run(|_, _| {});
    assert!(fs::read_to_string(root().join("checkpoints.txt"))
        .unwrap()
        .lines()
        .any(|x| x == "saved-selected-only"));
}
