// Ecilaes - Cross-platform music player
// Copyright (C) 2024  hxprlee
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.

//! Authentication for InnerTube requests.
//!
//! Mirrors `ytmusicapi_dart`'s four modes plus YouTube's legacy MAC
//! signature: unauthorized/visitor, browser cookies (`SAPISIDHASH`),
//! OAuth bearer (full or custom client with refresh), and MAC-signed
//! requests. All state lives in [`AuthState`] so transport code can ask
//! for the current headers without knowing which mode is active.

use std::collections::HashMap;
use std::sync::RwLock;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use base64::Engine as _;
use hmac::{Hmac, Mac};
use serde_json::{json, Value};
use sha1::Sha1;

use crate::innertube::{YTM_BASE_API, YTM_DOMAIN, YTM_KEY};

/// How a request is authenticated.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AuthMode {
    Unauthorized,
    Browser,
    OAuthFull,
    OAuthClient,
    Mac,
}

/// The auth configuration supplied by the host (Dart).
///
/// `auth_json` is the same JSON string `YTMusic.create(auth: ...)` accepts:
/// a header map containing `cookie` + `authorization`, an OAuth token map,
/// or a MAC map with `x-goog-api-key` + `salt`. `cookie` is an alternative
/// for the common Ecilaes case where only the raw YouTube cookie is stored.
#[derive(Clone, Debug, Default)]
pub struct YtAuthConfig {
    pub auth_json: Option<String>,
    pub cookie: Option<String>,
    pub oauth_client_id: Option<String>,
    pub oauth_client_secret: Option<String>,
}

impl YtAuthConfig {
    /// Parses the JSON auth string into a header map, matching
    /// `ytmusicapi_dart/lib/auth/auth_parse.dart`.
    pub fn parse_headers(&self) -> Result<HashMap<String, String>, String> {
        let raw = self.auth_json.as_deref().unwrap_or("").trim();
        if raw.is_empty() {
            return Ok(HashMap::new());
        }
        let value: Value = serde_json::from_str(raw)
            .map_err(|e| format!("invalid auth JSON: {e}"))?;
        let obj = value
            .as_object()
            .ok_or_else(|| "auth JSON must be an object".to_string())?;
        Ok(obj
            .iter()
            .map(|(k, v)| {
                let s = match v {
                    Value::String(s) => s.clone(),
                    Value::Null => String::new(),
                    other => other.to_string(),
                };
                (k.to_lowercase(), s)
            })
            .collect())
    }

    /// Sanitizes a cookie string to printable ASCII, as the Dart datasource
    /// does before handing it to the HTTP layer.
    pub fn clean_cookie(raw: &str) -> String {
        raw.chars()
            .filter(|c| ('\x20'..='\x7E').contains(c))
            .collect()
    }
}

/// A refreshable OAuth token.
#[derive(Clone, Debug)]
pub struct OAuthToken {
    pub access_token: String,
    pub refresh_token: String,
    pub expires_at: i64,
}

impl OAuthToken {
    /// True when the token expires in the next 60 seconds.
    pub fn is_expiring(&self) -> bool {
        self.expires_at - now_unix() < 60
    }
}

/// The active auth state, shared with the InnerTube client.
pub struct AuthState {
    mode: RwLock<AuthMode>,
    headers: RwLock<HashMap<String, String>>,
    cookie: RwLock<Option<String>>,
    sapisid: RwLock<Option<String>>,
    origin: RwLock<String>,
    oauth: RwLock<Option<OAuthToken>>,
    credentials: RwLock<Option<(String, String)>>,
    mac_salt: RwLock<Option<String>>,
    http: reqwest::Client,
}

impl AuthState {
    pub fn new(config: &YtAuthConfig) -> Self {
        let state = Self {
            mode: RwLock::new(AuthMode::Unauthorized),
            headers: RwLock::new(HashMap::new()),
            cookie: RwLock::new(None),
            sapisid: RwLock::new(None),
            origin: RwLock::new(YTM_DOMAIN.to_string()),
            oauth: RwLock::new(None),
            credentials: RwLock::new(None),
            mac_salt: RwLock::new(None),
            http: reqwest::Client::builder()
                .timeout(Duration::from_secs(20))
                .build()
                .unwrap_or_default(),
        };
        if let Err(e) = state.apply(config) {
            eprintln!("fouca: could not apply InnerTube auth config: {e}");
        }
        state
    }

    /// Applies a new configuration, replacing any previous auth.
    pub fn apply(&self, config: &YtAuthConfig) -> Result<(), String> {
        let headers = config.parse_headers()?;
        let mut mode = AuthMode::Unauthorized;
        let mut sapisid = None;
        let mut origin = YTM_DOMAIN.to_string();
        let mut oauth = None;
        let mut mac_salt = None;

        let raw_cookie = headers
            .get("cookie")
            .cloned()
            .or_else(|| config.cookie.as_deref().map(YtAuthConfig::clean_cookie))
            .filter(|c| !c.is_empty());
        let authorization = headers.get("authorization").cloned().unwrap_or_default();

        if let Some(creds) = config
            .oauth_client_id
            .as_deref()
            .zip(config.oauth_client_secret.as_deref())
        {
            *self.credentials.write().unwrap() = Some((creds.0.to_string(), creds.1.to_string()));
        }

        if raw_cookie.is_some() && authorization.contains("SAPISIDHASH") {
            mode = AuthMode::Browser;
        } else if authorization.starts_with("Bearer") {
            mode = AuthMode::OAuthFull;
        } else if headers.contains_key("access_token") {
            mode = AuthMode::OAuthClient;
            let token = OAuthToken {
                access_token: headers
                    .get("access_token")
                    .cloned()
                    .unwrap_or_default(),
                refresh_token: headers
                    .get("refresh_token")
                    .cloned()
                    .unwrap_or_default(),
                expires_at: headers
                    .get("expires_at")
                    .and_then(|v| v.parse().ok())
                    .unwrap_or(0),
            };
            oauth = Some(token);
        } else if headers.contains_key("x-goog-api-key") && headers.contains_key("salt") {
            mode = AuthMode::Mac;
            mac_salt = headers.get("salt").cloned();
        } else if let Some(raw) = raw_cookie.as_deref() {
            // Ecilaes stores only the cookie; SAPISIDHASH is derived per request.
            let sid = sapisid_from_cookie(raw);
            if !sid.is_empty() {
                mode = AuthMode::Browser;
                sapisid = Some(sid);
            }
        }

        if mode == AuthMode::Browser {
            if let Some(ref c) = raw_cookie {
                if sapisid.is_none() {
                    sapisid = Some(sapisid_from_cookie(c));
                }
            }
            if let Some(orig) = headers
                .get("x-origin")
                .or_else(|| headers.get("origin"))
            {
                origin = orig.clone();
            }
        }

        *self.mode.write().unwrap() = mode;
        *self.headers.write().unwrap() = headers;
        *self.cookie.write().unwrap() = raw_cookie;
        *self.sapisid.write().unwrap() = sapisid;
        *self.origin.write().unwrap() = origin;
        *self.oauth.write().unwrap() = oauth;
        *self.mac_salt.write().unwrap() = mac_salt;
        Ok(())
    }

    pub fn mode(&self) -> AuthMode {
        *self.mode.read().unwrap()
    }

    /// Whether this state can access personal library / account endpoints.
    pub fn is_authenticated(&self) -> bool {
        self.mode() != AuthMode::Unauthorized
    }

    /// The headers a catalog request needs, given its URL path and JSON body.
    pub async fn headers(
        &self,
        path_and_query: &str,
        body: &str,
    ) -> Result<HashMap<String, String>, String> {
        let mode = self.mode();
        if mode == AuthMode::OAuthClient {
            self.ensure_fresh_oauth().await?;
        }
        let mut headers = self.headers.read().unwrap().clone();
        headers.insert("Content-Type".to_string(), "application/json".to_string());
        headers.insert(
            "User-Agent".to_string(),
            crate::innertube::YouTubeClient::WEB_REMIX_USER_AGENT.to_string(),
        );
        headers.insert("Origin".to_string(), YTM_DOMAIN.to_string());

        match mode {
            AuthMode::Unauthorized => {}
            AuthMode::Browser => {
                if let Some(ref c) = *self.cookie.read().unwrap() {
                    headers.insert("Cookie".to_string(), c.clone());
                }
                let sid = self.sapisid.read().unwrap().clone();
                let origin = self.origin.read().unwrap().clone();
                if let Some(sid) = sid.filter(|s| !s.is_empty()) {
                    headers.insert(
                        "Authorization".to_string(),
                        sapisid_hash(&sid, &origin),
                    );
                }
            }
            AuthMode::OAuthFull => {
                if let Some(auth) = headers.get("authorization").cloned() {
                    headers.insert("Authorization".to_string(), auth);
                }
                headers.insert(
                    "X-Goog-Request-Time".to_string(),
                    now_unix().to_string(),
                );
            }
            AuthMode::OAuthClient => {
                if let Some(token) = self.oauth.read().unwrap().as_ref() {
                    headers.insert(
                        "Authorization".to_string(),
                        format!("Bearer {}", token.access_token),
                    );
                }
                headers.insert(
                    "X-Goog-Request-Time".to_string(),
                    now_unix().to_string(),
                );
            }
            AuthMode::Mac => {
                if let Some(key) = headers.get("x-goog-api-key").cloned() {
                    headers.insert("X-Goog-API-Key".to_string(), key);
                }
                if let Some(salt) = self.mac_salt.read().unwrap().clone() {
                    headers.insert(
                        "X-Goog-Signature".to_string(),
                        mac_signature(&salt, path_and_query, body)?,
                    );
                }
            }
        }
        Ok(headers)
    }

    /// The query suffix used by InnerTube requests (browser auth needs the API key).
    pub fn query_suffix(&self) -> &'static str {
        if self.mode() == AuthMode::Browser {
            "&prettyPrint=false&key="
        } else {
            "&prettyPrint=false"
        }
    }

    /// The full query string, including the browser API key when needed.
    pub fn query_string(&self) -> String {
        if self.mode() == AuthMode::Browser {
            format!("?alt=json&prettyPrint=false&key={YTM_KEY}")
        } else {
            "?prettyPrint=false&alt=json".to_string()
        }
    }

    /// Refresh the OAuth access token when it is within a minute of expiry.
    async fn ensure_fresh_oauth(&self) -> Result<(), String> {
        let expiring = self
            .oauth
            .read()
            .unwrap()
            .as_ref()
            .map(|t| t.is_expiring())
            .unwrap_or(true);
        if !expiring {
            return Ok(());
        }
        let creds = self.credentials.read().unwrap().clone();
        let (client_id, client_secret) = creds
            .ok_or_else(|| "OAuth refresh requires client_id and client_secret".to_string())?;
        let refresh_token = self
            .oauth
            .read()
            .unwrap()
            .as_ref()
            .map(|t| t.refresh_token.clone())
            .unwrap_or_default();
        if refresh_token.is_empty() {
            return Err("OAuth refresh token is missing".to_string());
        }
        let resp = self
            .http
            .post("https://oauth2.googleapis.com/token")
            .header("User-Agent", crate::innertube::YouTubeClient::OAUTH_USER_AGENT)
            .form(&[
                ("client_id", client_id),
                ("client_secret", client_secret),
                ("grant_type", "refresh_token".to_string()),
                ("refresh_token", refresh_token.clone()),
            ])
            .send()
            .await
            .map_err(|e| format!("OAuth refresh failed: {e}"))?;
        if !resp.status().is_success() {
            return Err(format!(
                "OAuth refresh failed (HTTP {})",
                resp.status().as_u16()
            ));
        }
        let json: Value = resp
            .json()
            .await
            .map_err(|e| format!("OAuth refresh response unreadable: {e}"))?;
        let access_token = json
            .get("access_token")
            .and_then(|v| v.as_str())
            .ok_or_else(|| "OAuth refresh returned no access_token".to_string())?
            .to_string();
        let expires_in = json
            .get("expires_in")
            .and_then(|v| v.as_i64())
            .unwrap_or(3600);
        *self.oauth.write().unwrap() = Some(OAuthToken {
            access_token,
            refresh_token,
            expires_at: now_unix() + expires_in,
        });
        Ok(())
    }
}

/// Extracts `SAPISID` / `__Secure-*PAPISID` from a raw cookie string.
/// Matches the order in `youtube_datasource.dart` and `ytmusicapi_dart`.
pub fn sapisid_from_cookie(cookie: &str) -> String {
    let mut cookies = HashMap::new();
    for pair in cookie.replace('"', "").split(';') {
        let (key, value) = match pair.split_once('=') {
            Some(pair) => pair,
            None => continue,
        };
        cookies.insert(key.trim().to_string(), value.trim().to_string());
    }
    cookies
        .get("SAPISID")
        .or_else(|| cookies.get("__Secure-3PAPISID"))
        .or_else(|| cookies.get("__Secure-1PAPISID"))
        .cloned()
        .unwrap_or_default()
}

/// Computes `SAPISIDHASH <timestamp>_<sha1(ts sid origin)>`.
pub fn sapisid_hash(sapisid: &str, origin: &str) -> String {
    let ts = now_unix().to_string();
    let mut hasher = Sha1::new();
    use sha1::Digest;
    hasher.update(format!("{ts} {sapisid} {origin}").as_bytes());
    let digest = hex::encode(hasher.finalize());
    format!("SAPISIDHASH {ts}_{digest}")
}

/// Legacy YouTube MAC signature: base64(HMAC-SHA1(salt, path?query + body) || salt).
pub fn mac_signature(salt_b64: &str, path_and_query: &str, body: &str) -> Result<String, String> {
    let salt = base64::engine::general_purpose::STANDARD
        .decode(salt_b64)
        .map_err(|e| format!("invalid MAC salt: {e}"))?;
    let mut mac = Hmac::<Sha1>::new_from_slice(&salt)
        .map_err(|e| format!("invalid MAC key: {e}"))?;
    mac.update(path_and_query.as_bytes());
    mac.update(body.as_bytes());
    let mut out = mac.finalize().into_bytes().to_vec();
    out.extend_from_slice(&salt);
    Ok(base64::engine::general_purpose::STANDARD.encode(out))
}

/// Builds the `context.user` block used when authenticated as a browser.
pub fn user_context(auth: &AuthState) -> Value {
    if auth.is_authenticated() {
        json!({ "enableUsemsg": true, "usemsg": true })
    } else {
        json!({})
    }
}

fn now_unix() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs() as i64
}

/// The base API URL for catalog requests.
pub const CATALOG_BASE: &str = YTM_BASE_API;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sapisid_prefers_secure_3p_and_falls_back() {
        assert_eq!(
            sapisid_from_cookie("a=1; SAPISID=plain; __Secure-3PAPISID=sec3"),
            "plain"
        );
        assert_eq!(
            sapisid_from_cookie("a=1; __Secure-1PAPISID=sec1"),
            "sec1"
        );
        assert_eq!(sapisid_from_cookie("a=1"), "");
    }

    #[test]
    fn sapisid_hash_is_timestamped_sha1() {
        let value = sapisid_hash("sid", YTM_DOMAIN);
        assert!(value.starts_with("SAPISIDHASH "));
        let (prefix, rest) = value.split_once(' ').unwrap();
        assert_eq!(prefix, "SAPISIDHASH");
        let (ts, hex) = rest.split_once('_').unwrap();
        assert_eq!(ts.len(), 10);
        assert_eq!(hex.len(), 40);
    }

    #[test]
    fn mac_signature_is_deterministic_and_carries_the_salt() {
        let salt = base64::engine::general_purpose::STANDARD.encode(b"0123456789ab");
        let sig = mac_signature(&salt, "/youtubei/v1/browse?alt=json", "{}").unwrap();
        assert_eq!(
            sig,
            mac_signature(&salt, "/youtubei/v1/browse?alt=json", "{}").unwrap()
        );
        assert_ne!(
            sig,
            mac_signature(&salt, "/youtubei/v1/search?alt=json", "{}").unwrap()
        );
        let raw = base64::engine::general_purpose::STANDARD.decode(&sig).unwrap();
        assert_eq!(&raw[raw.len() - 12..], b"0123456789ab");
    }

    #[test]
    fn auth_modes_are_detected_from_the_json_headers() {
        let browser = YtAuthConfig {
            auth_json: Some(
                json!({
                    "cookie": "SAPISID=abc",
                    "authorization": "SAPISIDHASH dummy"
                })
                .to_string(),
            ),
            ..Default::default()
        };
        assert_eq!(AuthState::new(&browser).mode(), AuthMode::Browser);

        let bearer = YtAuthConfig {
            auth_json: Some(json!({"authorization": "Bearer tok"}).to_string()),
            ..Default::default()
        };
        assert_eq!(AuthState::new(&bearer).mode(), AuthMode::OAuthFull);

        let oauth = YtAuthConfig {
            auth_json: Some(
                json!({
                    "access_token": "tok",
                    "refresh_token": "ref",
                    "expires_at": now_unix() + 3600
                })
                .to_string(),
            ),
            ..Default::default()
        };
        assert_eq!(AuthState::new(&oauth).mode(), AuthMode::OAuthClient);

        let mac = YtAuthConfig {
            auth_json: Some(
                json!({"x-goog-api-key": "key", "salt": "MDEyMzQ1Njc4OWFi"}).to_string(),
            ),
            ..Default::default()
        };
        assert_eq!(AuthState::new(&mac).mode(), AuthMode::Mac);

        let cookie_only = YtAuthConfig {
            cookie: Some("SAPISID=abc".to_string()),
            ..Default::default()
        };
        assert_eq!(AuthState::new(&cookie_only).mode(), AuthMode::Browser);
    }

    #[tokio::test]
    async fn browser_headers_carry_cookie_and_sapisidhash() {
        let cfg = YtAuthConfig {
            cookie: Some("SAPISID=abc; VISITOR_INFO1_LIVE=xyz".to_string()),
            ..Default::default()
        };
        let auth = AuthState::new(&cfg);
        let headers = auth.headers("/youtubei/v1/search?alt=json", "{}").await.unwrap();
        assert!(headers.get("Cookie").unwrap().contains("SAPISID=abc"));
        assert!(headers.get("Authorization").unwrap().starts_with("SAPISIDHASH "));
        assert!(auth.query_string().contains(YTM_KEY));
    }
}
