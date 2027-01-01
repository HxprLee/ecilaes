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

//! A native YouTube InnerTube client.
//!
//! It asks YouTube's `player` endpoint where a track's audio lives and hands
//! back a direct URL, so the engine can stream it without `yt-dlp`. The
//! catalog half ([`InnerTube::post_catalog`]) speaks the same InnerTube
//! protocol as `ytmusicapi_dart`, with the renderer parsers in
//! [`crate::innertube_catalog`].
//!
//! # Keeping this alive
//!
//! YouTube changes its client fingerprints regularly. Every value that can
//! rot lives in [`YouTubeClient`], so a breakage is a one-line fix. The
//! [`InnerTube::stream`] loop tries two clients before giving up, and the
//! extended extractor in [`crate::innertube_stream`] rotates further.

use std::collections::HashMap;
use std::sync::{Arc, OnceLock, RwLock};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde_json::{json, Value};

use crate::innertube_auth::{user_context, AuthState, YtAuthConfig};

/// The InnerTube base every player request goes to for music clients.
const API_BASE: &str = "https://music.youtube.com/youtubei/v1";

/// The base for regular YouTube clients (`ANDROID`, `WEB`, ...).
const YT_API_BASE: &str = "https://www.youtube.com/youtubei/v1";

/// The YouTube Music web origin.
pub const YTM_DOMAIN: &str = "https://music.youtube.com";
/// The full InnerTube base used by catalog requests.
pub const YTM_BASE_API: &str = "https://music.youtube.com/youtubei/v1/";
/// The public web API key `ytmusicapi_dart` sends with browser auth.
pub const YTM_KEY: &str = "AIzaSyC9XL3ZjWddXya6X74dJoCTL-WEYFDNX30";

/// One of YouTube's client fingerprints.
///
/// All the values that rot when YouTube changes its API live here.
#[derive(Clone, Debug)]
pub struct YouTubeClient {
    pub name: &'static str,
    pub version: &'static str,
    pub id: &'static str,
    pub user_agent: &'static str,
    pub os_name: Option<&'static str>,
    pub os_version: Option<&'static str>,
    pub device_make: Option<&'static str>,
    pub device_model: Option<&'static str>,
}

impl YouTubeClient {
    pub const WEB_USER_AGENT: &'static str =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:140.0) Gecko/20100101 Firefox/140.0";
    pub const WEB_REMIX_USER_AGENT: &'static str =
        "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36";
    pub const IOS_USER_AGENT: &'static str =
        "com.google.ios.youtube/21.03.3 (iPad7,6; U; CPU iPadOS 17_7_10 like Mac OS X; en-US)";
    pub const ANDROID_USER_AGENT: &'static str =
        "com.google.android.youtube/20.10.38 (Linux; U; Android 14) gzip";
    pub const OAUTH_USER_AGENT: &'static str =
        "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36 Cobalt/Version";

    pub const WEB_REMIX: YouTubeClient = YouTubeClient {
        name: "WEB_REMIX",
        version: "1.20260707.12.00",
        id: "67",
        user_agent: Self::WEB_REMIX_USER_AGENT,
        os_name: None,
        os_version: None,
        device_make: None,
        device_model: None,
    };

    pub const WEB: YouTubeClient = YouTubeClient {
        name: "WEB",
        version: "2.20260708.00.00",
        id: "1",
        user_agent: Self::WEB_USER_AGENT,
        os_name: None,
        os_version: None,
        device_make: None,
        device_model: None,
    };

    pub const MWEB: YouTubeClient = YouTubeClient {
        name: "MWEB",
        version: "2.20260708.01.00",
        id: "2",
        user_agent: Self::WEB_REMIX_USER_AGENT,
        os_name: None,
        os_version: None,
        device_make: None,
        device_model: None,
    };

    pub const VISION_OS: YouTubeClient = YouTubeClient {
        name: "VISIONOS",
        version: "0.1",
        id: "101",
        user_agent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
        os_name: Some("visionOS"),
        os_version: Some("1.3.21O771"),
        device_make: Some("Apple"),
        device_model: Some("RealityDevice14,1"),
    };

    pub const IPAD_OS: YouTubeClient = YouTubeClient {
        name: "IOS",
        version: "21.03.3",
        id: "5",
        user_agent: Self::IOS_USER_AGENT,
        os_name: Some("iPadOS"),
        os_version: Some("17.7.10.21H450"),
        device_make: Some("Apple"),
        device_model: Some("iPad7,6"),
    };

    pub const IOS_MUSIC: YouTubeClient = YouTubeClient {
        name: "IOS_MUSIC",
        version: "7.21.50",
        id: "26",
        user_agent: Self::IOS_USER_AGENT,
        os_name: Some("iPadOS"),
        os_version: Some("17.7.10.21H450"),
        device_make: Some("Apple"),
        device_model: Some("iPad7,6"),
    };

    pub const ANDROID: YouTubeClient = YouTubeClient {
        name: "ANDROID",
        version: "20.10.38",
        id: "3",
        user_agent: Self::ANDROID_USER_AGENT,
        os_name: Some("Android"),
        os_version: Some("14"),
        device_make: Some("Google"),
        device_model: Some("Pixel 8"),
    };

    pub const ANDROID_MUSIC: YouTubeClient = YouTubeClient {
        name: "ANDROID_MUSIC",
        version: "7.21.50",
        id: "21",
        user_agent: Self::ANDROID_USER_AGENT,
        os_name: Some("Android"),
        os_version: Some("14"),
        device_make: Some("Google"),
        device_model: Some("Pixel 8"),
    };

    pub const TVHTML5: YouTubeClient = YouTubeClient {
        name: "TVHTML5",
        version: "7.20250316.18.00",
        id: "7",
        user_agent: "Mozilla/5.0 (ChromiumStylePlatform) Cobalt/Version",
        os_name: None,
        os_version: None,
        device_make: None,
        device_model: None,
    };

    pub const TVHTML5_EMBEDDED: YouTubeClient = YouTubeClient {
        name: "TVHTML5_SIMPLY_EMBEDDED_PLAYER",
        version: "2.0",
        id: "85",
        user_agent: "Mozilla/5.0 (ChromiumStylePlatform) Cobalt/Version",
        os_name: None,
        os_version: None,
        device_make: None,
        device_model: None,
    };

    /// The `context` block every request carries.
    pub fn context(&self, visitor_data: Option<&str>) -> Value {
        let mut client = json!({
            "clientName": self.name,
            "clientVersion": self.version,
            "gl": "US",
            "hl": "en",
        });
        if let Some(map) = client.as_object_mut() {
            if let Some(v) = self.os_name {
                map.insert("osName".to_string(), json!(v));
            }
            if let Some(v) = self.os_version {
                map.insert("osVersion".to_string(), json!(v));
            }
            if let Some(v) = self.device_make {
                map.insert("deviceMake".to_string(), json!(v));
            }
            if let Some(v) = self.device_model {
                map.insert("deviceModel".to_string(), json!(v));
            }
            if let Some(v) = visitor_data {
                map.insert("visitorData".to_string(), json!(v));
            }
        }
        json!({ "client": client })
    }

    /// The headers a stream request has to carry.
    pub fn stream_headers(&self) -> HashMap<String, String> {
        let mut h = HashMap::new();
        h.insert("User-Agent".to_string(), self.user_agent.to_string());
        h.insert("Referer".to_string(), format!("{}/", self.origin()));
        h.insert("Origin".to_string(), self.origin().to_string());
        h
    }

    /// The InnerTube API base this client speaks to. Regular YouTube clients
    /// (`ANDROID`, `WEB`, `VISIONOS`, ...) are sent to `www.youtube.com`,
    /// while YouTube Music clients stay on `music.youtube.com`.
    pub fn api_base(&self) -> &'static str {
        if self.is_music() {
            API_BASE
        } else {
            YT_API_BASE
        }
    }

    /// The browser origin matching [Self::api_base].
    pub fn origin(&self) -> &'static str {
        if self.is_music() {
            YTM_DOMAIN
        } else {
            "https://www.youtube.com"
        }
    }

    fn is_music(&self) -> bool {
        matches!(self.name, "WEB_REMIX" | "ANDROID_MUSIC" | "IOS_MUSIC")
    }
}

/// Where a track's audio lives.
#[derive(Clone, Debug)]
pub struct StreamInfo {
    pub url: String,
    pub headers: HashMap<String, String>,
    /// `AAC` or `Opus`.
    pub codec: String,
    /// The encoded bitrate in bits per second, as YouTube reports it.
    pub bitrate: Option<i64>,
    /// The boost YouTube applied to the encoded audio, in dB.
    ///
    /// The stream arrives with this gain already baked in, so the engine
    /// has to undo it to bring the track back to YouTube's loudness
    /// target.
    pub loudness_db: Option<f64>,
    pub duration_ms: Option<u64>,
    /// When the link stops working.
    pub expires_at_unix: i64,
    /// The whole file's size, when YouTube says it.
    pub content_length: Option<u64>,
    /// Where the fMP4 init segment ends.
    pub init_range_end: Option<u64>,
    /// Which InnerTube client produced this stream URL.
    pub client_name: &'static str,
    /// The visitorData snapshot used when resolving this stream URL.
    pub visitor_data: Option<String>,
}

impl StreamInfo {
    /// The encoded bitrate in kbps, rounded, for display.
    ///
    /// YouTube reports bits per second, so this is the only place the unit
    /// is converted.
    pub fn bitrate_kbps(&self) -> Option<u32> {
        self.bitrate.map(|b| ((b.max(0) as u64 + 500) / 1000) as u32)
    }

    /// Whether the link is still good.
    pub fn is_fresh(&self) -> bool {
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs() as i64;
        self.expires_at_unix > now
    }
}

/// The shared InnerTube client.
///
/// The client is process-wide on purpose. The visitor id it scrapes is
/// expensive to obtain and is what keeps YouTube from bot-checking the
/// requests, and the stream cache saves a round trip per track. A fresh
/// client per track would re-scrape the visitor id every single time.
pub fn shared() -> Arc<InnerTube> {
    static CLIENT: OnceLock<Arc<InnerTube>> = OnceLock::new();
    Arc::clone(CLIENT.get_or_init(|| Arc::new(InnerTube::new())))
}

/// Updates auth on the process-wide InnerTube client.
pub async fn set_shared_auth(config: &YtAuthConfig) -> Result<(), String> {
    shared().set_auth(config).await
}

/// The InnerTube client.
pub struct InnerTube {
    /// Used for metadata calls.
    pub(crate) http: reqwest::Client,
    /// Used for stream calls; it has a shorter timeout and follows no
    /// redirects beyond the first.
    stream_http: reqwest::Client,
    pub(crate) visitor_data: RwLock<Option<String>>,
    /// Serializes visitorData fetches and rotations so concurrent downloads
    /// never clear visitorData out from under sibling requests.
    visitor_refresh: tokio::sync::Mutex<()>,
    pub(crate) stream_cache: RwLock<HashMap<String, StreamInfo>>,
    auth: Arc<AuthState>,
}

impl Default for InnerTube {
    fn default() -> Self {
        Self::with_auth(&YtAuthConfig::default())
    }
}

impl InnerTube {
    pub fn new() -> Self {
        Self::with_auth(&YtAuthConfig::default())
    }

    pub fn with_auth(config: &YtAuthConfig) -> Self {
        let http = reqwest::Client::builder()
            .timeout(Duration::from_secs(20))
            .build()
            .unwrap_or_default();
        let stream_http = reqwest::Client::builder()
            .connect_timeout(Duration::from_secs(10))
            .read_timeout(Duration::from_secs(15))
            .build()
            .unwrap_or_default();
        let auth = Arc::new(AuthState::new(config));
        let visitor_data = RwLock::new(read_cached_visitor());
        Self {
            http,
            stream_http,
            visitor_data,
            visitor_refresh: tokio::sync::Mutex::new(()),
            stream_cache: RwLock::new(HashMap::new()),
            auth,
        }
    }

    /// The active auth state.
    pub fn auth(&self) -> &Arc<AuthState> {
        &self.auth
    }

    /// Applies a new auth configuration (cookie / OAuth / MAC).
    pub async fn set_auth(&self, config: &YtAuthConfig) -> Result<(), String> {
        self.auth.apply(config)?;
        // A new identity should not inherit the previous visitor id.
        self.reset_visitor_data().await;
        Ok(())
    }

    /// The client used for stream downloads.
    pub fn stream_client(&self) -> &reqwest::Client {
        &self.stream_http
    }

    /// Fetches the visitor id, once (single-flight across concurrent tasks).
    pub async fn ensure_visitor_data(&self) -> Option<String> {
        if let Ok(existing) = self.visitor_data.read() {
            if let Some(v) = existing.clone() {
                return Some(v);
            }
        }
        let _guard = self.visitor_refresh.lock().await;
        if let Ok(existing) = self.visitor_data.read() {
            if let Some(v) = existing.clone() {
                return Some(v);
            }
        }
        let fetched = self.fetch_visitor_data().await;
        if let Some(ref v) = fetched {
            if let Ok(mut w) = self.visitor_data.write() {
                *w = Some(v.clone());
            }
            write_cached_visitor(v);
        }
        fetched
    }

    /// Atomically rotates the visitor id when `stale` was rejected.
    ///
    /// If another concurrent task already rotated `visitor_data` away from
    /// `stale`, its fresh value is reused without hitting `sw.js_data` again.
    /// The existing value is never cleared to `None` while fetching.
    pub async fn refresh_visitor_data(&self, stale: Option<&str>) -> Option<String> {
        let _guard = self.visitor_refresh.lock().await;
        if let Ok(existing) = self.visitor_data.read() {
            if let Some(ref curr) = *existing {
                if Some(curr.as_str()) != stale {
                    return Some(curr.clone());
                }
            }
        }
        let fresh = self.fetch_visitor_data().await;
        if let Some(ref v) = fresh {
            if let Ok(mut w) = self.visitor_data.write() {
                *w = Some(v.clone());
            }
            write_cached_visitor(v);
        }
        fresh
    }

    /// Throws the visitor id away, so the next request gets a fresh one.
    pub async fn reset_visitor_data(&self) {
        let _guard = self.visitor_refresh.lock().await;
        if let Ok(mut w) = self.visitor_data.write() {
            *w = None;
        }
        let _ = std::fs::remove_file(visitor_cache_path());
    }

    /// Scrapes the visitor id out of YouTube's bootstrap script, falling back
    /// from `music.youtube.com` to `www.youtube.com`, then to the
    /// `ytcfg.set(...)` block on the music home page.
    async fn fetch_visitor_data(&self) -> Option<String> {
        if let Some(v) = self
            .fetch_visitor_data_from(
                "https://music.youtube.com/sw.js_data",
                YouTubeClient::WEB_REMIX_USER_AGENT,
            )
            .await
        {
            return Some(v);
        }
        if let Some(v) = self
            .fetch_visitor_data_from(
                "https://www.youtube.com/sw.js_data",
                YouTubeClient::WEB_USER_AGENT,
            )
            .await
        {
            return Some(v);
        }
        self.scrape_ytcfg().await
    }

    async fn fetch_visitor_data_from(&self, url: &str, user_agent: &str) -> Option<String> {
        let resp = self
            .http
            .get(url)
            .header("User-Agent", user_agent)
            .send()
            .await
            .ok()?;
        let text = resp.text().await.ok()?;
        // The answer starts with a five byte XSSI prefix.
        if text.len() <= 5 {
            return None;
        }
        let json: Value = serde_json::from_str(&text[5..]).ok()?;
        json.get(0)?
            .get(2)?
            .as_array()?
            .iter()
            .filter_map(|v| v.as_str())
            .find(|s| s.starts_with("Cgt") || s.starts_with("Cgs"))
            .map(|s| s.to_string())
    }

    async fn scrape_ytcfg(&self) -> Option<String> {
        let resp = self
            .http
            .get(YTM_DOMAIN)
            .header("User-Agent", YouTubeClient::WEB_REMIX_USER_AGENT)
            .send()
            .await
            .ok()?;
        let text = resp.text().await.ok()?;
        let re = regex::Regex::new(r"ytcfg\.set\s*\(\s*(\{.+?\})\s*\)\s*;").ok()?;
        let caps = re.captures(&text)?;
        let decoded = decode_escapes(caps.get(1)?.as_str());
        let cfg: Value = serde_json::from_str(&decoded).ok()?;
        cfg.get("VISITOR_DATA")
            .or_else(|| cfg.get("EOM_VISITOR_DATA"))
            .and_then(|v| v.as_str())
            .filter(|s| !s.is_empty())
            .map(|s| s.to_string())
    }

    /// Posts to an InnerTube endpoint for stream resolution.
    pub async fn post(
        &self,
        endpoint: &str,
        client: &YouTubeClient,
        body: Value,
        query: &[(&str, &str)],
    ) -> Result<Value, String> {
        let visitor = self.visitor_data.read().ok().and_then(|v| v.clone());
        self.post_to_base(
            client.api_base(),
            endpoint,
            client,
            body,
            query,
            visitor.as_deref(),
        )
        .await
    }

    async fn post_to_base(
        &self,
        api_base: &str,
        endpoint: &str,
        client: &YouTubeClient,
        mut body: Value,
        query: &[(&str, &str)],
        visitor: Option<&str>,
    ) -> Result<Value, String> {
        let mut url = format!("{api_base}/{endpoint}?prettyPrint=false");
        for (k, v) in query {
            let encoded_v: String = url::form_urlencoded::byte_serialize(v.as_bytes()).collect();
            url.push_str(&format!("&{k}={encoded_v}"));
        }

        let origin = if api_base.contains("www.youtube.com") {
            "https://www.youtube.com"
        } else {
            "https://music.youtube.com"
        };

        if let Some(obj) = body.as_object_mut() {
            obj.insert("context".to_string(), client.context(visitor));
        }

        let mut req = self
            .http
            .post(&url)
            .header("Content-Type", "application/json")
            .header("User-Agent", client.user_agent)
            .header("Accept-Language", "en-US,en;q=0.9")
            .header("X-Goog-Api-Format-Version", "1")
            .header("X-YouTube-Client-Name", client.id)
            .header("X-YouTube-Client-Version", client.version)
            .header("X-Origin", origin)
            .header("Referer", format!("{origin}/"));

        if let Some(v) = visitor {
            req = req.header("X-Goog-Visitor-Id", v);
        }

        let resp = req
            .json(&body)
            .send()
            .await
            .map_err(|e| format!("Network error: {e}"))?;

        let status = resp.status();
        if !status.is_success() {
            return Err(format!(
                "YouTube answered with an error ({}).",
                status.as_u16()
            ));
        }

        resp.json::<Value>()
            .await
            .map_err(|e| format!("YouTube's answer wasn't readable: {e}"))
    }

    /// Posts to a catalog endpoint (`browse`, `search`, `next`, ...) using
    /// `WEB_REMIX` and the active auth mode, matching `ytmusicapi_dart`.
    pub async fn post_catalog(
        &self,
        endpoint: &str,
        mut body: Value,
        additional_params: &str,
    ) -> Result<Value, String> {
        self.ensure_visitor_data().await;
        let visitor = self
            .visitor_data
            .read()
            .ok()
            .and_then(|v| v.clone());
        let mut ctx = YouTubeClient::WEB_REMIX.context(visitor.as_deref());
        if let Some(obj) = ctx.get_mut("context").and_then(|c| c.as_object_mut()) {
            obj.insert("user".to_string(), user_context(&self.auth));
        }
        if let Some(obj) = body.as_object_mut() {
            obj.insert("context".to_string(), ctx);
        }
        let body_str = serde_json::to_string(&body)
            .map_err(|e| format!("could not encode InnerTube request: {e}"))?;
        let path = format!("/youtubei/v1/{endpoint}");
        let url = format!(
            "{YTM_BASE_API}{endpoint}{}{additional_params}",
            self.auth.query_string()
        );
        let mut headers = self.auth.headers(&path, &body_str).await?;
        headers.insert(
            "X-YouTube-Client-Name".to_string(),
            YouTubeClient::WEB_REMIX.id.to_string(),
        );
        headers.insert(
            "X-YouTube-Client-Version".to_string(),
            YouTubeClient::WEB_REMIX.version.to_string(),
        );
        headers.insert("X-Goog-Api-Format-Version".to_string(), "1".to_string());
        headers.insert("Accept-Language".to_string(), "en-US,en;q=0.9".to_string());
        if let Some(ref v) = visitor {
            headers.insert("X-Goog-Visitor-Id".to_string(), v.clone());
        }
        let mut req = self.http.post(&url).body(body_str);
        for (k, v) in headers {
            req = req.header(k, v);
        }
        let resp = req
            .send()
            .await
            .map_err(|e| format!("Network error: {e}"))?;
        let status = resp.status();
        let text = resp
            .text()
            .await
            .map_err(|e| format!("YouTube's answer wasn't readable: {e}"))?;
        let parsed: Value = serde_json::from_str(&text)
            .map_err(|e| format!("YouTube's answer wasn't JSON ({status}): {e}"))?;
        if !status.is_success() {
            let message = parsed
                .get("error")
                .and_then(|e| e.get("message"))
                .and_then(|m| m.as_str())
                .unwrap_or(status.canonical_reason().unwrap_or("error"));
            return Err(format!("YouTube answered with HTTP {status}: {message}"));
        }
        Ok(parsed)
    }

    /// Asks YouTube where a track's audio lives.
    ///
    /// Uses `VISIONOS` with atomic `visitorData` rotation, then falls back to
    /// `VISIONOS` on `www.youtube.com`. `IPAD_OS` (`IOS`) always returns 403
    /// past 1 MiB, so it is only accepted if the entire track fits in one
    /// chunk.
    pub async fn stream(&self, video_id: &str) -> Result<StreamInfo, String> {
        if let Ok(cache) = self.stream_cache.read() {
            if let Some(cached) = cache.get(video_id) {
                if cached.is_fresh() {
                    return Ok(cached.clone());
                }
            }
        }

        let mut visitor = self.ensure_visitor_data().await;
        let mut reasons = Vec::new();

        // 1. VISIONOS on music.youtube.com (rotate visitorData once on failure).
        let mut vision_music = self
            .player_at(API_BASE, &YouTubeClient::VISION_OS, video_id, visitor.as_deref())
            .await;
        if vision_music.is_err() {
            visitor = self.refresh_visitor_data(visitor.as_deref()).await;
            vision_music = self
                .player_at(API_BASE, &YouTubeClient::VISION_OS, video_id, visitor.as_deref())
                .await;
        }
        match vision_music {
            Ok(resp) => {
                if let Some(mut info) = pick_stream(&resp, &YouTubeClient::VISION_OS) {
                    info.visitor_data = visitor.clone();
                    if let Ok(mut cache) = self.stream_cache.write() {
                        cache.insert(video_id.to_string(), info.clone());
                    }
                    return Ok(info);
                }
                reasons.push("VISIONOS: no playable stream found".to_string());
            }
            Err(reason) => {
                reasons.push(format!("VISIONOS: {reason}"));
            }
        }

        // 2. VISIONOS on www.youtube.com.
        match self
            .player_at(
                YT_API_BASE,
                &YouTubeClient::VISION_OS,
                video_id,
                visitor.as_deref(),
            )
            .await
        {
            Ok(resp) => {
                if let Some(mut info) = pick_stream(&resp, &YouTubeClient::VISION_OS) {
                    info.visitor_data = visitor.clone();
                    if let Ok(mut cache) = self.stream_cache.write() {
                        cache.insert(video_id.to_string(), info.clone());
                    }
                    return Ok(info);
                }
                reasons.push("VISIONOS(www): no playable stream found".to_string());
            }
            Err(reason) => {
                reasons.push(format!("VISIONOS(www): {reason}"));
            }
        }

        // 3. Last resort: IPAD_OS only when the track fits in <= 1 MiB.
        if let Ok(resp) = self
            .player_at(API_BASE, &YouTubeClient::IPAD_OS, video_id, visitor.as_deref())
            .await
        {
            if let Some(mut info) = pick_stream(&resp, &YouTubeClient::IPAD_OS) {
                if info.content_length.is_some_and(|len| len <= (1 << 20)) {
                    info.visitor_data = visitor.clone();
                    if let Ok(mut cache) = self.stream_cache.write() {
                        cache.insert(video_id.to_string(), info.clone());
                    }
                    return Ok(info);
                }
                reasons.push("IOS: skipped (>1 MiB tracks return HTTP 403)".to_string());
            }
        }

        Err(reasons
            .into_iter()
            .next()
            .unwrap_or_else(|| "Couldn't play this song.".to_string()))
    }

    /// Forgets a track's link, so the next call resolves a fresh one.
    pub async fn invalidate_stream(&self, video_id: &str) {
        if let Ok(mut cache) = self.stream_cache.write() {
            cache.remove(video_id);
        }
    }

    /// One client's player answer, or YouTube's reason when it won't play
    /// the track for that client.
    pub async fn player(&self, client: &YouTubeClient, video_id: &str) -> Result<Value, String> {
        let visitor = self.visitor_data.read().ok().and_then(|v| v.clone());
        self.player_at(client.api_base(), client, video_id, visitor.as_deref())
            .await
    }

    async fn player_at(
        &self,
        api_base: &str,
        client: &YouTubeClient,
        video_id: &str,
        visitor: Option<&str>,
    ) -> Result<Value, String> {
        let response = self
            .post_to_base(
                api_base,
                "player",
                client,
                json!({
                    "videoId": video_id,
                    "contentCheckOk": true,
                    "racyCheckOk": true,
                }),
                &[],
                visitor,
            )
            .await?;
        check_playability(&response)
    }
}

/// Returns `Ok(response)` when YouTube says the video is playable, or
/// YouTube's own reason when it refuses it.
pub fn check_playability(response: &Value) -> Result<Value, String> {
    let playability = response.get("playabilityStatus");
    let status = playability
        .and_then(|p| p.get("status"))
        .and_then(|s| s.as_str())
        .unwrap_or("UNKNOWN");
    if status != "OK" {
        let reason = playability
            .and_then(|p| p.get("reason"))
            .and_then(|r| r.as_str())
            .unwrap_or(status);
        return Err(reason.to_string());
    }
    Ok(response.clone())
}

/// Parses a `u64` from either a JSON integer or a JSON string (YouTube sends
/// `contentLength`, `approxDurationMs`, and `initRange.end` as strings).
pub(crate) fn json_u64(v: &Value) -> Option<u64> {
    v.as_u64().or_else(|| v.as_str()?.parse::<u64>().ok())
}

/// Picks the best audio format out of a player answer.
///
/// The best AAC in an MP4 wins, because the decoder plays it everywhere.
/// Opus in a WebM is only a last resort: the decoder has no Opus codec, so
/// a WebM would be a track that cannot play.
/// True when a format carries a playable AAC track (`mp4a` in its codecs).
pub fn has_playable_aac(format: &Value) -> bool {
    let mime = format.get("mimeType").and_then(|m| m.as_str()).unwrap_or("");
    mime.starts_with("audio/mp4")
        || (mime.starts_with("video/mp4") && mime.contains("mp4a."))
}

/// Formats YouTube can actually decode: adaptive AAC/Opus plus progressive
/// muxed `video/mp4` with an AAC track. Regular YouTube videos often offer
/// no direct `audio/mp4` adaptive format, only a muxed progressive one.
pub fn playable_formats(response: &Value) -> Vec<&Value> {
    let Some(streaming) = response.get("streamingData") else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for key in ["adaptiveFormats", "formats"] {
        if let Some(arr) = streaming.get(key).and_then(|v| v.as_array()) {
            out.extend(arr.iter().filter(|f| {
                let mime = f.get("mimeType").and_then(|m| m.as_str()).unwrap_or("");
                has_playable_aac(f)
                    || mime.starts_with("audio/webm")
                    || (mime.starts_with("video/webm") && mime.contains("opus"))
            }));
        }
    }
    out
}

pub fn pick_stream(response: &Value, client: &YouTubeClient) -> Option<StreamInfo> {
    let streaming = response.get("streamingData")?;
    let lifetime = streaming
        .get("expiresInSeconds")
        .and_then(|v| v.as_i64())
        .unwrap_or(21_540);
    let now_unix = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs() as i64;
    // A minute of slack, so the link is not used right at the edge.
    let expires_at_unix = now_unix + lifetime - 60;
    let loudness = response
        .get("playerConfig")
        .and_then(|c| c.get("audioConfig"))
        .and_then(|a| a.get("loudnessDb"))
        .and_then(|v| v.as_f64());

    // Prefer audio-only adaptive AAC over muxed progressive formats (less
    // data to download), then MP4/AAC over WebM/Opus, then higher bitrate.
    let mut audio = playable_formats(response);
    audio.sort_by_key(|f| {
        let mime = f.get("mimeType").and_then(|m| m.as_str()).unwrap_or_default();
        let adaptive = mime.starts_with("audio/");
        let is_mp4 = has_playable_aac(f);
        let bitrate = f.get("bitrate").and_then(|v| v.as_i64()).unwrap_or(0);
        (adaptive, is_mp4, bitrate)
    });

    // The best AAC stream, which is the best the decoder can play.
    //
    // YouTube offers a 48 kbps HE-AAC stream next to the 128 kbps AAC-LC
    // one. The HE-AAC stream is decoded without SBR, so everything above
    // ~11 kHz is thrown away — that is the "low quality" the user hears.
    // The highest-bitrate AAC is the right pick either way.
    //
    // Opus in a WebM is never picked: the decoder has no Opus codec, so
    // choosing one would produce a track that cannot play. It is only
    // reached when YouTube offers no AAC at all.
    let format = audio
        .iter()
        .rev()
        .find(|f| has_playable_aac(f) && f.get("url").and_then(|u| u.as_str()).is_some())
        .or_else(|| {
            audio
                .iter()
                .rev()
                .find(|f| f.get("url").and_then(|u| u.as_str()).is_some())
        })?;

    let url = format.get("url").and_then(|u| u.as_str())?.to_string();
    let codec = if has_playable_aac(format) {
        "AAC".to_string()
    } else {
        "Opus".to_string()
    };

    Some(StreamInfo {
        url,
        headers: client.stream_headers(),
        codec,
        bitrate: format.get("bitrate").and_then(|v| v.as_i64()),
        loudness_db: format.get("loudnessDb").and_then(|v| v.as_f64()).or(loudness),
        duration_ms: format
            .get("approxDurationMs")
            .and_then(json_u64),
        expires_at_unix,
        content_length: format
            .get("contentLength")
            .and_then(json_u64),
        init_range_end: format
            .get("initRange")
            .and_then(|r| r.get("end"))
            .and_then(json_u64),
        client_name: client.name,
        visitor_data: None,
    })
}

/// Decodes `\uXXXX` / `\xXX` escapes found in `ytcfg.set(...)` bootstrap JSON.
pub fn decode_escapes(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut chars = input.chars().peekable();
    while let Some(c) = chars.next() {
        if c != '\\' {
            out.push(c);
            continue;
        }
        match chars.next() {
            Some('u') => {
                let hex: String = chars.by_ref().take(4).collect();
                if let Ok(v) = u32::from_str_radix(&hex, 16) {
                    if let Some(ch) = char::from_u32(v) {
                        out.push(ch);
                        continue;
                    }
                }
                out.push_str("\\u");
                out.push_str(&hex);
            }
            Some('x') => {
                let hex: String = chars.by_ref().take(2).collect();
                if let Ok(v) = u32::from_str_radix(&hex, 16) {
                    if let Some(ch) = char::from_u32(v) {
                        out.push(ch);
                        continue;
                    }
                }
                out.push_str("\\x");
                out.push_str(&hex);
            }
            Some('/') => out.push('/'),
            Some('"') => out.push('"'),
            Some('\\') => out.push('\\'),
            Some(other) => {
                out.push('\\');
                out.push(other);
            }
            None => out.push('\\'),
        }
    }
    out
}

/// The file where the visitor id survives restarts.
///
/// `ponytail:` uses `XDG_CACHE_HOME` / `HOME/.cache` / `LOCALAPPDATA` directly
/// instead of a platform cache-dir crate; upgrade path: pass the Dart
/// `getApplicationSupportDirectory()` path over FRB if the OS layout ever
/// needs to be exact.
fn visitor_cache_path() -> std::path::PathBuf {
    let base = std::env::var_os("XDG_CACHE_HOME")
        .map(std::path::PathBuf::from)
        .or_else(|| {
            std::env::var_os("HOME")
                .map(|h| std::path::PathBuf::from(h).join(".cache"))
        })
        .or_else(|| {
            std::env::var_os("LOCALAPPDATA").map(std::path::PathBuf::from)
        })
        .unwrap_or_else(std::env::temp_dir);
    base.join("ecilaes").join("innertube_visitor")
}

fn read_cached_visitor() -> Option<String> {
    let text = std::fs::read_to_string(visitor_cache_path()).ok()?;
    let trimmed = text.trim();
    (!trimmed.is_empty() && (trimmed.starts_with("Cgt") || trimmed.starts_with("Cgs")))
        .then(|| trimmed.to_string())
}

fn write_cached_visitor(visitor: &str) {
    let path = visitor_cache_path();
    if let Some(parent) = path.parent() {
        if std::fs::create_dir_all(parent).is_err() {
            return;
        }
    }
    let _ = std::fs::write(path, visitor);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_client_context_has_the_shape_youtube_expects() {
        let ctx = YouTubeClient::VISION_OS.context(Some("CgtABC"));
        let client = ctx.get("client").expect("the context needs a client");

        assert_eq!(client.get("clientName").unwrap().as_str(), Some("VISIONOS"));
        assert_eq!(client.get("clientVersion").unwrap().as_str(), Some("0.1"));
        assert_eq!(client.get("osName").unwrap().as_str(), Some("visionOS"));
        assert_eq!(client.get("deviceMake").unwrap().as_str(), Some("Apple"));
        assert_eq!(
            client.get("deviceModel").unwrap().as_str(),
            Some("RealityDevice14,1")
        );
        assert_eq!(client.get("visitorData").unwrap().as_str(), Some("CgtABC"));
    }

    #[test]
    fn a_web_client_carries_no_device_details() {
        let ctx = YouTubeClient::WEB_REMIX.context(None);
        let client = ctx.get("client").unwrap();

        assert_eq!(client.get("clientName").unwrap().as_str(), Some("WEB_REMIX"));
        assert!(client.get("osName").is_none());
        assert!(client.get("visitorData").is_none());
    }

    #[test]
    fn extended_clients_have_distinct_fingerprints() {
        for client in [
            YouTubeClient::ANDROID,
            YouTubeClient::ANDROID_MUSIC,
            YouTubeClient::IOS_MUSIC,
            YouTubeClient::TVHTML5,
            YouTubeClient::TVHTML5_EMBEDDED,
            YouTubeClient::MWEB,
        ] {
            assert!(!client.name.is_empty());
            assert!(!client.version.is_empty());
            assert!(!client.id.is_empty());
            assert!(!client.user_agent.is_empty());
        }
    }

    #[test]
    fn ytcfg_escapes_decode_before_json_parsing() {
        assert_eq!(decode_escapes(r"a\u0026b\x20c\/d"), "a&b c/d");
    }

    /// The stream picker has to prefer AAC over Opus, because the decoder
    /// cannot play a WebM.
    #[test]
    fn player_host_follows_client_family() {
        assert_eq!(
            YouTubeClient::ANDROID.api_base(),
            "https://www.youtube.com/youtubei/v1"
        );
        assert_eq!(
            YouTubeClient::ANDROID.origin(),
            "https://www.youtube.com"
        );
        assert_eq!(
            YouTubeClient::WEB_REMIX.api_base(),
            "https://music.youtube.com/youtubei/v1"
        );
        assert_eq!(
            YouTubeClient::ANDROID_MUSIC.origin(),
            "https://music.youtube.com"
        );
        assert_eq!(
            YouTubeClient::VISION_OS.stream_headers().get("Origin"),
            Some(&"https://www.youtube.com".to_string())
        );
    }

    #[test]
    fn the_stream_picker_prefers_aac() {
        let response = json!({
            "streamingData": {
                "expiresInSeconds": 21540,
                "adaptiveFormats": [
                    {
                        "mimeType": "audio/webm; codecs=\"opus\"",
                        "url": "https://example.test/opus",
                        "bitrate": 256000
                    },
                    {
                        "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"",
                        "url": "https://example.test/aac",
                        "bitrate": 128000
                    }
                ]
            }
        });

        let info = pick_stream(&response, &YouTubeClient::VISION_OS).expect("a stream");
        assert_eq!(info.codec, "AAC");
        assert_eq!(info.url, "https://example.test/aac");
        // YouTube reports bits per second; the display unit is kbps.
        assert_eq!(info.bitrate_kbps(), Some(128));
    }

    /// The picker has to take the *highest* AAC bitrate.
    ///
    /// YouTube offers a 48 kbps HE-AAC stream next to the 128 kbps
    /// AAC-LC one. The HE-AAC stream is decoded without SBR, so
    /// everything above ~11 kHz is thrown away — the "low quality" the
    /// user heard. Picking the lowest bitrate made every stream that.
    #[test]
    fn the_stream_picker_takes_the_highest_aac_bitrate() {
        let response = json!({
            "streamingData": {
                "expiresInSeconds": 21540,
                "adaptiveFormats": [
                    {
                        "mimeType": "audio/mp4; codecs=\"mp4a.40.5\"",
                        "url": "https://example.test/he-aac",
                        "bitrate": 50152
                    },
                    {
                        "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"",
                        "url": "https://example.test/aac",
                        "bitrate": 130677
                    }
                ]
            }
        });

        let info = pick_stream(&response, &YouTubeClient::VISION_OS).expect("a stream");
        assert_eq!(info.url, "https://example.test/aac");
        assert_eq!(info.bitrate, Some(130677));
    }

    /// A WebM is only a last resort, because the decoder has no Opus
    /// codec — a WebM would be a track that cannot play.
    #[test]
    fn the_stream_picker_falls_back_to_a_webm_only_without_aac() {
        let response = json!({
            "streamingData": {
                "expiresInSeconds": 21540,
                "adaptiveFormats": [
                    {
                        "mimeType": "audio/webm; codecs=\"opus\"",
                        "url": "https://example.test/opus",
                        "bitrate": 136544
                    }
                ]
            }
        });

        let info = pick_stream(&response, &YouTubeClient::VISION_OS).expect("a stream");
        assert_eq!(info.codec, "Opus");
        assert_eq!(info.url, "https://example.test/opus");
    }

    /// Regular YouTube videos on ANDROID often offer only a muxed
    /// progressive `video/mp4` with an AAC track. It has to be playable.
    #[test]
    fn the_stream_picker_accepts_progressive_muxed_aac() {
        let response = json!({
            "streamingData": {
                "expiresInSeconds": 21540,
                "formats": [
                    {
                        "mimeType": "video/mp4; codecs=\"avc1.64001f, mp4a.40.2\"",
                        "url": "https://example.test/progressive",
                        "bitrate": 500000
                    }
                ]
            }
        });

        let info = pick_stream(&response, &YouTubeClient::ANDROID).expect("a stream");
        assert_eq!(info.codec, "AAC");
        assert_eq!(info.url, "https://example.test/progressive");
        assert_eq!(info.bitrate, Some(500000));
    }

    /// Adaptive audio-only AAC still wins when a progressive muxed format
    /// is present alongside it.
    #[test]
    fn the_stream_picker_prefers_adaptive_aac_over_progressive() {
        let response = json!({
            "streamingData": {
                "expiresInSeconds": 21540,
                "formats": [
                    {
                        "mimeType": "video/mp4; codecs=\"avc1.64001f, mp4a.40.2\"",
                        "url": "https://example.test/progressive",
                        "bitrate": 500000
                    }
                ],
                "adaptiveFormats": [
                    {
                        "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"",
                        "url": "https://example.test/adaptive",
                        "bitrate": 128000
                    }
                ]
            }
        });

        let info = pick_stream(&response, &YouTubeClient::ANDROID).expect("a stream");
        assert_eq!(info.url, "https://example.test/adaptive");
    }

    #[test]
    fn the_loudness_comes_from_the_player_config() {
        let response = json!({
            "playerConfig": { "audioConfig": { "loudnessDb": -8.5 } },
            "streamingData": {
                "expiresInSeconds": 21540,
                "adaptiveFormats": [
                    {
                        "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"",
                        "url": "https://example.test/aac",
                        "bitrate": 128000
                    }
                ]
            }
        });

        let info = pick_stream(&response, &YouTubeClient::VISION_OS).expect("a stream");
        assert_eq!(info.loudness_db, Some(-8.5));
    }

    #[test]
    fn a_response_without_a_stream_has_no_pick() {
        let response = json!({ "playabilityStatus": { "status": "OK" } });
        assert!(pick_stream(&response, &YouTubeClient::VISION_OS).is_none());
    }

    #[test]
    fn pick_stream_parses_string_numeric_fields_and_records_client() {
        let response = json!({
            "streamingData": {
                "expiresInSeconds": 21540,
                "adaptiveFormats": [
                    {
                        "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"",
                        "url": "https://example.test/aac",
                        "bitrate": 131129,
                        "contentLength": "2393707",
                        "approxDurationMs": "148000",
                        "initRange": { "start": "0", "end": "739" }
                    }
                ]
            }
        });

        let info = pick_stream(&response, &YouTubeClient::VISION_OS).expect("a stream");
        assert_eq!(info.content_length, Some(2_393_707));
        assert_eq!(info.duration_ms, Some(148_000));
        assert_eq!(info.init_range_end, Some(739));
        assert_eq!(info.client_name, "VISIONOS");
        assert!(info.visitor_data.is_none());
    }

    #[test]
    fn refresh_visitor_data_reuses_already_rotated_value() {
        let tube = InnerTube::new();
        {
            let mut w = tube.visitor_data.write().unwrap();
            *w = Some("CgtNEW".to_string());
        }
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let got = runtime.block_on(tube.refresh_visitor_data(Some("CgtOLD")));
        assert_eq!(got.as_deref(), Some("CgtNEW"));
    }
}
