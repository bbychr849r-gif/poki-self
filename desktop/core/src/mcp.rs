//! Connector links. The phone makes and revokes them (the secret never leaves it); this computer
//! keeps the ones the person pastes, checks them end to end with an OAuth round and a
//! `tools/list`, and writes the client snippets.
use crate::{Error, Result, paths};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Connector {
    pub name: String,
    /// `https://<relay>/v1/<label>/<secret>/mcp`
    pub url: String,
    pub added_at: i64,
    pub last_check: Option<Check>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Check {
    pub at: i64,
    pub ok: bool,
    pub relay_ok: bool,
    pub phone_online: bool,
    pub tools: Vec<String>,
    pub detail: String,
}

#[derive(Debug, Clone)]
pub struct Parts {
    pub origin: String,
    pub label: String,
    pub secret: String,
}

pub fn parse(url: &str) -> Result<Parts> {
    let u = reqwest::Url::parse(url.trim()).map_err(|_| Error::msg("That is not a web address."))?;
    if u.scheme() != "https" {
        return Err(Error::msg("A connector link starts with https://."));
    }
    let segs: Vec<&str> = u.path_segments().map(|s| s.collect()).unwrap_or_default();
    if segs.len() != 4 || segs[0] != "v1" || segs[3] != "mcp" {
        return Err(Error::msg("A connector link looks like https://<relay>/v1/<label>/<secret>/mcp. Copy it from Poki's Connect tab."));
    }
    let label = segs[1];
    if label.len() != 52 || !label.chars().all(|c| matches!(c, 'a'..='z' | '2'..='7')) {
        return Err(Error::msg("The label in that link is not one Poki makes (52 lowercase base32 characters)."));
    }
    Ok(Parts { origin: u.origin().ascii_serialization(), label: label.into(), secret: segs[2].into() })
}

/// The link with the secret hidden, for screens and logs.
pub fn redact(url: &str) -> String {
    match parse(url) {
        Ok(p) => format!("{}/v1/{}…/{}/mcp", p.origin, &p.label[..8], "•".repeat(6)),
        Err(_) => "(not a connector link)".into(),
    }
}

fn path() -> Result<std::path::PathBuf> { Ok(paths::state_dir()?.join("connectors.json")) }

pub fn all() -> Result<Vec<Connector>> {
    Ok(std::fs::read_to_string(path()?).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default())
}

pub fn add(name: &str, url: &str) -> Result<Connector> {
    parse(url)?;
    let mut list = all()?;
    list.retain(|c| c.url != url);
    let c = Connector { name: name.trim().to_string(), url: url.trim().to_string(), added_at: crate::keeper::now(), last_check: None };
    list.push(c.clone());
    save(&list)?;
    Ok(c)
}

/// The grant goes first: a link that is still listed can be forgotten again if deleting it fails.
pub fn forget(url: &str) -> Result<()> {
    if let Ok(parts) = parse(url) {
        crate::apple::store::secret_delete(&grant_name(&parts))?;
    }
    let mut list = all()?;
    list.retain(|c| c.url != url);
    save(&list)
}

fn save(list: &[Connector]) -> Result<()> {
    let p = path()?;
    std::fs::write(&p, serde_json::to_vec_pretty(list)?)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(&p, std::fs::Permissions::from_mode(0o600));
    }
    Ok(())
}

/// Is the relay up? Stateless metadata answers 200 for any well-formed link.
pub async fn relay_up(origin: &str) -> Result<bool> {
    Ok(relay_probe(origin).await?.status().is_success())
}

pub(crate) async fn relay_probe(origin: &str) -> Result<reqwest::Response> {
    let probe = format!("{origin}/.well-known/oauth-protected-resource/v1/{}/{}/mcp", "a".repeat(52), "a".repeat(43));
    Ok(reqwest::Client::builder().timeout(std::time::Duration::from_secs(15)).build()?.get(probe).send().await?)
}

/// The whole path a Claude connector takes: metadata, registration, authorize (the phone must
/// be online and know the secret), token, then `tools/list` through the phone.
pub async fn check(url: &str) -> Result<Check> {
    check_connector(url, parse(url)?).await
}

async fn check_connector(url: &str, parts: Parts) -> Result<Check> {
    let http = reqwest::Client::builder().timeout(std::time::Duration::from_secs(60)).redirect(reqwest::redirect::Policy::none()).build()?;
    let base = format!("{}/v1/{}/{}", parts.origin, parts.label, parts.secret);
    let at = crate::keeper::now();
    let fail = |relay_ok: bool, phone_online: bool, detail: String| Check { at, ok: false, relay_ok, phone_online, tools: vec![], detail };

    if !relay_up(&parts.origin).await.unwrap_or(false) {
        return Ok(fail(false, false, "The relay did not answer. Is the Worker deployed at this address?".into()));
    }
    // Register a client.
    let reg = http
        .post(format!("{base}/register"))
        .json(&serde_json::json!({ "client_name": "Poki Setup check", "redirect_uris": ["http://127.0.0.1/poki-setup"], "token_endpoint_auth_method": "none", "grant_types": ["authorization_code"], "response_types": ["code"] }))
        .send()
        .await?;
    if !reg.status().is_success() {
        return Ok(fail(true, false, format!("The relay refused to register a client (HTTP {}).", reg.status())));
    }
    let reg: serde_json::Value = reg.json().await?;
    let client_id = reg["client_id"].as_str().unwrap_or("").to_string();
    // PKCE.
    use base64::Engine;
    use rand::RngCore;
    use sha2::Digest;
    let mut v = [0u8; 32];
    rand::thread_rng().fill_bytes(&mut v);
    let verifier = base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(v);
    let challenge = base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(sha2::Sha256::digest(verifier.as_bytes()));
    // The relay can wait 90 seconds for phone consent. Allow extra transport time only here.
    let auth = http
        .get(format!("{base}/authorize"))
        .timeout(std::time::Duration::from_secs(105))
        .query(&[("response_type", "code"), ("client_id", client_id.as_str()), ("redirect_uri", "http://127.0.0.1/poki-setup"), ("code_challenge", challenge.as_str()), ("code_challenge_method", "S256"), ("state", "x")])
        .send()
        .await?;
    let code = match auth.status().as_u16() {
        302 | 303 | 307 => {
            let loc = auth.headers().get("location").and_then(|l| l.to_str().ok()).unwrap_or("").to_string();
            let u = reqwest::Url::parse(&loc).ok();
            let code = u.as_ref().and_then(|u| u.query_pairs().find(|(k, _)| k == "code").map(|(_, v)| v.to_string()));
            match code {
                Some(c) => c,
                None => {
                    let err = u.as_ref().and_then(|u| u.query_pairs().find(|(k, _)| k == "error").map(|(_, v)| v.to_string())).unwrap_or_default();
                    return Ok(fail(true, true, if err == "access_denied" { "Authorization was not granted. Open Poki and approve the connection when prompted. If no prompt appears, check that the connector link is still valid.".into() } else { format!("Authorization failed: {err}") }));
                }
            }
        }
        503 => return Ok(fail(true, false, "The relay is up, but the phone is not connected to it. Open Poki on the iPhone and check Connect.".into())),
        s => return Ok(fail(true, false, format!("Authorization answered HTTP {s}."))),
    };
    let tok = http
        .post(format!("{base}/token"))
        .form(&[("grant_type", "authorization_code"), ("code", code.as_str()), ("redirect_uri", "http://127.0.0.1/poki-setup"), ("client_id", client_id.as_str()), ("code_verifier", verifier.as_str())])
        .send()
        .await?;
    if !tok.status().is_success() {
        return Ok(fail(true, true, format!("The token step failed (HTTP {}).", tok.status())));
    }
    let tok: serde_json::Value = tok.json().await?;
    let access = tok["access_token"].as_str().unwrap_or("").to_string();
    let init = http
        .post(url)
        .bearer_auth(&access)
        .header("Accept", "application/json, text/event-stream")
        .header("MCP-Protocol-Version", "2025-06-18")
        .json(&serde_json::json!({ "jsonrpc": "2.0", "id": 1, "method": "initialize", "params": { "protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": { "name": "Poki Setup", "version": crate::VERSION } } }))
        .send()
        .await?;
    let session = init.headers().get("mcp-session-id").and_then(|v| v.to_str().ok()).map(|s| s.to_string());
    if !init.status().is_success() {
        return Ok(fail(true, true, format!("The phone answered initialize with HTTP {}.", init.status())));
    }
    let mut list = http
        .post(url)
        .bearer_auth(&access)
        .header("Accept", "application/json, text/event-stream")
        .header("MCP-Protocol-Version", "2025-06-18")
        .json(&serde_json::json!({ "jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": {} }));
    if let Some(s) = &session {
        list = list.header("Mcp-Session-Id", s);
    }
    let res = list.send().await?;
    let status = res.status();
    let body: serde_json::Value = res.json().await.unwrap_or(serde_json::Value::Null);
    let tools: Vec<String> = body["result"]["tools"].as_array().map(|a| a.iter().filter_map(|t| t["name"].as_str().map(|s| s.to_string())).collect()).unwrap_or_default();
    if let Some(s) = &session {
        let _ = http.delete(url).bearer_auth(&access).header("Mcp-Session-Id", s).send().await;
    }
    if !status.is_success() || tools.is_empty() {
        return Ok(fail(true, true, format!("tools/list answered HTTP {status} with no tools.")));
    }
    let detail = format!("Working: {} tools through the phone.", tools.len());
    Ok(Check { at, ok: true, relay_ok: true, phone_online: true, tools, detail })
}

/// What poki-mcp keeps for a connector link once the owner allowed it on the phone: the relay's
/// client id and its latest refresh token, both bound to the link's secret. In the keychain, never
/// in connectors.json; forgetting the link deletes it.
#[derive(Serialize, Deserialize)]
struct Grant {
    client_id: String,
    refresh_token: String,
}

fn grant_name(parts: &Parts) -> String {
    use sha2::Digest;
    let hash = sha2::Sha256::digest(format!("{}/v1/{}/{}", parts.origin, parts.label, parts.secret).as_bytes());
    format!("relay-grant-{}", hash.iter().take(12).map(|b| format!("{b:02x}")).collect::<String>())
}

/// The access token from a token answer, keeping its refresh token for the next sign-in. A grant
/// that cannot be kept fails the sign-in, since every later one would ask the owner again.
fn keep_grant(name: &str, client_id: &str, tok: &serde_json::Value) -> Result<String> {
    let access = tok["access_token"].as_str().filter(|t| !t.is_empty()).ok_or_else(|| Error::msg("The relay gave no access token."))?;
    if let Some(refresh) = tok["refresh_token"].as_str().filter(|t| !t.is_empty()) {
        let grant = Grant { client_id: client_id.into(), refresh_token: refresh.into() };
        crate::apple::store::secret_set(name, &serde_json::to_string(&grant)?)
            .map_err(|e| Error::msg(format!("The phone allowed poki-mcp, but Poki Setup could not keep its sign-in, so the phone would ask again next time: {e}")))?;
    }
    Ok(access.into())
}

/// An access token for a connector link. The first time, by the same sign-in a Claude connector does
/// (register, authorize with PKCE, token), which the phone's owner has to allow. After that, by the
/// refresh token that sign-in left, so a new poki-mcp process, a reconnect or an expired access token
/// does not ask the owner again. poki-mcp uses it for the relay when no cable or Wi-Fi reaches the
/// phone (issue #609).
pub async fn access_token(url: &str, client_name: &str) -> Result<String> {
    sign_in(parse(url)?, client_name).await
}

async fn sign_in(parts: Parts, client_name: &str) -> Result<String> {
    use base64::Engine;
    use rand::RngCore;
    use sha2::Digest;
    let http = reqwest::Client::builder().timeout(std::time::Duration::from_secs(60)).redirect(reqwest::redirect::Policy::none()).build()?;
    let base = format!("{}/v1/{}/{}", parts.origin, parts.label, parts.secret);
    let name = grant_name(&parts);
    if let Some(grant) = crate::apple::store::secret_get(&name).and_then(|g| serde_json::from_str::<Grant>(&g).ok()) {
        let res = http
            .post(format!("{base}/token"))
            .form(&[("grant_type", "refresh_token"), ("refresh_token", grant.refresh_token.as_str()), ("client_id", grant.client_id.as_str())])
            .send()
            .await?;
        match res.status().as_u16() {
            200..=299 => return keep_grant(&name, &grant.client_id, &res.json().await?),
            // Expired, or from a secret or relay key that changed: the owner is asked again below.
            400 | 401 => crate::apple::store::secret_delete(&name)?,
            s => return Err(Error::msg(format!("The relay's token step failed (HTTP {s})."))),
        }
    }
    let redirect = "http://127.0.0.1/poki-mcp";
    let reg = http
        .post(format!("{base}/register"))
        .json(&serde_json::json!({ "client_name": client_name, "redirect_uris": [redirect], "token_endpoint_auth_method": "none", "grant_types": ["authorization_code", "refresh_token"], "response_types": ["code"] }))
        .send()
        .await?;
    if !reg.status().is_success() {
        return Err(Error::msg(format!("The relay refused to register poki-mcp (HTTP {}).", reg.status())));
    }
    let reg: serde_json::Value = reg.json().await?;
    let client_id = reg["client_id"].as_str().unwrap_or("").to_string();
    let mut v = [0u8; 32];
    rand::thread_rng().fill_bytes(&mut v);
    let verifier = base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(v);
    let challenge = base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(sha2::Sha256::digest(verifier.as_bytes()));
    let auth = http
        .get(format!("{base}/authorize"))
        .timeout(std::time::Duration::from_secs(105))
        .query(&[("response_type", "code"), ("client_id", client_id.as_str()), ("redirect_uri", redirect), ("code_challenge", challenge.as_str()), ("code_challenge_method", "S256"), ("state", "x")])
        .send()
        .await?;
    let code = match auth.status().as_u16() {
        302 | 303 | 307 => {
            let loc = auth.headers().get("location").and_then(|l| l.to_str().ok()).unwrap_or("").to_string();
            reqwest::Url::parse(&loc).ok().and_then(|u| u.query_pairs().find(|(k, _)| k == "code").map(|(_, v)| v.to_string()))
                .ok_or_else(|| Error::NeedsPerson("The phone did not allow poki-mcp through the relay. Open Poki and approve the connection when it asks.".into()))?
        }
        503 => return Err(Error::msg("The relay is up, but the phone is not connected to it. Open Poki on the iPhone.")),
        s => return Err(Error::msg(format!("The relay's sign-in answered HTTP {s}."))),
    };
    let tok = http
        .post(format!("{base}/token"))
        .form(&[("grant_type", "authorization_code"), ("code", code.as_str()), ("redirect_uri", redirect), ("client_id", client_id.as_str()), ("code_verifier", verifier.as_str())])
        .send()
        .await?;
    if !tok.status().is_success() {
        return Err(Error::msg(format!("The relay's token step failed (HTTP {}).", tok.status())));
    }
    keep_grant(&name, &client_id, &tok.json().await?)
}

pub fn record_check(url: &str, check: &Check) -> Result<()> {
    let mut list = all()?;
    for c in list.iter_mut().filter(|c| c.url == url) {
        c.last_check = Some(check.clone());
    }
    save(&list)
}

/// Ready-to-paste client setups for one link.
/// How to add poki-mcp (`poki-setup mcp serve`, stdio) to the agents on this computer.
pub fn local_snippets(cli: &str) -> Vec<(String, String)> {
    let quoted = if cli.contains(' ') { format!("\"{cli}\"") } else { cli.to_string() };
    let json = serde_json::to_string_pretty(&serde_json::json!({ "mcpServers": { "poki": { "command": cli, "args": ["mcp", "serve"] } } })).unwrap_or_default();
    vec![
        ("Claude Code".into(), format!("claude mcp add --scope user poki -- {quoted} mcp serve")),
        ("Codex".into(), format!("codex mcp add poki -- {quoted} mcp serve")),
        ("Cursor, Claude Desktop and others (JSON)".into(), json),
    ]
}

pub fn snippets(url: &str) -> Vec<(String, String)> {
    vec![
        ("Claude.ai".into(), "Settings → Connectors → Add custom connector → paste the link → Connect. Keep Poki online and approve the connection on the phone when prompted.".into()),
        ("Claude Code".into(), format!("claude mcp add --transport http poki \"{url}\"")),
        ("Claude Desktop (claude_desktop_config.json)".into(), serde_json::to_string_pretty(&serde_json::json!({ "mcpServers": { "poki": { "type": "http", "url": url } } })).unwrap_or_default()),
        ("Cursor (.cursor/mcp.json)".into(), serde_json::to_string_pretty(&serde_json::json!({ "mcpServers": { "poki": { "url": url } } })).unwrap_or_default()),
        ("ChatGPT".into(), "Settings → Connectors → Advanced → Developer mode → Create → paste the link as the MCP server URL, authentication OAuth.".into()),
        ("curl".into(), format!("curl -sS -X POST \"{url}\" -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \\\n  -H \"Authorization: Bearer $TOKEN\" -d '{{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\"}}'")),
    ]
}

#[cfg(test)]
mod tests {
    use super::*;
    // A loopback relay exercises Setup's real HTTP request timeouts and OAuth response handling.
    async fn serve_check(approve: bool, consent_wait: std::time::Duration) -> (String, Parts, tokio::task::JoinHandle<()>) {
        use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let parts = Parts {
            origin: format!("http://{}", listener.local_addr().unwrap()),
            label: "a".repeat(52),
            secret: "s".repeat(43),
        };
        let url = format!("{}/v1/{}/{}/mcp", parts.origin, parts.label, parts.secret);
        let server = tokio::spawn(async move {
            let routes = [
                ("/.well-known/", "200 OK", "", "{}"),
                ("/register ", "201 Created", "", r#"{"client_id":"fixture"}"#),
                ("/authorize?", "302 Found", if approve {
                    "Location: http://127.0.0.1/poki-setup?code=synthetic\r\n"
                } else {
                    "Location: http://127.0.0.1/poki-setup?error=access_denied\r\n"
                }, ""),
                ("/token ", "200 OK", "", r#"{"access_token":"synthetic"}"#),
                ("/mcp ", "200 OK", "", "{}"),
                ("/mcp ", "200 OK", "", r#"{"result":{"tools":[{"name":"echo"}]}}"#),
            ];
            for (path, status, headers, body) in routes.into_iter().take(if approve { 6 } else { 3 }) {
                let (stream, _) = listener.accept().await.unwrap();
                let mut stream = BufReader::new(stream);
                let mut line = String::new();
                stream.read_line(&mut line).await.unwrap();
                assert!(line.contains(path), "expected {path}");
                loop {
                    line.clear();
                    let n = stream.read_line(&mut line).await.unwrap();
                    if n == 0 || line == "\r\n" { break; }
                }
                if path == "/authorize?" { tokio::time::sleep(consent_wait).await; }
                let response = format!("HTTP/1.1 {status}\r\nConnection: close\r\nContent-Type: application/json\r\nContent-Length: {}\r\n{headers}\r\n{body}", body.len());
                stream.get_mut().write_all(response.as_bytes()).await.unwrap();
            }
        });
        (url, parts, server)
    }

    #[tokio::test]
    async fn setup_check_accepts_approval_after_old_timeout() {
        let (url, parts, server) = serve_check(true, std::time::Duration::from_secs(61)).await;
        let result = check_connector(&url, parts).await.unwrap();
        assert!(result.ok, "{}", result.detail);
        assert_eq!(result.tools, ["echo"]);
        server.await.unwrap();
    }

    #[tokio::test]
    async fn setup_check_reports_refusal_as_ungranted_authorization() {
        let (url, parts, server) = serve_check(false, std::time::Duration::ZERO).await;
        let result = check_connector(&url, parts).await.unwrap();
        assert!(!result.ok && result.phone_online && result.relay_ok);
        assert!(result.tools.is_empty());
        assert!(result.detail.contains("Authorization was not granted"));
        assert!(!result.detail.contains("revoked"));
        server.await.unwrap();
    }

    /// A relay that signs poki-mcp in as the real one does: an authorize is the owner's prompt on the
    /// phone, a refresh token it issued is taken again (and replaced), any other refresh is refused.
    #[derive(Default)]
    struct FakeRelay {
        prompts: usize,
        allow: bool,
        issued: Vec<String>,
    }

    async fn serve_relay(state: std::sync::Arc<std::sync::Mutex<FakeRelay>>) -> Parts {
        use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let parts = Parts { origin: format!("http://{}", listener.local_addr().unwrap()), label: "a".repeat(52), secret: "s".repeat(43) };
        tokio::spawn(async move {
            loop {
                let (stream, _) = listener.accept().await.unwrap();
                let mut stream = BufReader::new(stream);
                let mut request = String::new();
                stream.read_line(&mut request).await.unwrap();
                let mut length = 0;
                loop {
                    let mut line = String::new();
                    if stream.read_line(&mut line).await.unwrap() == 0 || line == "\r\n" { break; }
                    if let Some(v) = line.to_ascii_lowercase().strip_prefix("content-length:") { length = v.trim().parse().unwrap(); }
                }
                let mut body = vec![0u8; length];
                stream.read_exact(&mut body).await.unwrap();
                let form: std::collections::HashMap<String, String> = reqwest::Url::parse(&format!("http://form/?{}", String::from_utf8_lossy(&body))).unwrap().query_pairs().into_owned().collect();
                let (status, location, answer) = {
                    let mut s = state.lock().unwrap();
                    if request.contains("/register ") {
                        ("201 Created", String::new(), r#"{"client_id":"client-1"}"#.to_string())
                    } else if request.contains("/authorize?") {
                        s.prompts += 1;
                        let back = if s.allow { "code=c1" } else { "error=access_denied" };
                        ("302 Found", format!("Location: http://127.0.0.1/poki-mcp?{back}\r\n"), String::new())
                    } else if request.contains("/token ") {
                        let fresh = form.get("grant_type").map(String::as_str) == Some("authorization_code")
                            || form.get("refresh_token").is_some_and(|r| s.issued.contains(r));
                        if fresh {
                            let refresh = format!("refresh-{}", s.issued.len() + 1);
                            s.issued.push(refresh.clone());
                            ("200 OK", String::new(), format!(r#"{{"access_token":"access-{}","refresh_token":"{refresh}"}}"#, s.issued.len()))
                        } else {
                            ("400 Bad Request", String::new(), r#"{"error":"invalid_grant"}"#.to_string())
                        }
                    } else {
                        ("404 Not Found", String::new(), "{}".to_string())
                    }
                };
                let response = format!("HTTP/1.1 {status}\r\nConnection: close\r\nContent-Type: application/json\r\nContent-Length: {}\r\n{location}\r\n{answer}", answer.len());
                stream.get_mut().write_all(response.as_bytes()).await.unwrap();
            }
        });
        parts
    }

    fn relay_state(allow: bool) -> std::sync::Arc<std::sync::Mutex<FakeRelay>> {
        std::sync::Arc::new(std::sync::Mutex::new(FakeRelay { allow, ..Default::default() }))
    }

    fn file_secrets() -> (std::sync::MutexGuard<'static, ()>, tempfile::TempDir) {
        let home = crate::paths::test_home();
        unsafe { std::env::set_var("POKI_SETUP_FILE_SECRETS", "1") };
        home
    }

    // A new poki-mcp process (each Codex session starts one), a reconnect and an expired access
    // token all sign in again.
    #[tokio::test]
    async fn signing_in_again_refreshes_without_asking_the_owner() {
        let _home = file_secrets();
        let relay = relay_state(true);
        let parts = serve_relay(relay.clone()).await;
        for n in 1..=3 {
            assert_eq!(sign_in(parts.clone(), "poki-mcp").await.unwrap(), format!("access-{n}"));
        }
        assert_eq!(relay.lock().unwrap().prompts, 1, "only the first sign-in asks the owner on the phone");
    }

    #[tokio::test]
    async fn a_refresh_the_relay_refuses_asks_the_owner_once_and_keeps_the_new_grant() {
        let _home = file_secrets();
        let relay = relay_state(true);
        let parts = serve_relay(relay.clone()).await;
        let name = grant_name(&parts);
        crate::apple::store::secret_set(&name, r#"{"client_id":"client-0","refresh_token":"from-an-old-relay-key"}"#).unwrap();
        assert_eq!(sign_in(parts.clone(), "poki-mcp").await.unwrap(), "access-1");
        assert_eq!(sign_in(parts.clone(), "poki-mcp").await.unwrap(), "access-2");
        assert_eq!(relay.lock().unwrap().prompts, 1);
        assert!(crate::apple::store::secret_get(&name).unwrap().contains("refresh-2"));
    }

    #[tokio::test]
    async fn a_refused_sign_in_keeps_nothing_and_asks_again_next_time() {
        let _home = file_secrets();
        let relay = relay_state(false);
        let parts = serve_relay(relay.clone()).await;
        assert!(matches!(sign_in(parts.clone(), "poki-mcp").await, Err(Error::NeedsPerson(_))));
        assert!(crate::apple::store::secret_get(&grant_name(&parts)).is_none());
        assert!(sign_in(parts.clone(), "poki-mcp").await.is_err());
        assert_eq!(relay.lock().unwrap().prompts, 2);
    }

    #[test]
    fn forgetting_a_link_deletes_its_grant() {
        let _home = file_secrets();
        let url = format!("https://r.example/v1/{}/{}/mcp", "a".repeat(52), "s".repeat(43));
        let other = format!("https://r.example/v1/{}/{}/mcp", "a".repeat(52), "t".repeat(43));
        add("Codex", &url).unwrap();
        for link in [&url, &other] {
            crate::apple::store::secret_set(&grant_name(&parse(link).unwrap()), r#"{"client_id":"c","refresh_token":"r"}"#).unwrap();
        }
        forget(&url).unwrap();
        assert!(crate::apple::store::secret_get(&grant_name(&parse(&url).unwrap())).is_none());
        assert!(crate::apple::store::secret_get(&grant_name(&parse(&other).unwrap())).is_some(), "another link keeps its grant");
    }

    fn grant_file(parts: &Parts) -> std::path::PathBuf {
        crate::paths::state_dir().unwrap().join(format!("{}.secret", grant_name(parts)))
    }

    #[tokio::test]
    async fn a_grant_that_cannot_be_kept_fails_the_sign_in() {
        let _home = file_secrets();
        let relay = relay_state(true);
        let parts = serve_relay(relay.clone()).await;
        std::fs::create_dir_all(grant_file(&parts).join("blocked")).unwrap();
        let err = sign_in(parts.clone(), "poki-mcp").await.unwrap_err();
        assert!(err.to_string().contains("could not keep its sign-in"), "{err}");
    }

    #[test]
    fn a_grant_that_cannot_be_deleted_keeps_the_link_listed() {
        let _home = file_secrets();
        let url = format!("https://r.example/v1/{}/{}/mcp", "a".repeat(52), "s".repeat(43));
        add("Codex", &url).unwrap();
        let file = grant_file(&parse(&url).unwrap());
        std::fs::create_dir_all(file.join("blocked")).unwrap();
        assert!(forget(&url).is_err());
        assert!(all().unwrap().iter().any(|c| c.url == url), "the link stays listed so forgetting can be tried again");
        std::fs::remove_dir_all(&file).unwrap();
        forget(&url).unwrap();
        assert!(all().unwrap().is_empty());
        forget(&url).unwrap();
    }

    #[test]
    fn each_link_has_its_own_grant() {
        let label = "a".repeat(52);
        let one = parse(&format!("https://r.example/v1/{label}/{}/mcp", "s".repeat(43))).unwrap();
        let two = parse(&format!("https://r.example/v1/{label}/{}/mcp", "t".repeat(43))).unwrap();
        assert_ne!(grant_name(&one), grant_name(&two));
        assert!(!grant_name(&one).contains("sss"));
    }

    #[test]
    fn parse_and_redact() {
        let label = "a".repeat(52);
        let url = format!("https://poki-relay.me.workers.dev/v1/{label}/{}/mcp", "s".repeat(43));
        let p = parse(&url).unwrap();
        assert_eq!(p.origin, "https://poki-relay.me.workers.dev");
        assert_eq!(p.label, label);
        assert!(redact(&url).contains("aaaaaaaa…"));
        assert!(!redact(&url).contains("sss"));
        assert!(parse("http://x/v1/a/b/mcp").is_err());
        assert!(parse("https://x/v1/short/b/mcp").is_err());
    }
}
