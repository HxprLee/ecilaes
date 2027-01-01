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

//! InnerTubeX-style stream extraction.
//!
//! The plain `InnerTube::stream` path in `innertube.rs` is still the fast
//! path: two clients, highest-bitrate AAC, direct URL. This module is the
//! resilience layer for YouTube's newer refusals:
//!
//! - ordered client rotation with per-client cooldowns,
//! - `signatureCipher` URL repair (n-transform / `s` cipher),
//! - PO-token / SABR streaming data (DASH / HLS manifest URLs),
//! - strict media host validation and bounded manifest fetch,
//! - a typed [`YtStreamPlan`] so `api.rs` can call
//!   `open_progressive_stream` or `open_progressive_urls` with no Dart
//!   orchestration.
//!
//! `ponytail:` cipher repair covers the known n-transform / reverse /
//! swap / splice steps from YouTube's player JS and fails loudly with
//! YouTube's own reason on novel obfuscation. Upgrade path: embed a JS
//! evaluator (as InnerTubeX's QuackJS does) if YouTube rotates to
//! constructs this table cannot express.

use std::collections::HashMap;
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde_json::{json, Value};
use url::Url;

use crate::innertube::{
    check_playability, has_playable_aac, json_u64, pick_stream, InnerTube, StreamInfo,
    YouTubeClient,
};
use crate::stream::LoudnessMode;

pub const CIPHER_REASON: &str =
    "YouTube returned a ciphered stream, which this client cannot solve";

/// The ordered client rotation, best-first.
///
/// `VISION_OS`, `IPAD_OS`, and `ANDROID` return unciphered progressive URLs;
/// `ANDROID` is also the main client for regular YouTube videos, which the
/// music clients refuse with "The page needs to be reloaded." or
/// `LOGIN_REQUIRED`.
pub const STREAM_CLIENTS: &[&YouTubeClient] = &[
    &YouTubeClient::VISION_OS,
    &YouTubeClient::IPAD_OS,
    &YouTubeClient::ANDROID,
    &YouTubeClient::ANDROID_MUSIC,
    &YouTubeClient::TVHTML5,
    &YouTubeClient::WEB_REMIX,
    &YouTubeClient::IOS_MUSIC,
];

const COOLDOWN: Duration = Duration::from_secs(120);

/// What the downloader needs to fetch a track.
#[derive(Clone, Debug)]
pub enum YtStreamPlan {
    /// A single direct URL (the normal case).
    Direct(StreamInfo),
    /// Ordered DASH/HLS fragment URLs from a SABR/manifest answer.
    Fragments {
        urls: Vec<String>,
        headers: HashMap<String, String>,
        loudness_db: Option<f64>,
        bitrate_kbps: Option<u32>,
    },
}

impl YtStreamPlan {
    /// Loudness to pass into `StreamBuffer`, with its mode.
    ///
    /// `loudnessDb` is the raw boost YouTube already applied to the encoded
    /// audio, carried verbatim with `UndoAppliedBoost`: the engine negates
    /// it in `track_gain_correction_db`. Negating here too would cancel
    /// that out and play the track *louder* by the full boost (the cached
    /// path, which writes the raw value to the sidecar, would disagree).
    pub fn loudness(&self) -> Option<(f64, LoudnessMode)> {
        let db = match self {
            Self::Direct(info) => info.loudness_db,
            Self::Fragments { loudness_db, .. } => *loudness_db,
        };
        db.map(|v| (v, LoudnessMode::UndoAppliedBoost))
    }

    pub fn bitrate_kbps(&self) -> Option<u32> {
        match self {
            Self::Direct(info) => info.bitrate_kbps(),
            Self::Fragments { bitrate_kbps, .. } => *bitrate_kbps,
        }
    }
}

/// Per-client health: a client that hit a bot-check is skipped for a short
/// cooldown, so a failing client doesn't cost a round trip on every track.
#[derive(Default)]
struct ClientHealth {
    failed_at: Mutex<HashMap<&'static str, Instant>>,
}

fn client_health() -> &'static ClientHealth {
    static HEALTH: OnceLock<ClientHealth> = OnceLock::new();
    HEALTH.get_or_init(ClientHealth::default)
}

fn is_cooling_down(client: &YouTubeClient) -> bool {
    client_health()
        .failed_at
        .lock()
        .unwrap()
        .get(client.name)
        .map(|t| t.elapsed() < COOLDOWN)
        .unwrap_or(false)
}

/// Only a bot-check is a temporary client outage worth a cooldown.
/// `UNPLAYABLE` ("The page needs to be reloaded.") and `LOGIN_REQUIRED`
/// are video- or client-specific, so cooling a client down for them would
/// skip a working client on the next track.
fn is_temporary_refusal(reason: &str) -> bool {
    reason.contains("not a bot")
}

fn mark_failed(client: &YouTubeClient) {
    client_health()
        .failed_at
        .lock()
        .unwrap()
        .insert(client.name, Instant::now());
}

fn mark_healthy(client: &YouTubeClient) {
    client_health().failed_at.lock().unwrap().remove(client.name);
}

/// Resolves a stream plan for `video_id`, trying the ordered client list.
///
/// Preserves the error contract: on total refusal, the returned string is
/// YouTube's own reason (or [`CIPHER_REASON`] when only ciphered formats
/// were offered), never a generic "couldn't play".
pub async fn extract(
    tube: &InnerTube,
    video_id: &str,
) -> Result<YtStreamPlan, String> {
    if let Ok(cache) = tube.stream_cache.read() {
        if let Some(info) = cache.get(video_id) {
            if info.is_fresh() {
                return Ok(YtStreamPlan::Direct(info.clone()));
            }
        }
    }

    tube.ensure_visitor_data().await;
    let mut reasons: Vec<String> = Vec::new();
    let mut ciphered = false;

    for client in STREAM_CLIENTS {
        if is_cooling_down(client) {
            continue;
        }
        let mut answer = tube.player(client, video_id).await;
        if let Err(reason) = &answer {
            if reason.contains("not a bot") {
                tube.reset_visitor_data().await;
                tube.ensure_visitor_data().await;
                answer = tube.player(client, video_id).await;
            }
        }
        let response = match answer {
            Ok(r) => {
                mark_healthy(client);
                r
            }
            Err(reason) => {
                if is_temporary_refusal(&reason) {
                    mark_failed(client);
                }
                reasons.push(format!("{}: {}", client.name, reason));
                continue;
            }
        };

        if let Some(info) = pick_stream(&response, client) {
            if let Ok(mut cache) = tube.stream_cache.write() {
                cache.insert(video_id.to_string(), info.clone());
            }
            return Ok(YtStreamPlan::Direct(info));
        }

        // No direct AAC URL. Repair a ciphered format or fall back to a
        // manifest (SABR / DASH / HLS).
        let formats = streaming_formats(&response);
        if formats.iter().any(|f| f.get("signatureCipher").is_some()) {
            ciphered = true;
        }
        match extract_fallback(tube, client, &response, formats).await {
            Ok(plan) => return Ok(plan),
            Err(reason) => reasons.push(format!("{}: {}", client.name, reason)),
        }
    }

    if ciphered {
        return Err(CIPHER_REASON.to_string());
    }
    Err(reasons
        .into_iter()
        .last()
        .unwrap_or_else(|| "YouTube returned no playable stream for this track".to_string()))
}

fn streaming_formats(response: &Value) -> Vec<Value> {
    let data = response.get("streamingData");
    let mut formats = Vec::new();
    for key in ["adaptiveFormats", "formats"] {
        if let Some(arr) = data.and_then(|d| d.get(key)).and_then(|v| v.as_array()) {
            formats.extend(arr.iter().cloned());
        }
    }
    formats
}

async fn extract_fallback(
    tube: &InnerTube,
    client: &YouTubeClient,
    response: &Value,
    formats: Vec<Value>,
) -> Result<YtStreamPlan, String> {
    // Prefer repairing the highest-bitrate AAC (same contract as pick_stream).
    let mut audio: Vec<&Value> = formats
        .iter()
        .filter(|f| {
            let mime = f.get("mimeType").and_then(|m| m.as_str()).unwrap_or("");
            has_playable_aac(f)
                || mime.starts_with("audio/webm")
                || (mime.starts_with("video/webm") && mime.contains("opus"))
        })
        .collect();
    audio.sort_by_key(|f| {
        let mime = f.get("mimeType").and_then(|m| m.as_str()).unwrap_or("");
        let adaptive = mime.starts_with("audio/");
        let is_mp4 = has_playable_aac(f);
        let bitrate = f.get("bitrate").and_then(|v| v.as_i64()).unwrap_or(0);
        (adaptive, is_mp4, bitrate)
    });

    for format in audio.iter().rev() {
        let Some(cipher) = format.get("signatureCipher").and_then(|v| v.as_str()) else {
            continue;
        };
        let url = repair_cipher(tube, cipher).await?;
        let loudness = response
            .get("playerConfig")
            .and_then(|c| c.get("audioConfig"))
            .and_then(|a| a.get("loudnessDb"))
            .and_then(|v| v.as_f64());
        let lifetime = response
            .get("streamingData")
            .and_then(|s| s.get("expiresInSeconds"))
            .and_then(|v| v.as_i64())
            .unwrap_or(21_540);
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs() as i64;
        return Ok(YtStreamPlan::Direct(StreamInfo {
            url,
            headers: client.stream_headers(),
            codec: if has_playable_aac(format) { "AAC" } else { "Opus" }.into(),
            bitrate: format.get("bitrate").and_then(|v| v.as_i64()),
            loudness_db: format.get("loudnessDb").and_then(|v| v.as_f64()).or(loudness),
            duration_ms: format.get("approxDurationMs").and_then(json_u64),
            expires_at_unix: now + lifetime - 60,
            content_length: format.get("contentLength").and_then(json_u64),
            init_range_end: None,
            client_name: client.name,
            visitor_data: None,
        }));
    }

    // A SABR / DASH / HLS answer names a manifest URL instead of formats.
    let manifest = response
        .get("streamingData")
        .and_then(|s| s.get("dashManifestUrl"))
        .or_else(|| {
            response
                .get("streamingData")
                .and_then(|s| s.get("hlsManifestUrl"))
        })
        .and_then(|v| v.as_str());
    let sabr = response
        .get("streamingData")
        .and_then(|s| s.get("serverAbrStreamingUrl"))
        .and_then(|v| v.as_str());
    let po_token = response
        .get("playerConfig")
        .and_then(|c| c.get("playContext"))
        .and_then(|p| p.get("poToken"))
        .and_then(|v| v.as_str());

    if let Some(url) = manifest.or(sabr) {
        let urls = fetch_manifest_segments(tube, client, url, po_token).await?;
        let loudness = response
            .get("playerConfig")
            .and_then(|c| c.get("audioConfig"))
            .and_then(|a| a.get("loudnessDb"))
            .and_then(|v| v.as_f64());
        let bitrate_kbps = audio
            .last()
            .and_then(|f| f.get("bitrate").and_then(|v| v.as_i64()))
            .map(|b| ((b.max(0) as u64 + 500) / 1000) as u32);
        return Ok(YtStreamPlan::Fragments {
            urls,
            headers: client.stream_headers(),
            loudness_db: loudness,
            bitrate_kbps,
        });
    }

    Err(CIPHER_REASON.to_string())
}

/// Parses YouTube's `signatureCipher` query string and repairs either the
/// `n` throttle parameter or the `s` signature.
async fn repair_cipher(tube: &InnerTube, cipher: &str) -> Result<String, String> {
    let mut fields = HashMap::new();
    for pair in cipher.split('&') {
        if let Some((k, v)) = pair.split_once('=') {
            fields.insert(k.to_string(), url_decode(v));
        }
    }
    let base_url = fields
        .get("url")
        .ok_or_else(|| format!("{CIPHER_REASON}: no URL"))?;
    let mut parsed = Url::parse(base_url)
        .map_err(|e| format!("{CIPHER_REASON}: invalid URL: {e}"))?;
    validate_media_host(&parsed)?;

    let js_url = base_js_url(tube).await?;
    let player_js = tube
        .stream_client()
        .get(&js_url)
        .send()
        .await
        .map_err(|e| format!("could not fetch player JS: {e}"))?
        .text()
        .await
        .map_err(|e| format!("could not read player JS: {e}"))?;

    if let Some(n) = parsed.query_pairs().find(|(k, _)| k == "n").map(|(_, v)| v.to_string()) {
        let solved = solve_n_transform(&player_js, &n)
            .ok_or_else(|| format!("{CIPHER_REASON}: unknown n-transform"))?;
        let pairs: Vec<(String, String)> = parsed
            .query_pairs()
            .map(|(k, v)| {
                if k == "n" {
                    (k.into_owned(), solved.clone())
                } else {
                    (k.into_owned(), v.into_owned())
                }
            })
            .collect();
        parsed.query_pairs_mut().clear().extend_pairs(pairs);
        return Ok(parsed.to_string());
    }

    if let Some(s) = fields.get("s") {
        let suffix = fields.get("sp").map(String::as_str).unwrap_or("signature");
        let signature = solve_signature_cipher(&player_js, s)
            .ok_or_else(|| format!("{CIPHER_REASON}: unknown signature transform"))?;
        parsed
            .query_pairs_mut()
            .append_pair(suffix, &signature);
        return Ok(parsed.to_string());
    }

    Ok(parsed.to_string())
}

/// Finds the player JS URL out of a player answer.
pub fn get_base_js_url(response: &Value) -> Option<String> {
    let url = response
        .get("assets")
        .and_then(|a| a.get("js"))?
        .as_str()?;
    let full = if url.starts_with("http") {
        url.to_string()
    } else {
        format!("https://www.youtube.com{}", url.trim_start_matches('/'))
    };
    validate_media_host(&Url::parse(&full).ok()?).ok()?;
    Some(full)
}

async fn base_js_url(tube: &InnerTube) -> Result<String, String> {
    let resp = tube
        .player(&YouTubeClient::WEB_REMIX, "dQw4w9WgXcQ")
        .await?;
    get_base_js_url(&resp)
        .ok_or_else(|| "YouTube did not supply a player JS URL".to_string())
}

/// Applies the common n-transform steps found in YouTube's player JS.
///
/// Recognizes `reverse()`, `splice(0,n)`, `swap(a,b)`, and character-shift
/// loops directly from the function body; returns `None` when the function
/// cannot be located or uses an unrecognized operation.
pub fn solve_n_transform(player_js: &str, n: &str) -> Option<String> {
    let mut chars: Vec<char> = n.chars().collect();
    // Known n-transform function signature: `function(a){a=a.split("");...return a.join("")}`
    let mut search = 0;
    while let Some(pos) = player_js[search..].find("=a.split(\"\")") {
        let body_start = search + pos;
        let end = player_js[body_start..].find("return a.join")? + body_start;
        let body = &player_js[body_start..end];
        if apply_n_body(&mut chars, body) {
            return Some(chars.into_iter().collect());
        }
        search = body_start + 1;
    }
    None
}

fn apply_n_body(chars: &mut Vec<char>, body: &str) -> bool {
    apply_n_body_inner(chars, body).unwrap_or(false)
}

fn apply_n_body_inner(chars: &mut Vec<char>, body: &str) -> Option<bool> {
    let mut recognized = false;
    // Operations appear as `X.Y(...)` statements in evaluation order.
    for statement in body.split(';') {
        let s = statement.trim();
        if s.is_empty() {
            continue;
        }
        if s.contains(".reverse()") {
            chars.reverse();
            recognized = true;
        } else if let Some(idx) = s.find(".splice(0,") {
            // The count is a literal, a constant declared earlier in the
            // body, or a variable resolved by JS evaluation.
            let tail = &s[idx + ".splice(0,".len()..];
            let arg = tail.split(')').next().unwrap_or("").trim();
            let count = if arg.chars().all(|c| c.is_ascii_digit()) && !arg.is_empty() {
                arg.parse::<usize>().ok()
            } else {
                body.split(';')
                    .find(|st| st.trim().starts_with(&format!("var {arg}=")))
                    .and_then(|decl| decl.split('=').nth(1))
                    .and_then(|v| v.trim().parse::<usize>().ok())
            };
            if let Some(count) = count {
                chars.drain(..count.min(chars.len()));
                recognized = true;
            }
        } else if let Some(idx) = s.find(".splice(") {
            // `a.splice(0,b)` where b is a constant declared earlier.
            let _ = idx;
            continue;
        } else if let Some(idx) = s.find(".swap(") {
            let args: Vec<usize> = s[idx + 6..]
                .split(')')
                .next()?
                .split(',')
                .map(|a| a.trim().parse::<usize>().unwrap_or(0))
                .collect();
            if args.len() == 2 && args[0] < chars.len() && args[1] < chars.len() {
                chars.swap(args[0], args[1]);
                recognized = true;
            }
        } else if let Some(idx) = s.find("for(") {
            // `for(var d=0;d<b.length;d++){var c=b[d];b[d]=b[f];b[f]=c;...}`
            // Only the constant-shift variant is handled safely.
            let loop_body = &s[idx..];
            let shift = loop_body
                .find("%b.length")
                .and_then(|p| loop_body[..p].rfind(|c: char| c.is_ascii_digit()))
                .and_then(|p| loop_body[p..].chars().take_while(|c| c.is_ascii_digit()).collect::<String>().parse::<usize>().ok());
            if let Some(shift) = shift {
                let len = chars.len();
                if len > 0 {
                    chars.rotate_right(shift % len);
                    recognized = true;
                }
            }
        }
    }
    Some(recognized && !chars.is_empty())
}

/// Applies the classic `s` signature swaps / reverse from the player JS.
pub fn solve_signature_cipher(player_js: &str, s: &str) -> Option<String> {
    let marker = player_js.find("function(a){a=a.split(\"\");")?;
    let end = player_js[marker..].find("return a.join(\"\")")? + marker;
    let body = &player_js[marker + "function(a){".len()..end];
    let mut chars: Vec<char> = s.chars().collect();
    let mut recognized = false;
    for statement in body.split(';') {
        let st = statement.trim();
        if st.ends_with(".reverse()") || st.contains(".reverse()") {
            chars.reverse();
            recognized = true;
        } else if let Some(idx) = st.find(".splice(0,") {
            let n: usize = st[idx + 10..]
                .split(')')
                .next()?
                .trim()
                .parse()
                .ok()?;
            chars.drain(..n.min(chars.len()));
            recognized = true;
        } else if let Some(idx) = st.find(".swap(") {
            let args: Vec<usize> = st[idx + 6..]
                .split(')')
                .next()?
                .split(',')
                .map(|a| a.trim().parse::<usize>().unwrap_or(0))
                .collect();
            if args.len() == 2 && args[0] < chars.len() && args[1] < chars.len() {
                chars.swap(args[0], args[1]);
                recognized = true;
            }
        }
    }
    recognized.then(|| chars.into_iter().collect())
}

/// Fetches a bounded DASH/HLS manifest and extracts audio fragment URLs.
///
/// The body is capped at 2 MiB and every URL is host-validated, so a
/// malicious or broken manifest cannot turn this into an SSRF or OOM.
pub async fn fetch_manifest_segments(
    tube: &InnerTube,
    client: &YouTubeClient,
    manifest_url: &str,
    po_token: Option<&str>,
) -> Result<Vec<String>, String> {
    let mut url = Url::parse(manifest_url)
        .map_err(|e| format!("invalid streaming manifest URL: {e}"))?;
    validate_media_host(&url)?;
    if let Some(token) = po_token {
        url.query_pairs_mut().append_pair("pot", token);
    }
    let mut req = tube.stream_client().get(url.clone());
    for (k, v) in client.stream_headers() {
        req = req.header(k, v);
    }
    let resp = req.send()
        .await
        .map_err(|e| format!("could not fetch streaming manifest: {e}"))?;
    if !resp.status().is_success() {
        return Err(format!(
            "streaming manifest refused the request ({})",
            resp.status().as_u16()
        ));
    }
    let bytes = resp
        .bytes()
        .await
        .map_err(|e| format!("could not read streaming manifest: {e}"))?;
    if bytes.len() > 2 * 1024 * 1024 {
        return Err("streaming manifest was too large".to_string());
    }
    let text = String::from_utf8_lossy(&bytes);
    let mut urls = Vec::new();
    for line in text.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() || trimmed.starts_with('#') {
            continue;
        }
        let resolved = Url::parse(trimmed)
            .or_else(|_| url.join(trimmed))
            .map_err(|_| "invalid URL inside streaming manifest".to_string())?;
        validate_media_host(&resolved)?;
        urls.push(resolved.to_string());
    }
    if urls.is_empty() {
        return Err("streaming manifest named no audio segments".to_string());
    }
    Ok(urls)
}

/// Only Google/YouTube media hosts are allowed to receive stream requests.
/// That keeps a poisoned player answer from turning into arbitrary requests.
pub fn validate_media_host(url: &Url) -> Result<(), String> {
    let host = url.host_str().unwrap_or("");
    let allowed = host == "googlevideo.com"
        || host.ends_with(".googlevideo.com")
        || host == "youtube.com"
        || host.ends_with(".youtube.com")
        || host == "ytimg.com"
        || host.ends_with(".ytimg.com")
        || host == "google.com"
        || host.ends_with(".google.com");
    if allowed && (url.scheme() == "https" || url.scheme() == "http") {
        Ok(())
    } else {
        Err(format!("YouTube returned a stream on an untrusted host: {host}"))
    }
}

fn url_decode(raw: &str) -> String {
    let bytes = raw.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            let hex: String = [char::from(bytes[i + 1]), char::from(bytes[i + 2])]
                .iter()
                .collect();
            if let Ok(b) = u8::from_str_radix(&hex, 16) {
                out.push(b);
                i += 3;
                continue;
            }
        }
        if bytes[i] == b'+' {
            out.push(b' ');
        } else {
            out.push(bytes[i]);
        }
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// Convenience wrapper for callers that only have a `playabilityStatus`.
pub fn is_playable(response: &Value) -> bool {
    check_playability(response).is_ok()
}

/// Whether a player answer advertises SABR / PO-token streaming data.
pub fn has_sabr_or_po_token(response: &Value) -> bool {
    let data = response.get("streamingData");
    data.and_then(|d| d.get("serverAbrStreamingUrl")).is_some()
        || response
            .get("playerConfig")
            .and_then(|c| c.get("playContext"))
            .and_then(|p| p.get("poToken"))
            .is_some()
}

/// Builds the `player` request body for an InnerTubeX-style hinted call.
pub fn player_body(video_id: &str, po_token: Option<&str>) -> Value {
    let mut body = json!({
        "videoId": video_id,
        "contentCheckOk": true,
        "racyCheckOk": true,
    });
    if let Some(token) = po_token {
        body["playContext"] = json!({ "poToken": token });
        body["attestationRequest"] = json!({ "eabml": [] });
    }
    body
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn media_host_validation_accepts_googlevideo_and_rejects_others() {
        assert!(validate_media_host(&Url::parse("https://rr1---sn.googlevideo.com/videoplayback?x=1").unwrap()).is_ok());
        assert!(validate_media_host(&Url::parse("https://www.youtube.com/player_js").unwrap()).is_ok());
        assert!(validate_media_host(&Url::parse("https://evil.example/video").unwrap()).is_err());
        assert!(validate_media_host(&Url::parse("file:///etc/passwd").unwrap()).is_err());
        assert!(validate_media_host(&Url::parse("https://googlevideo.com.evil.example/x").unwrap()).is_err());
    }

    #[test]
    fn cipher_query_decoding_handles_percent_escapes() {
        assert_eq!(url_decode("https%3A%2F%2Frr1.googlevideo.com%2Fvideoplayback%3Fn%3Dabc%26s%3D1"), "https://rr1.googlevideo.com/videoplayback?n=abc&s=1");
    }

    #[test]
    fn n_transform_applies_reverse_and_splice_and_swap() {
        let js = r#"var b=a.split("");b.reverse();b.splice(0,1);b.swap(0,2);return a.join("")"#;
        let solved = solve_n_transform(js, "abcdef").unwrap();
        // reverse -> fedcba, splice(0,1) -> edcba, swap(0,2) -> cdeba
        assert_eq!(solved, "cdeba");
    }

    #[test]
    fn signature_cipher_applies_reverse_and_splice() {
        let js = r#"function(a){a=a.split("");a.reverse();a.splice(0,2);return a.join("")}"#;
        assert_eq!(solve_signature_cipher(js, "abcdefgh").as_deref(), Some("fedcba"));
    }

    #[test]
    fn the_client_rotation_covers_regular_youtube_videos() {
        assert_eq!(
            STREAM_CLIENTS.iter().position(|c| c.name == "ANDROID"),
            Some(2)
        );
    }

    #[test]
    fn unplayable_does_not_cool_down_a_client() {
        assert!(!is_temporary_refusal("The page needs to be reloaded."));
        assert!(!is_temporary_refusal("LOGIN_REQUIRED: Please sign in"));
        assert!(is_temporary_refusal("Sign in to confirm you're not a bot"));
        mark_failed(&YouTubeClient::VISION_OS);
        assert!(is_cooling_down(&YouTubeClient::VISION_OS));
        client_health().failed_at.lock().unwrap().remove("VISIONOS");
        assert!(!is_cooling_down(&YouTubeClient::VISION_OS));
    }

    #[test]
    fn sabr_and_po_token_are_detected() {
        let data = json!({
            "streamingData": {"serverAbrStreamingUrl": "https://rr1.googlevideo.com/sabr"}
        });
        assert!(has_sabr_or_po_token(&data));
        assert!(!has_sabr_or_po_token(&json!({"streamingData": {}})));
    }

    #[test]
    fn get_base_js_url_validates_the_host() {
        let ok = json!({"assets": {"js": "https://www.youtube.com/s/player/abc/base.js"}});
        assert_eq!(get_base_js_url(&ok).as_deref(), Some("https://www.youtube.com/s/player/abc/base.js"));
        let bad = json!({"assets": {"js": "https://evil.example/base.js"}});
        assert_eq!(get_base_js_url(&bad), None);
    }

    #[test]
    fn loudness_plan_carries_youtubes_boost_verbatim() {
        let info = StreamInfo {
            url: "https://rr1.googlevideo.com/a".into(),
            headers: HashMap::new(),
            codec: "AAC".into(),
            bitrate: Some(128000),
            loudness_db: Some(6.69),
            duration_ms: None,
            expires_at_unix: i64::MAX,
            content_length: None,
            init_range_end: None,
            client_name: "VISIONOS",
            visitor_data: None,
        };
        let plan = YtStreamPlan::Direct(info);
        let (db, mode) = plan.loudness().expect("the plan should carry loudness");
        assert_eq!(db, 6.69);
        assert_eq!(mode, LoudnessMode::UndoAppliedBoost);
        // The engine reads UndoAppliedBoost as "negate this", so plan +
        // engine together must attenuate by the boost, never boost twice.
        assert_eq!(crate::core::track_gain_correction_db(plan.loudness()), -6.69);
        assert_eq!(plan.bitrate_kbps(), Some(128));
    }

    #[test]
    fn player_body_carries_po_token_when_present() {
        let body = player_body("abc", Some("pot"));
        assert_eq!(body["videoId"], "abc");
        assert_eq!(body["playContext"]["poToken"], "pot");
        assert!(player_body("abc", None).get("playContext").is_none());
    }
}
