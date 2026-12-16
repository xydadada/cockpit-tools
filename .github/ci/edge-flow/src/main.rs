#![allow(dead_code)]
// Disposable CI fixture. The native port, protocol, session checks, IPC and
// TOTP implementation come from the application. No account store or tokens.
mod codex_login_fields;
mod codex_saved_login;
mod edge_host;

mod codex_oauth {
    pub(crate) use super::codex_saved_login::SavedLogin;
    use std::sync::atomic::AtomicU64;
    pub static LOGIN_SURFACE: AtomicU64 = AtomicU64::new(0);
    pub const LOGIN: &str = "fixture-only";
    const EMAIL: &str = "fixture+local@example.invalid";

    pub fn fixture_choice() -> SavedLogin {
        SavedLogin {
            id: "local-only-account".into(),
            email: EMAIL.into(),
        }
    }
    pub fn saved_browser_choice(login_id: &str) -> Result<(Option<SavedLogin>, String), String> {
        if login_id != LOGIN {
            return Err("inactive".into());
        }
        Ok((Some(fixture_choice()), String::new()))
    }
    pub mod login_menu {
        use super::*;
        use crate::codex_login_fields::{copy_value, Field, Problem};
        use zeroize::Zeroizing;

        pub fn selected_field(
            choice: &SavedLogin,
            step: &str,
        ) -> Result<Zeroizing<String>, &'static str> {
            if choice != &fixture_choice() {
                return Err("unavailable");
            }
            let field = match step {
                "email" => Field::Email,
                "password" => Field::Password,
                "totp" => Field::Code,
                _ => return Err("unavailable"),
            };
            let now = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map_err(|_| "unavailable")?
                .as_secs() as i64;
            // RFC 6238 Appendix B SHA-1 public test vector.
            copy_value(
                field,
                EMAIL,
                "only-local-493!",
                "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ",
                now,
            )
            .map(|(value, _)| value)
            .map_err(|e| {
                if e == Problem::Rollover {
                    "rollover"
                } else {
                    "unavailable"
                }
            })
        }
    }
}
use codex_oauth::*;
use std::{
    io::{Read, Write},
    sync::atomic::Ordering,
};

fn offline_desktop() -> Result<(), ()> {
    use std::io::BufRead;
    #[derive(serde::Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Launch {
        url: String,
        incognito: bool,
    }
    let mut input = std::io::stdin().lock();
    let mut output = std::io::stdout().lock();
    loop {
        let mut line = String::new();
        let n = input
            .by_ref()
            .take(16_385)
            .read_line(&mut line)
            .map_err(|_| ())?;
        if n == 0 {
            return Ok(());
        }
        if n > 16_384 {
            return Err(());
        }
        let launch: Launch = serde_json::from_str(&line).map_err(|_| ())?;
        let url = url::Url::parse(&launch.url).map_err(|_| ())?;
        if !launch.url.starts_with("http://127.0.0.1:")
            || url.scheme() != "http"
            || url.host_str() != Some("127.0.0.1")
            || !url.port().is_some_and(|port| port > 1024)
            || url.path() != "/codex/desktop-auth"
            || !url.username().is_empty()
            || url.password().is_some()
            || url.fragment().is_some()
            || !url.query().is_some_and(|q| !q.is_empty())
            || url.as_str() != launch.url
        {
            return Err(());
        }
        let surface = LOGIN_SURFACE.fetch_add(1, Ordering::AcqRel) + 1;
        edge_host::arm(LOGIN, &fixture_choice(), &url, launch.incognito, surface)
            .map_err(|_| ())?;
        writeln!(output, "READY").map_err(|_| ())?;
        output.flush().map_err(|_| ())?;
    }
}

fn main() {
    if std::env::args().nth(1).as_deref() == Some("--offline-desktop") {
        if offline_desktop().is_err() {
            std::process::exit(3);
        }
        return;
    }
    std::process::exit(edge_host::try_run().unwrap_or(2));
}
