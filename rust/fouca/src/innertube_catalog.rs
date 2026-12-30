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

//! Typed YouTube Music catalog DTOs and renderer parsers.
//!
//! This is the Rust equivalent of `ytmusicapi_dart`'s `parsers/*`,
//! `navigation.dart`, `continuations.dart`, and `helpers.dart`. Where the
//! Dart library throws on a missing renderer key, every helper here is
//! null-safe: absent fields simply become `None`. That fixes the
//! `parseWatchPlaylist` TypeError worked around in
//! `lib/services/youtube_datasource.dart` at the shared root.

use std::collections::HashMap;
use std::time::{SystemTime, UNIX_EPOCH};

use crate::innertube::{InnerTube, YTM_DOMAIN};
use serde::{Deserialize, Serialize};
use serde_json::Value;

/// A thumbnail with its resolution hint.
#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
pub struct Thumbnail {
    pub url: String,
    #[serde(default)]
    pub width: Option<i64>,
    #[serde(default)]
    pub height: Option<i64>,
}

/// A name + optional browse/video ID pair.
#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
pub struct IdName {
    pub name: String,
    #[serde(default)]
    pub id: Option<String>,
}

fn is_false(v: &bool) -> bool {
    !*v
}

fn is_empty_vec<T>(v: &[T]) -> bool {
    v.is_empty()
}

fn is_empty_map(v: &HashMap<String, String>) -> bool {
    v.is_empty()
}

/// A parsed YouTube Music item. `result_type` matches ytmusicapi_dart's
/// lowercase strings (`song`, `album`, `artist`, `playlist`, `video`, ...).
#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct YtItem {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub result_type: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub category: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub video_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub browse_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub playlist_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub channel_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub video_type: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub album: Option<IdName>,
    #[serde(default, skip_serializing_if = "is_empty_vec")]
    pub artists: Vec<IdName>,
    #[serde(default, skip_serializing_if = "is_empty_vec")]
    pub author: Vec<IdName>,
    #[serde(default, skip_serializing_if = "is_empty_vec")]
    pub thumbnails: Vec<Thumbnail>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub duration: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub duration_seconds: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub views: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub year: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub subscribers: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub type_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub subtitle: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub track_count: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub item_count: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub like_status: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub rank: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub trend: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub date: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub audio_playlist_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub shuffle_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub radio_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub length: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub podcast: Option<IdName>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub in_library: Option<bool>,
    #[serde(default, skip_serializing_if = "is_false")]
    pub is_explicit: bool,
    #[serde(default, skip_serializing_if = "is_empty_map")]
    pub feedback_tokens: HashMap<String, String>,
    /// Continuation token to load the next page of this section / shelf.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub continuation: Option<String>,
}

/// A home / explore / mood section.
#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct YtSection {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    #[serde(default)]
    pub items: Vec<YtItem>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub continuation: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub browse_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub params: Option<String>,
}

/// A generic collection of parsed results plus optional continuation.
#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
pub struct YtPage {
    #[serde(default)]
    pub items: Vec<YtItem>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub continuation: Option<String>,
    /// Structured sections, used by home/moods/charts.
    #[serde(default, skip_serializing_if = "is_empty_vec")]
    pub sections: Vec<YtSection>,
}

/// Catalog search filter, matching `ytmusicapi_dart`'s `SearchFilterType`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum SearchFilter {
    Songs,
    Videos,
    Albums,
    Artists,
    Playlists,
    CommunityPlaylists,
    FeaturedPlaylists,
    Uploads,
    Profiles,
    Podcasts,
    Episodes,
}

impl SearchFilter {
    pub fn as_str(&self) -> &'static str {
        match self {
            Self::Songs => "songs",
            Self::Videos => "videos",
            Self::Albums => "albums",
            Self::Artists => "artists",
            Self::Playlists => "playlists",
            Self::CommunityPlaylists => "community_playlists",
            Self::FeaturedPlaylists => "featured_playlists",
            Self::Uploads => "uploads",
            Self::Profiles => "profiles",
            Self::Podcasts => "podcasts",
            Self::Episodes => "episodes",
        }
    }

    #[allow(clippy::should_implement_trait)]
    pub fn from_str(s: &str) -> Option<Self> {
        match s {
            "songs" => Some(Self::Songs),
            "videos" => Some(Self::Videos),
            "albums" => Some(Self::Albums),
            "artists" => Some(Self::Artists),
            "playlists" => Some(Self::Playlists),
            "community_playlists" => Some(Self::CommunityPlaylists),
            "featured_playlists" => Some(Self::FeaturedPlaylists),
            "uploads" => Some(Self::Uploads),
            "profiles" => Some(Self::Profiles),
            "podcasts" => Some(Self::Podcasts),
            "episodes" => Some(Self::Episodes),
            _ => None,
        }
    }
}

// ---------------------------------------------------------------------------
// Navigation: null-safe equivalents of `ytmusicapi_dart/lib/navigation.dart`
// ---------------------------------------------------------------------------

/// Walks a JSON path of object keys and array indices; returns `None` on any
/// missing key, out-of-range index, or type mismatch.
pub fn nav<'a>(root: &'a Value, path: &[&str]) -> Option<&'a Value> {
    let mut cur = root;
    for key in path {
        cur = cur.get(*key)?;
    }
    Some(cur)
}

fn nav_keys<'a>(root: &'a Value, path: &[NavKey]) -> Option<&'a Value> {
    nav_path(root, path)
}

/// Same as [`nav`] but accepts integer indices too (negative = last).
pub fn nav_path<'a>(root: &'a Value, path: &[NavKey]) -> Option<&'a Value> {
    let mut cur = root;
    for key in path {
        cur = match key {
            NavKey::Key(k) => cur.get(*k)?,
            NavKey::Index(i) => {
                let arr = cur.as_array()?;
                let idx = if *i < 0 {
                    arr.len().checked_add_signed(*i as isize)?
                } else {
                    *i as usize
                };
                arr.get(idx)?
            }
        };
    }
    Some(cur)
}

#[derive(Clone, Copy, Debug)]
pub enum NavKey {
    Key(&'static str),
    Index(i64),
}

pub fn nav_path_str<'a>(root: &'a Value, path: &[NavKey]) -> Option<&'a str> {
    nav_path(root, path)?.as_str()
}

pub fn nav_path_i64(root: &Value, path: &[NavKey]) -> Option<i64> {
    nav_path(root, path)?.as_i64()
}

pub fn nav_str<'a>(root: &'a Value, path: &[&str]) -> Option<&'a str> {
    nav(root, path)?.as_str()
}

pub fn nav_i64(root: &Value, path: &[&str]) -> Option<i64> {
    nav(root, path)?.as_i64()
}

pub fn runs_text(value: Option<&Value>) -> Option<String> {
    let mut out = String::new();
    for run in value?.get("runs")?.as_array()? {
        if let Some(t) = run.get("text").and_then(|v| v.as_str()) {
            out.push_str(t);
        }
    }
    (!out.is_empty()).then_some(out)
}

pub fn first_run_text(value: Option<&Value>) -> Option<String> {
    value?
        .get("runs")?
        .as_array()?
        .first()?
        .get("text")?
        .as_str()
        .map(|s| s.to_string())
}

/// Artists from a two-row item's subtitle runs (`EP • Artist`, ...).
/// Linked runs win; plain-text runs (no `navigationEndpoint`) fall back to
/// the song-run classifier so a bare artist name is not dropped.
pub fn subtitle_artists(data: &Value) -> Vec<IdName> {
    let Some(runs) = nav(data, &["subtitle", "runs"]).and_then(|v| v.as_array()) else {
        return Vec::new();
    };
    let linked: Vec<IdName> = runs
        .iter()
        .filter(|r| r.get("navigationEndpoint").is_some())
        .filter_map(|r| parse_id_name(Some(r)))
        .collect();
    if !linked.is_empty() {
        return linked;
    }
    parse_song_runs_skip(nav(data, &["subtitle", "runs"]))
        .artists
        .into_iter()
        .filter(|a| {
            let t = a.name.trim();
            !t.is_empty()
                && t != "•"
                && t != "·"
                && !t.chars().all(|c| c.is_ascii_digit())
        })
        .collect()
}

/// Full joined text of `subtitle.runs` (`EP • Artist`), for card fallbacks.
pub fn subtitle_text(data: &Value) -> Option<String> {
    runs_text(data.get("subtitle"))
}

/// Album artists from a `musicResponsiveHeaderRenderer`: `straplineTextOne`
/// when present (2024+ headers; subtitle is only "EP • 2026"), otherwise the
/// subtitle-derived fallback.
pub fn album_header_artists(header: &Value, fallback: &[IdName]) -> Vec<IdName> {
    let strapline = parse_artists_runs(nav(header, &["straplineTextOne", "runs"]));
    if !strapline.is_empty() {
        strapline
    } else {
        fallback.to_vec()
    }
}

pub fn flex_column(item: &Value, index: usize) -> Option<&Value> {
    item.get("flexColumns")?
        .as_array()?
        .get(index)?
        .get("musicResponsiveListItemFlexColumnRenderer")
}

pub fn flex_runs(item: &Value, index: usize) -> Option<&Value> {
    flex_column(item, index)?.get("text")?.get("runs")
}

pub fn flex_text(item: &Value, index: usize) -> Option<String> {
    first_run_text(flex_column(item, index)?.get("text"))
}

pub fn fixed_runs(item: &Value, index: usize) -> Option<&Value> {
    item.get("fixedColumns")?
        .as_array()?
        .get(index)?
        .get("musicResponsiveListItemFixedColumnRenderer")?
        .get("text")?
        .get("runs")
}

pub fn thumbnail_list(value: Option<&Value>) -> Vec<Thumbnail> {
    let Some(arr) = value.and_then(|v| v.as_array()) else {
        return Vec::new();
    };
    arr.iter()
        .filter_map(|t| {
            let url = t.get("url")?.as_str()?;
            Some(Thumbnail {
                url: url.to_string(),
                width: t.get("width").and_then(|v| v.as_i64()),
                height: t.get("height").and_then(|v| v.as_i64()),
            })
        })
        .collect()
}

pub fn parse_duration(text: Option<&str>) -> Option<i64> {
    let text = text?.trim();
    let parts: Vec<&str> = text.split(':').collect();
    if parts.is_empty() || parts.len() > 3 {
        return None;
    }
    let mut total = 0i64;
    for part in parts {
        if part.is_empty() || !part.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
        total = total * 60 + part.parse::<i64>().ok()?;
    }
    Some(total)
}

/// Parses the digit count out of localized strings like "1,2 Mrd." or "3406万".
pub fn parse_count(text: &str) -> Option<i64> {
    let digits: String = text.chars().filter(|c| c.is_ascii_digit()).collect();
    if digits.is_empty() {
        return None;
    }
    digits.parse().ok()
}

pub fn parse_id_name(run: Option<&Value>) -> Option<IdName> {
    let run = run?;
    let name = run.get("text")?.as_str()?.to_string();
    let id = nav_str(run, &["navigationEndpoint", "browseEndpoint", "browseId"])
        .map(|s| s.to_string());
    Some(IdName { name, id })
}

/// Skips every other run to avoid dot separators (`parseArtistsRuns`).
pub fn parse_artists_runs(runs: Option<&Value>) -> Vec<IdName> {
    let Some(arr) = runs.and_then(|v| v.as_array()) else {
        return Vec::new();
    };
    let mut artists = Vec::new();
    let mut i = 0;
    while i < arr.len() {
        if let Some(item) = parse_id_name(Some(&arr[i])) {
            artists.push(item);
        }
        i += 2;
    }
    artists
}

/// Returns the index of the `•` / `·` dot separator run.
pub fn dot_separator_index(runs: &[Value]) -> usize {
    for (i, run) in runs.iter().enumerate() {
        if run.get("text").and_then(|v| v.as_str()) == Some("•")
            || run.get("text").and_then(|v| v.as_str()) == Some("·")
        {
            return i;
        }
    }
    runs.len()
}

/// Port of `parseViews` from `parsers/songs.dart`.
pub fn parse_views(text: &str) -> Option<String> {
    let has_latin = text.chars().any(|c| c.is_ascii_alphabetic());
    let mut local = text;
    let mut prefixed = false;
    if !has_latin {
        if let Some(pos) = local
            .find(|c: char| c.is_ascii_digit() || !c.is_ascii() && c.is_numeric())
        {
            let head = &local[..pos];
            if !head.is_empty() {
                let last = head.chars().last().unwrap();
                if last.is_whitespace()
                    || matches!(last, '\u{FF1A}' | '\u{200E}'..='\u{200F}' | '\u{202A}'..='\u{202E}')
                {
                    local = &local[pos..];
                    prefixed = true;
                }
            }
        }
    }
    let first = local.chars().next()?;
    if !first.is_ascii_digit() {
        return None;
    }
    if !prefixed && local.is_ascii() && !local.contains(' ') {
        return None;
    }
    let head: Vec<&str> = local.split([' ', '\u{A0}']).collect();
    let take = head.len().min(2);
    Some(head[..take].join("\u{A0}"))
}

/// Result of classifying a single text run (`parseSongRun`).
#[derive(Clone, Debug, PartialEq)]
pub enum SongRun {
    Album(IdName),
    Artist(IdName),
    Views(String),
    Duration(String),
    Year(String),
    Other,
}

pub fn parse_song_run(run: &Value) -> SongRun {
    let Some(text) = run.get("text").and_then(|v| v.as_str()) else {
        return SongRun::Other;
    };
    if run.get("navigationEndpoint").is_some() {
        let name = text.to_string();
        let id = nav_str(run, &["navigationEndpoint", "browseEndpoint", "browseId"])
            .map(|s| s.to_string());
        let item = IdName { name, id };
        let is_album = item
            .id
            .as_deref()
            .map(|id| id.starts_with("MPRE") || id.contains("release_detail"))
            .unwrap_or(false);
        return if is_album {
            SongRun::Album(item)
        } else {
            SongRun::Artist(item)
        };
    }
    let parts: Vec<&str> = text.split(':').collect();
    let is_duration = parts.len() >= 2
        && parts.len() <= 3
        && parts.iter().all(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit()));
    if is_duration {
        return SongRun::Duration(text.to_string());
    }
    if text.len() == 4 && text.bytes().all(|b| b.is_ascii_digit()) {
        return SongRun::Year(text.to_string());
    }
    if let Some(views) = parse_views(text) {
        return SongRun::Views(views);
    }
    if !API_RESULT_TYPES.contains(&text.to_ascii_lowercase().as_str()) {
        return SongRun::Artist(IdName {
            name: text.to_string(),
            id: None,
        });
    }
    SongRun::Other
}

/// Aggregated fields from a list of `runs` (`parseSongRuns`).
#[derive(Clone, Debug, Default, PartialEq)]
pub struct SongRuns {
    pub album: Option<IdName>,
    pub artists: Vec<IdName>,
    pub views: Option<String>,
    pub duration: Option<String>,
    pub duration_seconds: Option<i64>,
    pub year: Option<String>,
}

fn classify_song_runs(runs: &[Value], skip_type_spec: bool) -> SongRuns {
    let real_runs: &[Value] = if skip_type_spec
        && runs.len() > 2
        && runs[0].get("navigationEndpoint").is_none()
        && runs[0].get("text").and_then(|v| v.as_str()).map(|s| !s.chars().all(|c| c.is_ascii_digit())).unwrap_or(false)
        && matches!(parse_song_run(&runs[0]), SongRun::Artist(_))
        && runs.get(1) == Some(&serde_json::json!({"text": "•"}))
        && matches!(
            parse_song_run(&runs[2]),
            SongRun::Artist(_) | SongRun::Duration(_) | SongRun::Views(_) | SongRun::Year(_)
        ) {
        &runs[2..]
    } else {
        runs
    };
    let mut out = SongRuns::default();
    for (i, run) in real_runs.iter().enumerate() {
        if i % 2 != 0 {
            continue;
        }
        match parse_song_run(run) {
            SongRun::Album(a) => out.album = Some(a),
            SongRun::Artist(a) => out.artists.push(a),
            SongRun::Views(v) => out.views = Some(v),
            SongRun::Duration(d) => {
                out.duration_seconds = parse_duration(Some(&d));
                out.duration = Some(d);
            }
            SongRun::Year(y) => out.year = Some(y),
            SongRun::Other => {}
        }
    }
    out
}

pub fn parse_song_runs(runs: Option<&Value>) -> SongRuns {
    let Some(arr) = runs.and_then(|v| v.as_array()) else {
        return SongRuns::default();
    };
    classify_song_runs(arr, false)
}

pub fn parse_song_runs_skip(runs: Option<&Value>) -> SongRuns {
    let Some(arr) = runs.and_then(|v| v.as_array()) else {
        return SongRuns::default();
    };
    classify_song_runs(arr, true)
}

/// Information from a renderer's context menu.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct SongMenu {
    pub in_library: Option<bool>,
    pub pinned_to_listen_again: Option<bool>,
    pub feedback_tokens: HashMap<String, String>,
    pub listen_again_feedback_tokens: HashMap<String, String>,
    pub feedback_token: Option<String>,
}

pub fn parse_song_menu(data: &Value) -> SongMenu {
    let Some(items) = nav(data, &["menu", "menuRenderer", "items"]).and_then(|v| v.as_array())
    else {
        return SongMenu::default();
    };
    let mut out = SongMenu::default();
    for item in items {
        let menu = item
            .get("toggleMenuServiceItemRenderer")
            .or_else(|| item.get("menuServiceItemRenderer"));
        let Some(menu) = menu else { continue };
        let icon = menu
            .get("defaultIcon")
            .or_else(|| menu.get("icon"))
            .and_then(|i| i.get("iconType"))
            .and_then(|v| v.as_str());
        let toggled = menu.get("isToggled").and_then(|v| v.as_bool()).unwrap_or(false);
        let token = |endpoint: &str| -> Option<String> {
            nav(menu, &[endpoint, "feedbackEndpoint", "feedbackToken"])
                .and_then(|v| v.as_str())
                .map(|s| s.to_string())
        };
        match icon {
            Some("KEEP") => {
                out.pinned_to_listen_again = Some(toggled);
                out.listen_again_feedback_tokens.insert("pin".into(), token("defaultServiceEndpoint").unwrap_or_default());
                out.listen_again_feedback_tokens.insert("unpin".into(), token("toggledServiceEndpoint").unwrap_or_default());
            }
            Some("KEEP_OFF") => {
                out.pinned_to_listen_again = Some(true);
                out.listen_again_feedback_tokens.insert("pin".into(), token("toggledServiceEndpoint").unwrap_or_default());
                out.listen_again_feedback_tokens.insert("unpin".into(), token("defaultServiceEndpoint").unwrap_or_default());
            }
            Some("BOOKMARK_BORDER") => {
                out.in_library = Some(toggled);
                out.feedback_tokens.insert("add".into(), token("defaultServiceEndpoint").unwrap_or_default());
                out.feedback_tokens.insert("remove".into(), token("toggledServiceEndpoint").unwrap_or_default());
            }
            Some("BOOKMARK") => {
                out.in_library = Some(true);
                out.feedback_tokens.insert("add".into(), token("toggledServiceEndpoint").unwrap_or_default());
                out.feedback_tokens.insert("remove".into(), token("defaultServiceEndpoint").unwrap_or_default());
            }
            Some("REMOVE_FROM_HISTORY") => {
                out.feedback_token = token("serviceEndpoint");
            }
            _ => {}
        }
    }
    out
}

pub fn parse_like_status(service: &Value) -> Option<String> {
    let status = service
        .get("likeEndpoint")
        .and_then(|e| e.get("status"))
        .and_then(|v| v.as_str())?;
    Some(if status == "INDIFFERENT" {
        "INDIFFERENT"
    } else {
        "LIKE"
    }
    .to_string())
}

pub fn parse_description_runs(runs: Option<&Value>) -> (String, Vec<IdName>) {
    let Some(arr) = runs.and_then(|v| v.as_array()) else {
        return (String::new(), Vec::new());
    };
    let mut text = String::new();
    let mut links = Vec::new();
    for run in arr {
        let Some(t) = run.get("text").and_then(|v| v.as_str()) else {
            continue;
        };
        text.push_str(t);
        if let Some(url) = nav_str(run, &["navigationEndpoint", "urlEndpoint", "url"]) {
            links.push(IdName {
                name: t.to_string(),
                id: Some(url.to_string()),
            });
        }
    }
    (text, links)
}

// ---------------------------------------------------------------------------
// Renderer parsers
// ---------------------------------------------------------------------------

fn item_thumbnails(data: &Value) -> Vec<Thumbnail> {
    thumbnail_list(
        data.get("thumbnails")
            .or_else(|| nav(data, &["thumbnail", "thumbnails"]))
            .or_else(|| nav(data, &["thumbnail", "musicThumbnailRenderer", "thumbnail", "thumbnails"]))
            .or_else(|| {
                nav(
                    data,
                    &[
                        "thumbnailRenderer",
                        "musicThumbnailRenderer",
                        "thumbnail",
                        "thumbnails",
                    ],
                )
            }),
    )
}

fn strip_wrapper(data: &Value) -> &Value {
    if let Some(inner) = data.get("musicTwoRowItemRenderer") {
        return inner;
    }
    data
}

pub fn parse_album(data: &Value) -> YtItem {
    let data = strip_wrapper(data);
    let artists = subtitle_artists(data);
    let mut item = YtItem {
        result_type: Some("album".into()),
        title: first_run_text(data.get("title")),
        subtitle: subtitle_text(data),
        artists,
        browse_id: nav_path_str(data, &[NavKey::Key("title"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("navigationEndpoint"), NavKey::Key("browseEndpoint"), NavKey::Key("browseId")])
            .map(|s| s.to_string()),
        audio_playlist_id: nav(
            data,
            &[
                "thumbnailOverlay",
                "musicItemThumbnailOverlayRenderer",
                "content",
                "musicPlayButtonRenderer",
                "playNavigationEndpoint",
                "watchPlaylistEndpoint",
                "playlistId",
            ],
        )
        .or_else(|| {
            nav(
                data,
                &[
                    "thumbnailOverlay",
                    "musicItemThumbnailOverlayRenderer",
                    "content",
                    "musicPlayButtonRenderer",
                    "playNavigationEndpoint",
                    "watchEndpoint",
                    "playlistId",
                ],
            )
        })
        .map(|s| s.to_string()),
        thumbnails: thumbnail_list(nav(
            data,
            &[
                "thumbnailRenderer",
                "musicThumbnailRenderer",
                "thumbnail",
                "thumbnails",
            ],
        )),
        is_explicit: nav_keys(data, &[NavKey::Key("subtitleBadges"), NavKey::Index(0), NavKey::Key("musicInlineBadgeRenderer"), NavKey::Key("accessibilityData"), NavKey::Key("accessibilityData"), NavKey::Key("label")]).is_some(),
        ..Default::default()
    };
    let subtitle = first_run_text(data.get("subtitle"));
    if let Some(sub) = subtitle {
        if sub.chars().all(|c| c.is_ascii_digit()) {
            item.year = Some(sub);
        } else {
            item.type_name = Some(sub);
            if let Some(year) = nav_path_str(data, &[NavKey::Key("subtitle"), NavKey::Key("runs"), NavKey::Index(2), NavKey::Key("text")]) {
                if year.chars().all(|c| c.is_ascii_digit()) {
                    item.year = Some(year.to_string());
                }
            }
        }
    }
    item
}

pub fn parse_single(data: &Value) -> YtItem {
    let data = strip_wrapper(data);
    let mut item = YtItem {
        result_type: Some("single".into()),
        title: first_run_text(data.get("title")),
        subtitle: subtitle_text(data),
        artists: subtitle_artists(data),
        browse_id: nav_path_str(data, &[NavKey::Key("title"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("navigationEndpoint"), NavKey::Key("browseEndpoint"), NavKey::Key("browseId")])
            .map(|s| s.to_string()),
        thumbnails: thumbnail_list(nav(
            data,
            &[
                "thumbnailRenderer",
                "musicThumbnailRenderer",
                "thumbnail",
                "thumbnails",
            ],
        )),
        ..Default::default()
    };
    if let Some(sub) = first_run_text(data.get("subtitle")) {
        if sub.chars().all(|c| c.is_ascii_digit()) {
            item.year = Some(sub);
        } else {
            item.type_name = Some(sub);
            if let Some(year) = nav_path_str(data, &[NavKey::Key("subtitle"), NavKey::Key("runs"), NavKey::Index(2), NavKey::Key("text")]) {
                if year.chars().all(|c| c.is_ascii_digit()) {
                    item.year = Some(year.to_string());
                }
            }
        }
    }
    item
}

pub fn parse_song(data: &Value) -> YtItem {
    let data = strip_wrapper(data);
    let runs = nav(data, &["subtitle", "runs"]);
    let info = parse_song_runs_skip(runs);
    YtItem {
        result_type: Some("song".into()),
        title: first_run_text(data.get("title")),
        video_id: nav_str(data, &["navigationEndpoint", "watchEndpoint", "videoId"])
            .map(|s| s.to_string()),
        playlist_id: nav_str(data, &["navigationEndpoint", "watchEndpoint", "playlistId"])
            .map(|s| s.to_string()),
        thumbnails: thumbnail_list(nav(
            data,
            &[
                "thumbnailRenderer",
                "musicThumbnailRenderer",
                "thumbnail",
                "thumbnails",
            ],
        )),
        album: info.album,
        artists: info.artists,
        duration: info.duration,
        duration_seconds: info.duration_seconds,
        views: info.views,
        year: info.year,
        ..Default::default()
    }
}

pub fn parse_song_flat(data: &Value, with_playlist_id: bool) -> YtItem {
    let title_col = flex_column(data, 0);
    let video_id = title_col.and_then(|c| {
        nav_path_str(
            c,
            &[NavKey::Key("text"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("navigationEndpoint"), NavKey::Key("watchEndpoint"), NavKey::Key("videoId")],
        )
        .map(|s| s.to_string())
    });
    let info = parse_song_runs_skip(flex_runs(data, 1));
    let album = flex_column(data, 2).filter(|c| {
        nav_path(c, &[NavKey::Key("text"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("navigationEndpoint")]).is_some()
    });
    YtItem {
        result_type: Some("song".into()),
        title: flex_text(data, 0),
        video_id,
        video_type: nav_path_str(data,
            &[
                NavKey::Key("overlay"),
                NavKey::Key("musicItemThumbnailOverlayRenderer"),
                NavKey::Key("content"),
                NavKey::Key("musicPlayButtonRenderer"),
                NavKey::Key("playNavigationEndpoint"),
                NavKey::Key("watchEndpointMusicSupportedConfigs"),
                NavKey::Key("watchEndpointMusicConfig"),
                NavKey::Key("musicVideoType"),
            ],
        )
        .map(|s| s.to_string()),
        thumbnails: thumbnail_list(nav(data,
            &["thumbnail", "musicThumbnailRenderer", "thumbnail", "thumbnails"],
        )),
        is_explicit: nav_keys(data, &[NavKey::Key("badges"), NavKey::Index(0), NavKey::Key("musicInlineBadgeRenderer"), NavKey::Key("accessibilityData"), NavKey::Key("accessibilityData"), NavKey::Key("label")]).is_some(),
        playlist_id: if with_playlist_id {
            nav_str(
                data,
                &[
                    "overlay",
                    "musicItemThumbnailOverlayRenderer",
                    "content",
                    "musicPlayButtonRenderer",
                    "playNavigationEndpoint",
                    "watchPlaylistEndpoint",
                    "playlistId",
                ],
            )
            .map(|s| s.to_string())
        } else {
            None
        },
        album: album.map(|c| IdName {
            name: flex_text(data, 2).unwrap_or_default(),
            id: nav_path_str(
                c,
                &[NavKey::Key("text"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("navigationEndpoint"), NavKey::Key("browseEndpoint"), NavKey::Key("browseId")],
            )
            .map(|s| s.to_string()),
        }),
        artists: info.artists,
        duration: info.duration,
        duration_seconds: info.duration_seconds,
        views: info.views,
        year: info.year,
        ..Default::default()
    }
}

pub fn parse_video(data: &Value) -> YtItem {
    let data = strip_wrapper(data);
    let runs = nav(data, &["subtitle", "runs"]).and_then(|v| v.as_array());
    let mut video_id = nav_str(data, &["navigationEndpoint", "watchEndpoint", "videoId"])
        .map(|s| s.to_string());
    if video_id.is_none() {
        if let Some(items) = nav(data, &["menu", "menuRenderer", "items"]).and_then(|v| v.as_array()) {
            for item in items {
                if let Some(id) = nav_str(
                    item,
                    &[
                        "menuServiceItemRenderer",
                        "serviceEndpoint",
                        "queueAddEndpoint",
                        "queueTarget",
                        "videoId",
                    ],
                ) {
                    video_id = Some(id.to_string());
                    break;
                }
            }
        }
    }
    let split = runs.map(|r| dot_separator_index(r)).unwrap_or(0);
    let artists = runs
        .map(|r| parse_artists_runs(Some(&Value::Array(r[..split].to_vec()))))
        .unwrap_or_default();
    let views = runs
        .and_then(|r| r.last())
        .and_then(|r| r.get("text"))
        .and_then(|v| v.as_str())
        .and_then(|s| s.split(' ').next())
        .map(|s| s.to_string());
    YtItem {
        result_type: Some("video".into()),
        title: first_run_text(data.get("title")),
        video_id,
        artists,
        playlist_id: nav_str(data, &["navigationEndpoint", "watchEndpoint", "playlistId"])
            .map(|s| s.to_string()),
        thumbnails: thumbnail_list(nav(
            data,
            &[
                "thumbnailRenderer",
                "musicThumbnailRenderer",
                "thumbnail",
                "thumbnails",
            ],
        )),
        views,
        ..Default::default()
    }
}

pub fn parse_playlist(data: &Value) -> YtItem {
    let data = strip_wrapper(data);
    let browse_id = nav_path_str(data, &[NavKey::Key("title"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("navigationEndpoint"), NavKey::Key("browseEndpoint"), NavKey::Key("browseId")]);
    let playlist_id = browse_id.and_then(|b| b.strip_prefix("VL")).map(|s| s.to_string());
    let mut description = None;
    let mut author = Vec::new();
    let mut count = None;
    if let Some(runs) = nav(data, &["subtitle", "runs"]).and_then(|v| v.as_array()) {
        description = Some(
            runs.iter()
                .filter_map(|r| r.get("text").and_then(|v| v.as_str()))
                .collect::<String>(),
        );
        if runs.len() == 3 {
            if let Some(second) = nav_path_str(data, &[NavKey::Key("subtitle"), NavKey::Key("runs"), NavKey::Index(2), NavKey::Key("text")]) {
                if let Some(n) = parse_count(second) {
                    if second.contains(' ') {
                        count = Some(n);
                        author = parse_artists_runs(Some(&Value::Array(runs[..1].to_vec())));
                    }
                }
            }
        }
    }
    YtItem {
        result_type: Some("playlist".into()),
        title: first_run_text(data.get("title")),
        playlist_id,
        browse_id: browse_id.map(|s| s.to_string()),
        thumbnails: thumbnail_list(nav(
            data,
            &[
                "thumbnailRenderer",
                "musicThumbnailRenderer",
                "thumbnail",
                "thumbnails",
            ],
        )),
        description,
        author,
        item_count: count,
        ..Default::default()
    }
}

pub fn parse_related_artist(data: &Value) -> YtItem {
    let data = strip_wrapper(data);
    let subscribers = first_run_text(data.get("subtitle"))
        .and_then(|s| s.split(' ').next().map(|p| p.to_string()));
    YtItem {
        result_type: Some("artist".into()),
        title: first_run_text(data.get("title")),
        browse_id: nav_path_str(data, &[NavKey::Key("title"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("navigationEndpoint"), NavKey::Key("browseEndpoint"), NavKey::Key("browseId")])
            .map(|s| s.to_string()),
        subscribers,
        thumbnails: thumbnail_list(nav(
            data,
            &[
                "thumbnailRenderer",
                "musicThumbnailRenderer",
                "thumbnail",
                "thumbnails",
            ],
        )),
        ..Default::default()
    }
}

pub fn parse_watch_playlist_item(data: &Value) -> YtItem {
    let data = strip_wrapper(data);
    let info = data
        .get("longBylineText")
        .and_then(|b| b.get("runs"))
        .and_then(|runs| runs.as_array())
        .map(|runs| classify_song_runs(runs, false));
    let menu = parse_song_menu(data);
    YtItem {
        result_type: Some("song".into()),
        video_id: data.get("videoId").and_then(|v| v.as_str()).map(|s| s.to_string()),
        title: first_run_text(data.get("title")),
        length: nav_path(data, &[NavKey::Key("lengthText"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("text")]).and_then(|s| s.as_str()).map(|s| s.to_string()),
        duration_seconds: nav_path_str(data, &[NavKey::Key("lengthText"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("text")])
            .and_then(|s| parse_duration(Some(s))),
        thumbnails: item_thumbnails(data),
        like_status: None,
        video_type: nav_str(
            data,
            &[
                "navigationEndpoint",
                "watchEndpointMusicSupportedConfigs",
                "watchEndpointMusicConfig",
                "musicVideoType",
            ],
        )
        .map(|s| s.to_string()),
        album: info.as_ref().and_then(|i| i.album.clone()),
        artists: info.map(|i| i.artists).unwrap_or_default(),
        in_library: menu.in_library,
        feedback_tokens: menu.feedback_tokens,
        ..Default::default()
    }
}

/// Null-safe `parseWatchPlaylist` / `parseWatchTrack`: malformed entries are
/// skipped rather than throwing on forced unwraps.
pub fn parse_watch_playlist(contents: Option<&Value>) -> Vec<YtItem> {
    let Some(arr) = contents.and_then(|v| v.as_array()) else {
        return Vec::new();
    };
    let mut tracks = Vec::new();
    for raw in arr {
        let primary = raw
            .get("playlistPanelVideoWrapperRenderer")
            .and_then(|w| w.get("primaryRenderer"))
            .unwrap_or(raw);
        let Some(data) = primary.get("playlistPanelVideoRenderer") else {
            continue;
        };
        if data.get("unplayableText").is_some() || data.get("videoId").is_none() {
            continue;
        }
        tracks.push(parse_watch_track(data));
    }
    tracks
}

pub fn parse_watch_track(data: &Value) -> YtItem {
    let mut item = parse_watch_playlist_item(data);
    let mut like_status = None;
    if let Some(items) = nav(data, &["menu", "menuRenderer", "items"]).and_then(|v| v.as_array()) {
        for menu_item in items {
            if let Some(service) = nav(menu_item, &["toggleMenuServiceItemRenderer", "defaultServiceEndpoint"]) {
                if let Some(status) = parse_like_status(service) {
                    like_status = Some(status);
                }
            }
        }
    }
    item.like_status = like_status;
    item
}

pub fn parse_episode(data: &Value) -> YtItem {
    let data = strip_wrapper(data);
    let menu = parse_song_menu(data);
    YtItem {
        result_type: Some("episode".into()),
        title: first_run_text(data.get("title")),
        video_id: nav_str(data, &["navigationEndpoint", "watchEndpoint", "videoId"])
            .map(|s| s.to_string()),
        thumbnails: item_thumbnails(data),
        in_library: menu.in_library,
        feedback_tokens: menu.feedback_tokens,
        ..Default::default()
    }
}

pub fn parse_podcast(data: &Value) -> YtItem {
    let data = strip_wrapper(data);
    YtItem {
        result_type: Some("podcast".into()),
        title: first_run_text(data.get("title")),
        browse_id: nav_path_str(data, &[NavKey::Key("title"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("navigationEndpoint"), NavKey::Key("browseEndpoint"), NavKey::Key("browseId")])
            .map(|s| s.to_string()),
        thumbnails: item_thumbnails(data),
        description: runs_text(data.get("description")),
        ..Default::default()
    }
}

pub fn parse_chart_artist(data: &Value) -> YtItem {
    let subs = flex_column(data, 1)
        .and_then(|c| first_run_text(c.get("text")))
        .and_then(|s| s.split(' ').next().map(|p| p.to_string()));
    let mut item = YtItem {
        result_type: Some("artist".into()),
        title: flex_text(data, 0),
        browse_id: nav_str(data, &["navigationEndpoint", "browseEndpoint", "browseId"])
            .map(|s| s.to_string()),
        subscribers: subs,
        thumbnails: thumbnail_list(nav(
            data,
            &["thumbnail", "musicThumbnailRenderer", "thumbnail", "thumbnails"],
        )),
        ..Default::default()
    };
    apply_ranking(&mut item, data);
    item
}

pub fn apply_ranking(item: &mut YtItem, data: &Value) {
    let col = nav(data, &["customIndexColumn", "musicCustomIndexColumnRenderer"]);
    if let Some(col) = col {
        item.rank = first_run_text(col.get("text"));
        let trend = nav_str(col, &["icon", "iconType"]);
        item.trend = match trend {
            Some("ARROW_DROP_UP") => Some("up".into()),
            Some("ARROW_DROP_DOWN") => Some("down".into()),
            Some("ARROW_CHART_NEUTRAL") => Some("neutral".into()),
            _ => None,
        };
    }
}

/// Parses a `musicTwoRowItemRenderer` into the right typed item by page type.
pub fn parse_two_row(data: &Value) -> Option<YtItem> {
    let data = data.get("musicTwoRowItemRenderer").unwrap_or(data);
    let page_type = nav_path_str(
        data,
        &[NavKey::Key("title"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("navigationEndpoint"), NavKey::Key("browseEndpoint"), NavKey::Key("browseEndpointContextSupportedConfigs"), NavKey::Key("browseEndpointContextMusicConfig"), NavKey::Key("pageType")],
    );
    let mut item = match page_type {
        Some("MUSIC_PAGE_TYPE_ALBUM" | "MUSIC_PAGE_TYPE_AUDIOBOOK") => parse_album(data),
        Some("MUSIC_PAGE_TYPE_ARTIST" | "MUSIC_PAGE_TYPE_USER_CHANNEL") => parse_related_artist(data),
        Some("MUSIC_PAGE_TYPE_PLAYLIST") => parse_playlist(data),
        Some("MUSIC_PAGE_TYPE_PODCAST_SHOW_DETAIL_PAGE") => parse_podcast(data),
        _ => {
            if nav(
                data,
                &[
                    "navigationEndpoint",
                    "watchPlaylistEndpoint",
                    "playlistId",
                ],
            )
            .is_some()
                || nav(
                    data,
                    &["navigationEndpoint", "watchEndpoint", "playlistId"],
                )
                .is_some()
            {
                parse_watch_playlist_item_from_two_row(data)
            } else {
                parse_song(data)
            }
        }
    };
    item.continuation = continuation_token(data);
    Some(item)
}

fn parse_watch_playlist_item_from_two_row(data: &Value) -> YtItem {
    let runs = nav(data, &["subtitle", "runs"]);
    let info = parse_song_runs_skip(runs);
    YtItem {
        result_type: Some("playlist".into()),
        title: first_run_text(data.get("title")),
        playlist_id: nav_str(
            data,
            &["navigationEndpoint", "watchPlaylistEndpoint", "playlistId"],
        )
        .or_else(|| {
            nav_str(
                data,
                &["navigationEndpoint", "watchEndpoint", "playlistId"],
            )
        })
        .map(|s| s.to_string()),
        video_id: nav_str(data, &["navigationEndpoint", "watchEndpoint", "videoId"])
            .map(|s| s.to_string()),
        thumbnails: thumbnail_list(nav(
            data,
            &[
                "thumbnailRenderer",
                "musicThumbnailRenderer",
                "thumbnail",
                "thumbnails",
            ],
        )),
        artists: info.artists,
        album: info.album,
        ..Default::default()
    }
}

/// `parseMixedContent` from `parsers/browsing.dart`.
pub fn parse_mixed_content(rows: Option<&Value>) -> Vec<YtSection> {
    let Some(rows) = rows.and_then(|v| v.as_array()) else {
        return Vec::new();
    };
    let mut sections = Vec::new();
    for row in rows {
        if let Some(desc) = row.get("musicDescriptionShelfRenderer") {
            sections.push(YtSection {
                title: first_run_text(desc.get("header")),
                items: Vec::new(),
                continuation: None,
                browse_id: None,
                params: None,
            });
            continue;
        }
        let Some(results) = row.as_object().and_then(|o| o.values().next()) else {
            continue;
        };
        let Some(contents) = results.get("contents").and_then(|v| v.as_array()) else {
            continue;
        };
        let title = first_run_text(
            nav(results, &["header", "musicCarouselShelfBasicHeaderRenderer", "title"])
                .or_else(|| {
                    nav(
                        results,
                        &["header", "musicCarouselShelfBasicHeaderRenderer", "strapline"],
                    )
                }),
        );
        let mut items = Vec::new();
        for result in contents {
            if let Some(two_row) = result.get("musicTwoRowItemRenderer") {
                if let Some(item) = parse_two_row(two_row) {
                    items.push(item);
                }
            } else if let Some(mrlir) = result.get("musicResponsiveListItemRenderer") {
                items.push(parse_song_flat(mrlir, false));
            } else if let Some(mmrir) = result.get("musicMultiRowListItemRenderer") {
                items.push(parse_episode(mmrir));
            }
        }
        sections.push(YtSection {
            title,
            items,
            continuation: continuation_token(results)
                .or_else(|| continuation_token(row)),
            browse_id: nav_path_str(
                results,
                &[NavKey::Key("header"), NavKey::Key("musicCarouselShelfBasicHeaderRenderer"), NavKey::Key("title"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("navigationEndpoint"), NavKey::Key("browseEndpoint"), NavKey::Key("browseId")],
            )
            .map(|s| s.to_string()),
            params: None,
        });
    }
    sections
}

// ---------------------------------------------------------------------------
// Search results, search params, suggestions
// ---------------------------------------------------------------------------

const ALL_RESULT_TYPES: &[&str] = &[
    "album", "artist", "playlist", "song", "video", "station", "profile",
    "podcast", "episode",
];
const API_RESULT_TYPES: &[&str] = &[
    "single", "ep", "album", "artist", "playlist", "song", "video", "station",
    "profile", "podcast", "episode",
];

fn search_result_type(local: Option<&str>) -> Option<String> {
    let lower = local?.to_lowercase();
    if !API_RESULT_TYPES.contains(&lower.as_str()) {
        return Some("album".into());
    }
    ALL_RESULT_TYPES
        .iter()
        .position(|t| *t == lower)
        .map(|i| ALL_RESULT_TYPES[i].to_string())
}

fn parse_menu_playlists(data: &Value, item: &mut YtItem) {
    let Some(menu) = nav(data, &["menu", "menuRenderer", "items"]).and_then(|v| v.as_array())
    else {
        return;
    };
    for entry in menu {
        let Some(mni) = entry.get("menuNavigationItemRenderer") else {
            continue;
        };
        let icon = nav_str(mni, &["icon", "iconType"]);
        let id = nav_str(
            mni,
            &[
                "navigationEndpoint",
                "watchPlaylistEndpoint",
                "playlistId",
            ],
        )
        .or_else(|| {
            nav_str(
                mni,
                &["navigationEndpoint", "watchEndpoint", "playlistId"],
            )
        });
        if let Some(id) = id {
            match icon {
                Some("MUSIC_SHUFFLE") => item.shuffle_id = Some(id.to_string()),
                Some("MIX") => item.radio_id = Some(id.to_string()),
                _ => {}
            }
        }
    }
}

/// `parseSearchResult` from `parsers/search.dart`.
pub fn parse_search_result(data: &Value, hint: Option<&str>, category: Option<&str>) -> Option<YtItem> {
    let default_offset = if hint.is_none() || hint == Some("album") { 2 } else { 0 };
    let video_type = nav_str(
        data,
        &[
            "overlay",
            "musicItemThumbnailOverlayRenderer",
            "content",
            "musicPlayButtonRenderer",
            "playNavigationEndpoint",
            "watchEndpointMusicSupportedConfigs",
            "watchEndpointMusicConfig",
            "musicVideoType",
        ],
    );
    let browse_id = nav_str(data, &["navigationEndpoint", "browseEndpoint", "browseId"]);
    let result_type = hint.map(|s| s.to_string()).unwrap_or_else(|| {
        if let Some(b) = browse_id {
            for (prefix, ty) in [
                ("VM", "playlist"), ("RD", "playlist"), ("VL", "playlist"),
                ("MPLA", "artist"), ("MPRE", "album"), ("MPSP", "podcast"),
                ("MPED", "episode"), ("UC", "artist"),
            ] {
                if b.starts_with(prefix) {
                    return ty.to_string();
                }
            }
            String::new()
        } else {
            match video_type.unwrap_or("") {
                "MUSIC_VIDEO_TYPE_ATV" => "song".into(),
                "MUSIC_VIDEO_TYPE_PODCAST_EPISODE" => "episode".into(),
                _ => "video".into(),
            }
        }
    });
    let mut item = YtItem {
        result_type: Some(result_type.clone()),
        category: category.map(|s| s.to_string()),
        title: flex_text(data, 0),
        thumbnails: thumbnail_list(nav(
            data,
            &["thumbnail", "musicThumbnailRenderer", "thumbnail", "thumbnails"],
        )),
        ..Default::default()
    };
    match result_type.as_str() {
        "artist" => {
            item.title = flex_text(data, 0);
            parse_menu_playlists(data, &mut item);
        }
        "album" => {
            item.type_name = flex_text(data, 1);
            item.playlist_id = nav_str(
                data,
                &[
                    "overlay",
                    "musicItemThumbnailOverlayRenderer",
                    "content",
                    "musicPlayButtonRenderer",
                    "playNavigationEndpoint",
                    "watchPlaylistEndpoint",
                    "playlistId",
                ],
            )
            .or_else(|| {
                nav_str(
                    data,
                    &[
                        "overlay",
                        "musicItemThumbnailOverlayRenderer",
                        "content",
                        "musicPlayButtonRenderer",
                        "playNavigationEndpoint",
                        "watchEndpoint",
                        "playlistId",
                    ],
                )
            })
            .map(|s| s.to_string());
        }
        "playlist" => {
            let flex1 = flex_runs(data, 1).and_then(|v| v.as_array());
            let has_author = flex1.map(|r| r.len() == default_offset + 3).unwrap_or(false);
            let item_info = flex_text(data, 1).unwrap_or_default();
            let info_text = item_info.split(' ').collect::<Vec<_>>();
            if info_text.len() >= 2 && info_text[1] == "songs" {
                item.item_count = parse_count(info_text[0]);
            }
            if has_author {
                item.author = parse_artists_runs(flex_runs(data, 1));
            }
        }
        "station" => {
            item.video_id = nav_str(data, &["navigationEndpoint", "watchEndpoint", "videoId"])
                .map(|s| s.to_string());
            item.playlist_id = nav_str(data, &["navigationEndpoint", "watchEndpoint", "playlistId"])
                .map(|s| s.to_string());
        }
        "profile" => {
            item.title = flex_text(data, 1);
        }
        "song" => {
            let menu = parse_song_menu(data);
            item.in_library = menu.in_library;
            item.feedback_tokens = menu.feedback_tokens;
        }
        "upload" => {
            let runs0 = flex_runs(data, 0);
            if browse_id.is_none() {
                item.video_id = runs0
                    .and_then(|v| v.get(0))
                    .and_then(|r| nav_str(r, &["navigationEndpoint", "watchEndpoint", "videoId"]))
                    .map(|s| s.to_string());
                item.playlist_id = runs0
                    .and_then(|v| v.get(0))
                    .and_then(|r| nav_str(r, &["navigationEndpoint", "watchEndpoint", "playlistId"]))
                    .map(|s| s.to_string());
                let info = parse_song_runs(flex_runs(data, 1));
                item.artists = info.artists;
                item.title = flex_text(data, 0);
                item.result_type = Some("song".into());
            } else {
                item.browse_id = browse_id.map(|s| s.to_string());
                if item.browse_id.as_deref().unwrap_or("").contains("artist") {
                    item.result_type = Some("artist".into());
                } else {
                    item.result_type = Some("album".into());
                }
            }
        }
        _ => {}
    }
    if matches!(result_type.as_str(), "song" | "video" | "episode") {
        item.video_id = nav_str(
            data,
            &[
                "overlay",
                "musicItemThumbnailOverlayRenderer",
                "content",
                "musicPlayButtonRenderer",
                "playNavigationEndpoint",
                "watchEndpoint",
                "videoId",
            ],
        )
        .map(|s| s.to_string())
        .or(item.video_id);
        item.video_type = video_type.map(|s| s.to_string());
    }
    if matches!(result_type.as_str(), "song" | "video" | "album") {
        let mut runs: Vec<Value> = flex_runs(data, 1)
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();
        if let Some(second) = flex_runs(data, 2).and_then(|v| v.as_array()) {
            runs.push(serde_json::json!({"text": ""}));
            runs.extend(second.iter().cloned());
        }
        let info = parse_song_runs_skip(Some(&Value::Array(runs)));
        item.album = info.album;
        item.artists = info.artists;
        item.duration = info.duration;
        item.duration_seconds = info.duration_seconds;
        item.year = info.year;
        item.views = info.views;
    }
    if matches!(
        result_type.as_str(),
        "artist" | "album" | "playlist" | "profile" | "podcast"
    ) {
        item.browse_id = browse_id.map(|s| s.to_string());
    }
    if matches!(result_type.as_str(), "song" | "album") {
        item.is_explicit = nav_path(
            data,
            &[NavKey::Key("badges"), NavKey::Index(0), NavKey::Key("musicInlineBadgeRenderer"), NavKey::Key("accessibilityData"), NavKey::Key("accessibilityData"), NavKey::Key("label")],
        )
        .is_some();
    }
    item.continuation = continuation_token(data);
    Some(item)
}

/// `parseTopResult` from `parsers/search.dart`.
pub fn parse_top_result(data: &Value) -> YtItem {
    let result_type = search_result_type(first_run_text(data.get("subtitle")).as_deref());
    let category = first_run_text(
        nav(data, &["header", "musicCardShelfHeaderBasicRenderer", "title"]),
    )
    .unwrap_or_else(|| "Top result".into());
    let mut item = YtItem {
        result_type: result_type.clone(),
        category: Some(category),
        title: first_run_text(data.get("title")),
        thumbnails: thumbnail_list(nav(
            data,
            &["thumbnail", "musicThumbnailRenderer", "thumbnail", "thumbnails"],
        )),
        ..Default::default()
    };
    match result_type.as_deref() {
        Some("artist") => {
            item.subscribers = nav_path_str(data, &[NavKey::Key("subtitle"), NavKey::Key("runs"), NavKey::Index(2), NavKey::Key("text")])
                .and_then(|s| s.split(' ').next())
                .map(|s| s.to_string());
            let info = parse_song_runs(nav(data, &["title", "runs"]));
            item.artists = info.artists;
        }
        Some("song" | "video" | "album") => {
            item.browse_id = nav_path_str(
                data,
                &[NavKey::Key("title"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("navigationEndpoint"), NavKey::Key("browseEndpoint"), NavKey::Key("browseId")],
            )
            .map(|s| s.to_string());
            item.video_id = nav_str(data, &["onTap", "watchEndpoint", "videoId"])
                .map(|s| s.to_string());
            item.video_type = nav_str(
                data,
                &[
                    "onTap",
                    "watchEndpointMusicSupportedConfigs",
                    "watchEndpointMusicConfig",
                    "musicVideoType",
                ],
            )
            .map(|s| s.to_string());
            let runs = nav(data, &["subtitle", "runs"]).and_then(|v| v.as_array());
            let info = if runs.map(|r| r.len()).unwrap_or(0) >= 2 {
                parse_song_runs_skip(Some(&Value::Array(runs.unwrap()[2..].to_vec())))
            } else {
                parse_song_runs(runs.map(|r| Value::Array(r.to_vec())).as_ref())
            };
            item.album = info.album;
            item.artists = info.artists;
            item.duration = info.duration;
            item.duration_seconds = info.duration_seconds;
            item.views = info.views;
            item.year = info.year;
        }
        Some("playlist") => {
            item.playlist_id = nav_path_str(
                data,
                &[NavKey::Key("menu"), NavKey::Key("menuRenderer"), NavKey::Key("items"), NavKey::Index(0), NavKey::Key("menuNavigationItemRenderer"), NavKey::Key("navigationEndpoint"), NavKey::Key("watchPlaylistEndpoint"), NavKey::Key("playlistId")],
            )
            .map(|s| s.to_string());
            item.author = parse_artists_runs(nav(data, &["subtitle", "runs"]));
        }
        _ => {}
    }
    item
}

pub fn parse_search_suggestions(results: &Value) -> Vec<String> {
    let Some(contents) = nav(results, &["contents"]).and_then(|v| v.as_array()) else {
        return Vec::new();
    };
    contents
        .iter()
        .filter_map(|c| {
            let runs = nav(
                c,
                &["searchSuggestionRenderer", "suggestion", "runs"],
            )?
            .as_array()?;
            Some(
                runs.iter()
                    .filter_map(|r| r.get("text").and_then(|t| t.as_str()))
                    .collect::<String>(),
            )
        })
        .collect()
}

/// Exact search params table from `parsers/search.dart:367-436`.
pub fn search_params(
    filter: Option<SearchFilter>,
    scope: Option<&str>,
    ignore_spelling: bool,
) -> Option<String> {
    const FILTERED_PARAM1: &str = "EgWKAQ";
    let mut params: Option<String> = None;
    let mut param2: Option<&str> = None;
    let mut param3: Option<&str> = None;

    if filter.is_none() && scope.is_none() && !ignore_spelling {
        return None;
    }
    if scope == Some("uploads") {
        params = Some("agIYAw%3D%3D".into());
    }
    if scope == Some("library") {
        if let Some(f) = filter {
            param2 = filter_param2(f);
            param3 = Some("AWoKEAUQCRADEAoYBA%3D%3D");
        } else {
            params = Some("agIYBA%3D%3D".into());
        }
    }
    if scope.is_none() {
        if let Some(f) = filter {
            match f {
                SearchFilter::Playlists => {
                    params = Some(format!(
                        "Eg-KAQwIABAAGAAgACgB{}",
                        if ignore_spelling {
                            "MABCAggBagoQBBADEAkQBRAK"
                        } else {
                            "MABqChAEEAMQCRAFEAo%3D"
                        }
                    ));
                }
                SearchFilter::FeaturedPlaylists | SearchFilter::CommunityPlaylists => {
                    params = Some(format!("EgeKAQQoA{}{}", if f == SearchFilter::FeaturedPlaylists { "Dg" } else { "EA" }, if ignore_spelling {
                        "BQgIIAWoMEA4QChADEAQQCRAF"
                    } else {
                        "BagwQDhAKEAMQBBAJEAU%3D"
                    }));
                }
                _ => {
                    param2 = filter_param2(f);
                    param3 = Some(if ignore_spelling {
                        "AUICCAFqDBAOEAoQAxAEEAkQBQ%3D%3D"
                    } else {
                        "AWoMEA4QChADEAQQCRAF"
                    });
                }
            }
        } else if ignore_spelling {
            params = Some("EhGKAQ4IARABGAEgASgAOAFAAUICCAE%3D".into());
        }
    }
    params.or_else(|| {
        Some(format!("{FILTERED_PARAM1}{}{}", param2?, param3?))
    })
}

fn filter_param2(filter: SearchFilter) -> Option<&'static str> {
    match filter {
        SearchFilter::Songs => Some("II"),
        SearchFilter::Videos => Some("IQ"),
        SearchFilter::Albums => Some("IY"),
        SearchFilter::Artists => Some("Ig"),
        SearchFilter::Playlists => Some("Io"),
        SearchFilter::Profiles => Some("JY"),
        SearchFilter::Podcasts => Some("JQ"),
        SearchFilter::Episodes => Some("JI"),
        _ => None,
    }
}

/// Normalizes a section's renderer contents into typed items.
pub fn parse_section_contents(contents: Option<&Value>) -> Vec<YtItem> {
    let Some(arr) = contents.and_then(|v| v.as_array()) else {
        return Vec::new();
    };
    let mut items = Vec::new();
    for raw in arr {
        if let Some(mrlir) = raw.get("musicResponsiveListItemRenderer") {
            items.push(parse_song_flat(mrlir, false));
        } else if let Some(item) = parse_two_row(raw) {
            items.push(item);
        } else if let Some(mmrir) = raw.get("musicMultiRowListItemRenderer") {
            items.push(parse_episode(mmrir));
        }
    }
    items
}

/// Extracts the first continuation token from a renderer.
pub fn continuation_token(data: &Value) -> Option<String> {
    const TOKENS: &[&[&str]] = &[
        &["continuationCommand", "token"],
        &[
            "continuationEndpoint",
            "continuationCommand",
            "token",
        ],
    ];
    for path in TOKENS {
        if let Some(t) = nav_str(data, path) {
            return Some(t.to_string());
        }
    }
    None
}

/// Builds the `continuation` request body for a token.
pub fn continuation_body(token: &str) -> Value {
    serde_json::json!({ "continuation": token })
}

fn shelf_continuation_token(renderer: &Value) -> Option<String> {
    continuation_token(renderer)
        .or_else(|| {
            p_str(
                renderer,
                &[
                    NavKey::Key("continuations"),
                    NavKey::Index(0),
                    NavKey::Key("nextContinuationData"),
                    NavKey::Key("continuation"),
                ],
            )
            .map(str::to_string)
        })
        .or_else(|| {
            p_str(
                renderer,
                &[
                    NavKey::Key("continuations"),
                    NavKey::Index(0),
                    NavKey::Key("nextContinuationData"),
                    NavKey::Key("token"),
                ],
            )
            .map(str::to_string)
        })
        .or_else(|| {
            p_str(
                renderer,
                &[
                    NavKey::Key("continuations"),
                    NavKey::Index(0),
                    NavKey::Key("continuationCommand"),
                    NavKey::Key("token"),
                ],
            )
            .map(str::to_string)
        })
        .or_else(|| continuation_token_2025(renderer.get("contents")?.as_array()?))
}

// ---------------------------------------------------------------------------
// Endpoint layer: full `ytmusicapi_dart` mixin coverage.
//
// Every method posts through `InnerTube::post_catalog`, so auth mode (visitor,
// browser cookie, OAuth, MAC), context, and API key stay in one place.
// `ponytail:` continuations are bounded at 20 pages to avoid an endless loop
// on a malformed token; upgrade path: no known case needs more.
// ---------------------------------------------------------------------------

const MAX_CONTINUATIONS: usize = 20;

/// A parsed playlist or album detail page.
#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
pub struct YtCatalogPage {
    /// Straight JSON map matching `ytmusicapi_dart`'s return shape.
    /// The FRB layer hands this to Dart as an encoded JSON string.
    pub data: Value,
}

impl YtCatalogPage {
    pub fn to_json_string(&self) -> Result<String, String> {
        serde_json::to_string(&self.data).map_err(|e| e.to_string())
    }
}

fn to_value<T: Serialize>(v: T) -> Value {
    serde_json::to_value(v).unwrap_or(Value::Null)
}

fn p<'a>(root: &'a Value, keys: &[NavKey]) -> Option<&'a Value> {
    nav_path(root, keys)
}

fn p_str<'a>(root: &'a Value, keys: &[NavKey]) -> Option<&'a str> {
    nav_path_str(root, keys)
}

fn p_arr<'a>(root: &'a Value, keys: &[NavKey]) -> Option<&'a [Value]> {
    nav_path(root, keys).and_then(|v| v.as_array()).map(|a| a.as_slice())
}

fn p_obj<'a>(root: &'a Value, keys: &[NavKey]) -> Option<&'a serde_json::Map<String, Value>> {
    nav_path(root, keys).and_then(|v| v.as_object())
}

fn first_text(runs: Option<&Value>) -> Option<String> {
    first_run_text(runs)
}

fn all_text(runs: Option<&Value>) -> Option<String> {
    runs_text(runs)
}

fn obj_or_empty<'a>(v: &'a Value) -> &'a serde_json::Map<String, Value> {
    v.as_object().unwrap_or_else(|| {
        // A static empty map keeps the borrow lifetime tied to `v`.
        static EMPTY: std::sync::OnceLock<serde_json::Map<String, Value>> =
            std::sync::OnceLock::new();
        EMPTY.get_or_init(serde_json::Map::new)
    })
}

fn continuation_params(renderer: &Value) -> Option<String> {
    let token = nav_str(renderer, &["continuationCommand", "token"])
        .or_else(|| nav_str(renderer, &["continuationEndpoint", "continuationCommand", "token"]))?;
    let encoded: String = url::form_urlencoded::byte_serialize(token.as_bytes()).collect();
    Some(format!("&ctoken={encoded}&continuation={encoded}"))
}

fn continuation_token_2025(contents: &[Value]) -> Option<String> {
    let last = contents.last()?;
    continuation_token(last).or_else(|| {
        nav(last, &[
            "continuationItemRenderer",
            "continuationEndpoint",
            "commandExecutorCommand",
            "commands",
        ])
        .and_then(|commands| commands.as_array())
        .and_then(|commands| commands.iter().find_map(continuation_token))
    })
}

fn continuation_items(response: &Value) -> Option<&[Value]> {
    nav(response, &[
        "onResponseReceivedActions",
        "0",
        "appendContinuationItemsAction",
        "continuationItems",
    ])?
    .as_array()
    .map(|a| a.as_slice())
}

fn continuation_slice(renderer: &Value) -> Option<&[Value]> {
    nav(renderer, &["contents"])
        .or_else(|| nav(renderer, &["items"]))
        .and_then(|v| v.as_array())
        .map(|a| a.as_slice())
}

fn parse_mrlir_items(contents: &[Value], is_album: bool, is_collaborative: bool) -> Vec<Value> {
    contents
        .iter()
        .filter_map(|r| r.get("musicResponsiveListItemRenderer"))
        .filter_map(|data| parse_playlist_item(data, is_album, is_collaborative))
        .collect()
}

fn parse_two_row_content(
    contents: &[Value],
    key: &str,
    parser: fn(&Value) -> YtItem,
) -> Vec<Value> {
    contents
        .iter()
        .filter_map(|r| r.get(key))
        .map(|data| serde_json::to_value(parser(data)).unwrap_or(Value::Null))
        .collect()
}

fn parse_channel_categories(results: &[Value]) -> Value {
    let mut out = serde_json::Map::new();
    const CATEGORIES: &[(&str, &str, &str, fn(&Value) -> YtItem)] = &[
        ("albums", "albums", "musicTwoRowItemRenderer", parse_album),
        ("singles", "singles & eps", "musicTwoRowItemRenderer", parse_single),
        ("shows", "Audiobooks and shows", "musicTwoRowItemRenderer", parse_album),
        ("videos", "videos", "musicTwoRowItemRenderer", parse_video),
        ("playlists", "playlists", "musicTwoRowItemRenderer", parse_playlist),
        ("related", "fans might also like", "musicTwoRowItemRenderer", parse_related_artist),
        ("episodes", "latest episodes", "musicMultiRowListItemRenderer", parse_episode),
        ("podcasts", "podcasts", "musicTwoRowItemRenderer", parse_podcast),
    ];
    for (key, local, renderer_key, parser) in CATEGORIES {
        let Some(carousel) = results.iter().find_map(|r| {
            let c = r.get("musicCarouselShelfRenderer")?;
            let title = first_text(nav_path(c, &[NavKey::Key("header"), NavKey::Key("musicCarouselShelfBasicHeaderRenderer"), NavKey::Key("title")]))?;
            if title.to_lowercase() == *local {
                Some(c)
            } else {
                None
            }
        }) else {
            continue;
        };
        let title = nav_path(
            carousel,
            &[NavKey::Key("header"), NavKey::Key("musicCarouselShelfBasicHeaderRenderer"), NavKey::Key("title")],
        );
        let mut category = serde_json::Map::new();
        if let Some(browse_id) = nav_path_str(title.unwrap_or(&Value::Null), &[NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("navigationEndpoint"), NavKey::Key("browseEndpoint"), NavKey::Key("browseId")],
        ) {
            category.insert("browseId".into(), serde_json::json!(browse_id));
            if let Some(params) = nav_path_str(title.unwrap_or(&Value::Null), &[NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("navigationEndpoint"), NavKey::Key("browseEndpoint"), NavKey::Key("params")],
            ) {
                category.insert("params".into(), serde_json::json!(params));
            }
        } else {
            category.insert("browseId".into(), Value::Null);
        }
        let contents = carousel
            .get("contents")
            .and_then(|v| v.as_array())
            .map(|a| parse_two_row_content(a, renderer_key, *parser))
            .unwrap_or_default();
        category.insert("results".into(), serde_json::json!(contents));
        out.insert((*key).to_string(), Value::Object(category));
    }
    Value::Object(out)
}

fn parse_playlist_header_meta(header: &Value) -> Value {
    let title = first_run_text(header.get("title")).unwrap_or_default();
    let thumbnails = thumbnail_list(p(header, &[NavKey::Key("thumbnail"), NavKey::Key("musicThumbnailRenderer"), NavKey::Key("thumbnail"), NavKey::Key("thumbnails")]));
    let mut meta = serde_json::Map::new();
    meta.insert("title".into(), serde_json::json!(title));
    meta.insert("thumbnails".into(), serde_json::to_value(thumbnails).unwrap_or_default());
    meta.insert("views".into(), Value::Null);
    meta.insert("duration".into(), Value::Null);
    meta.insert("trackCount".into(), Value::Null);

    if let Some(runs) = p_arr(header, &[NavKey::Key("secondSubtitle"), NavKey::Key("runs")]) {
        let sub = |i: usize| -> Option<&str> {
            runs.get(i).and_then(|r| r.get("text")).and_then(|t| t.as_str())
        };
        let has_views = runs.len() > 3;
        meta.insert(
            "views".into(),
            has_views
                .then(|| sub(0).and_then(|s| s.parse::<i64>().ok()))
                .flatten()
                .map(to_value)
                .unwrap_or(Value::Null),
        );
        let has_duration = runs.len() > 1;
        let offset = (if has_views { 2 } else { 0 }) + (if has_duration { 2 } else { 0 });
        meta.insert(
            "duration".into(),
            if has_duration {
                sub(offset).map(to_value).unwrap_or(Value::Null)
            } else {
                Value::Null
            },
        );
        let count_run = sub(if has_views { 2 } else { 0 });
        let digits: String = count_run
            .unwrap_or("")
            .chars()
            .filter(|c| c.is_ascii_digit())
            .collect();
        meta.insert(
            "trackCount".into(),
            if digits.is_empty() {
                Value::Null
            } else {
                serde_json::json!(digits.parse::<i64>().unwrap_or(0))
            },
        );
    }

    let facepile = p(header, &[NavKey::Key("facepile"), NavKey::Key("avatarStackViewModel")]);
    if let Some(fp) = facepile {
        let command = p(fp, &[NavKey::Key("rendererContext"), NavKey::Key("commandContext"), NavKey::Key("onTap"), NavKey::Key("innertubeCommand")]);
        let tag = command.and_then(|c| p_str(c, &[NavKey::Key("showEngagementPanelEndpoint"), NavKey::Key("identifier"), NavKey::Key("tag")]));
        if tag == Some("PAplaylist_collaborate") {
            let avatars = p_arr(fp, &[NavKey::Key("avatars")]).unwrap_or_default();
            let avatars: Vec<&Value> = avatars
                .iter()
                .filter_map(|a| nav_path(a, &[NavKey::Key("avatarViewModel"), NavKey::Key("image"), NavKey::Key("sources"), NavKey::Index(0)]))
                .collect();
            meta.insert("collaborators".into(), serde_json::json!({
                "text": p_str(fp, &[NavKey::Key("accessibilityContext"), NavKey::Key("label")]),
                "avatars": avatars,
            }));
        } else {
            meta.insert("author".into(), serde_json::json!({
                "name": p_str(fp, &[NavKey::Key("text"), NavKey::Key("content")]),
                "id": command.and_then(|c| p_str(c, &[NavKey::Key("browseEndpoint"), NavKey::Key("browseId")])),
            }));
        }
    }
    Value::Object(meta)
}

fn parse_playlist_header(response: &Value) -> Option<Value> {
    let editable = nav_path(response, &[NavKey::Key("header"), NavKey::Key("musicEditablePlaylistDetailHeaderRenderer")]);
    let owned = editable.is_some();
    let header = if let Some(ed) = editable {
        nav_path(ed, &[NavKey::Key("header"), NavKey::Key("musicDetailHeaderRenderer")])?
    } else {
        nav_path(response, &[NavKey::Key("header"), NavKey::Key("musicDetailHeaderRenderer")])
            .or_else(|| {
                nav_path(response, &[NavKey::Key("contents"), NavKey::Key("twoColumnBrowseResultsRenderer"), NavKey::Key("tabs"), NavKey::Index(0), NavKey::Key("tabRenderer"), NavKey::Key("content"), NavKey::Key("sectionListRenderer"), NavKey::Key("contents"), NavKey::Index(0), NavKey::Key("musicResponsiveHeaderRenderer")],
                )
            })?
    };
    let mut pl = serde_json::Map::new();
    pl.insert("owned".into(), serde_json::json!(owned));
    let privacy = editable
        .and_then(|e| p_str(e, &[NavKey::Key("editHeader"), NavKey::Key("musicPlaylistEditHeaderRenderer"), NavKey::Key("privacy")]))
        .unwrap_or("PUBLIC");
    pl.insert("privacy".into(), serde_json::json!(privacy));
    for (k, v) in parse_playlist_header_meta(header).as_object()? {
        pl.insert(k.clone(), v.clone());
    }
    if pl.get("thumbnails").map(|v| v.is_null()).unwrap_or(true) {
        pl.insert(
            "thumbnails".into(),
            serde_json::to_value(thumbnail_list(p(
                header,
                &[NavKey::Key("thumbnail"), NavKey::Key("croppedSquareThumbnailRenderer"), NavKey::Key("thumbnail"), NavKey::Key("thumbnails")],
            )))
            .unwrap_or_default(),
        );
    }
    pl.insert(
        "description".into(),
        all_text(p(header, &[NavKey::Key("description"), NavKey::Key("musicDescriptionShelfRenderer"), NavKey::Key("description"), NavKey::Key("runs")]))
            .map(to_value)
            .unwrap_or(Value::Null),
    );
    pl.insert("year".into(), nav_path_str(header, &[NavKey::Key("subtitle"), NavKey::Key("runs"), NavKey::Index(2), NavKey::Key("text")]).map(to_value).unwrap_or(Value::Null));
    Some(Value::Object(pl))
}

fn parse_playlist_item(data: &Value, is_album: bool, is_collaborative: bool) -> Option<Value> {
    let mut video_id: Option<String> = None;
    let mut set_video_id: Option<String> = None;
    let mut credits_browse_id: Option<String> = None;
    let mut like: Option<String> = None;

    if let Some(items) = p_arr(data, &[NavKey::Key("menu"), NavKey::Key("menuRenderer"), NavKey::Key("items")]) {
        for item in items {
            if let Some(service) = nav_path(item, &[NavKey::Key("menuServiceItemRenderer"), NavKey::Key("serviceEndpoint")]) {
                if let Some(action) = nav_path(service, &[NavKey::Key("playlistEditEndpoint"), NavKey::Key("actions"), NavKey::Index(0)]) {
                    set_video_id = p_str(action, &[NavKey::Key("setVideoId")]).map(|s| s.to_string());
                    video_id = p_str(action, &[NavKey::Key("removedVideoId")]).map(|s| s.to_string());
                }
            } else if let Some(id) = p_str(item, &[NavKey::Key("menuNavigationItemRenderer"), NavKey::Key("navigationEndpoint"), NavKey::Key("browseEndpoint"), NavKey::Key("browseId")]) {
                if id.starts_with("MPTC") {
                    credits_browse_id = Some(id.to_string());
                }
            }
        }
    }

    let mut song_menu = serde_json::Map::new();
    let menu = parse_song_menu(data);
    song_menu.insert("inLibrary".into(), menu.in_library.map(to_value).unwrap_or(Value::Null));
    song_menu.insert("pinnedToListenAgain".into(), menu.pinned_to_listen_again.map(to_value).unwrap_or(Value::Null));
    for (k, v) in &menu.feedback_tokens {
        song_menu.insert(format!("{k}Token"), serde_json::json!(v));
    }
    if let Some(token) = menu.feedback_token {
        song_menu.insert("feedbackToken".into(), serde_json::json!(token));
    }

    let play_button = p_obj(data, &[NavKey::Key("overlay"), NavKey::Key("musicItemThumbnailOverlayRenderer"), NavKey::Key("content"), NavKey::Key("musicPlayButtonRenderer")]);
    if play_button.is_some() && data.get("menu").is_some() {
        like = nav_path_str(data, &[NavKey::Key("menu"), NavKey::Key("menuRenderer"), NavKey::Key("topLevelButtons"), NavKey::Index(0), NavKey::Key("likeButtonRenderer"), NavKey::Key("likeStatus")])
            .map(|s| s.to_string());
    }
    if let Some(pb) = play_button {
        if pb.contains_key("playNavigationEndpoint") {
            video_id = p_str(
                data,
                &[
                    NavKey::Key("overlay"), NavKey::Key("musicItemThumbnailOverlayRenderer"), NavKey::Key("content"),
                    NavKey::Key("musicPlayButtonRenderer"), NavKey::Key("playNavigationEndpoint"),
                    NavKey::Key("watchEndpoint"), NavKey::Key("videoId"),
                ],
            )
            .map(|s| s.to_string());
        }
    }

    let is_available = p_str(data, &[NavKey::Key("musicItemRendererDisplayPolicy")])
        != Some("MUSIC_ITEM_RENDERER_DISPLAY_POLICY_GREY_OUT");
    let use_preset = !is_available || is_album;
    let mut title_index: Option<usize> = if use_preset { Some(0) } else { None };
    let mut artist_index: Option<usize> = if use_preset { Some(1) } else { None };
    let mut duration_index: Option<usize> = None;
    let mut album_index: Option<usize> = Some(if is_collaborative { 3 } else if use_preset { 2 } else { 0 });
    if !use_preset && !is_collaborative {
        album_index = None;
    }
    let mut user_channel_indexes: Vec<usize> = Vec::new();
    let mut unrecognized_index: Option<usize> = None;

    let flex = p_arr(data, &[NavKey::Key("flexColumns")])?;
    for (index, col) in flex.iter().enumerate() {
        let col = col.get("musicResponsiveListItemFlexColumnRenderer").unwrap_or(col);
        let endpoint = nav_path(col, &[NavKey::Key("text"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("navigationEndpoint")]);
        match endpoint {
            None => {
                if let Some(run) = nav_path(col, &[NavKey::Key("text"), NavKey::Key("runs"), NavKey::Index(0)]) {
                    match parse_song_run(run) {
                        SongRun::Duration(_) => duration_index = Some(index),
                        SongRun::Artist(_) => {
                            if unrecognized_index.is_none() {
                                unrecognized_index = Some(index);
                            }
                        }
                        _ => {}
                    }
                }
            }
            Some(ep) => {
                if ep.get("watchEndpoint").is_some() {
                    title_index = Some(index);
                } else if let Some(page_type) = p_str(
                    ep,
                    &[NavKey::Key("browseEndpoint"), NavKey::Key("browseEndpointContextSupportedConfigs"), NavKey::Key("browseEndpointContextMusicConfig"), NavKey::Key("pageType")],
                ) {
                    match page_type {
                        "MUSIC_PAGE_TYPE_ARTIST" | "MUSIC_PAGE_TYPE_UNKNOWN" => artist_index = Some(index),
                        "MUSIC_PAGE_TYPE_ALBUM" | "MUSIC_PAGE_TYPE_AUDIOBOOK" => album_index = Some(index),
                        "MUSIC_PAGE_TYPE_USER_CHANNEL" => user_channel_indexes.push(index),
                        "MUSIC_PAGE_TYPE_NON_MUSIC_AUDIO_TRACK_PAGE" => title_index = Some(index),
                        _ => {}
                    }
                }
            }
        }
    }
    artist_index = artist_index.or(unrecognized_index).or(user_channel_indexes.last().copied());
    let title = title_index.and_then(|i| flex_text(data, i));
    if title.as_deref() == Some("Song deleted") {
        return None;
    }
    let artists = artist_index
        .map(|i| parse_artists_runs(flex_runs(data, i)))
        .unwrap_or_default();
    let album = album_index.and_then(|i| {
        let name = flex_text(data, i)?;
        let id = p_str(
            flex_column(data, i)?,
            &[NavKey::Key("text"), NavKey::Key("runs"), NavKey::Key("0"), NavKey::Key("navigationEndpoint"), NavKey::Key("browseEndpoint"), NavKey::Key("browseId")],
        );
        Some(serde_json::json!({"name": name, "id": id}))
    });
    let views = if is_album { flex_text(data, 2) } else { None };
    let mut duration = duration_index.and_then(|i| flex_text(data, i));
    if let Some(fixed) = nav_path(data, &[NavKey::Key("fixedColumns"), NavKey::Index(0), NavKey::Key("musicResponsiveListItemFixedColumnRenderer")]) {
        duration = p_str(fixed, &[NavKey::Key("text"), NavKey::Key("simpleText")])
            .or_else(|| nav_path_str(fixed, &[NavKey::Key("text"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("text")]))
            .map(|s| s.to_string())
            .or(duration);
    }
    let thumbnails = thumbnail_list(p(
        data,
        &[NavKey::Key("thumbnail"), NavKey::Key("musicThumbnailRenderer"), NavKey::Key("thumbnail"), NavKey::Key("thumbnails")],
    ));
    let is_explicit = nav_path(data, &[NavKey::Key("badges"), NavKey::Index(0), NavKey::Key("musicInlineBadgeRenderer"), NavKey::Key("accessibilityData"), NavKey::Key("accessibilityData"), NavKey::Key("label")]).is_some();
    let video_type = p_str(data, &[NavKey::Key("menu"), NavKey::Key("menuRenderer"), NavKey::Key("items"), NavKey::Index(0), NavKey::Key("menuNavigationItemRenderer"), NavKey::Key("navigationEndpoint"), NavKey::Key("watchEndpointMusicSupportedConfigs"), NavKey::Key("watchEndpointMusicConfig"), NavKey::Key("musicVideoType")],
    );

    let mut song = serde_json::Map::new();
    song.insert("videoId".into(), video_id.map(to_value).unwrap_or(Value::Null));
    song.insert("title".into(), title.map(to_value).unwrap_or(Value::Null));
    song.insert("artists".into(), serde_json::to_value(artists).unwrap_or_default());
    song.insert("album".into(), album.unwrap_or(Value::Null));
    song.insert("likeStatus".into(), like.map(to_value).unwrap_or(Value::Null));
    for (k, v) in song_menu {
        song.insert(k, v);
    }
    song.insert("thumbnails".into(), serde_json::to_value(thumbnails).unwrap_or_default());
    song.insert("isAvailable".into(), serde_json::json!(is_available));
    song.insert("isExplicit".into(), serde_json::json!(is_explicit));
    song.insert("videoType".into(), video_type.map(to_value).unwrap_or(Value::Null));
    song.insert("views".into(), views.map(to_value).unwrap_or(Value::Null));
    if let Some(ref d) = duration {
        if !d.is_empty() {
            song.insert("duration".into(), serde_json::json!(d));
            song.insert("duration_seconds".into(), parse_duration(Some(d)).map(to_value).unwrap_or(Value::Null));
        }
    }
    if let Some(sv) = set_video_id {
        song.insert("setVideoId".into(), serde_json::json!(sv));
    }
    if let Some(cb) = credits_browse_id {
        song.insert("creditsBrowseId".into(), serde_json::json!(cb));
    }
    Some(Value::Object(song))
}

fn html_to_txt(html: &str) -> String {
    let mut out = String::with_capacity(html.len());
    let mut skip = false;
    for ch in html.chars() {
        match ch {
            '<' => skip = true,
            '>' => skip = false,
            _ if !skip => out.push(ch),
            _ => {}
        }
    }
    out
}

fn validate_playlist_id(id: &str) -> &str {
    id.strip_prefix("VL").unwrap_or(id)
}

fn validate_write_response(response: &Value) -> Result<(), String> {
    let panel = nav_path(response, &[NavKey::Key("actions"), NavKey::Index(0), NavKey::Key("showEngagementPanelEndpoint")]);
    if let Some(tag) = panel.and_then(|x| p_str(x, &[NavKey::Key("identifier"), NavKey::Key("tag")])) {
        return Err(format!(
            "YouTube Music did not perform this request and asked for interaction with its \"{tag}\" dialog. The account may be temporarily restricted from this action."
        ));
    }
    Ok(())
}

fn write_result(response: Value, success_key: &str) -> Result<Value, String> {
    validate_write_response(&response)?;
    Ok(response
        .get(success_key)
        .cloned()
        .unwrap_or(response))
}

/// The complete catalog endpoint surface, backed by `InnerTube::post_catalog`.
impl InnerTube {
    async fn request(&self, endpoint: &str, body: Value, additional_params: &str) -> Result<Value, String> {
        self.post_catalog(endpoint, body, additional_params).await
    }

    async fn follow_continuations(
        &self,
        endpoint: &str,
        body: &Value,
        initial: &Value,
        continuation_type: &str,
        limit: Option<usize>,
        parse: impl Fn(&[Value]) -> Vec<Value>,
    ) -> Vec<Value> {
        let mut items = Vec::new();
        let mut current = initial.clone();
        for _ in 0..MAX_CONTINUATIONS {
            if limit.is_some_and(|l| items.len() >= l) {
                break;
            }
            let Some(params) = continuation_params(&current) else {
                break;
            };
            let Ok(response) = self.request(endpoint, body.clone(), &params).await else {
                break;
            };
            let Some(cont) = response.get("continuationContents").and_then(|c| c.get(continuation_type)) else {
                break;
            };
            let Some(slice) = continuation_slice(cont) else {
                break;
            };
            let parsed = parse(slice);
            if parsed.is_empty() {
                break;
            }
            items.extend(parsed);
            current = cont.clone();
        }
        items
    }

    async fn follow_continuations_2025(
        &self,
        endpoint: &str,
        body: &Value,
        contents: &[Value],
        limit: Option<usize>,
        parse: impl Fn(&[Value]) -> Vec<Value>,
    ) -> Vec<Value> {
        let mut items = Vec::new();
        let mut current = contents.to_vec();
        for _ in 0..MAX_CONTINUATIONS {
            if limit.is_some_and(|l| items.len() >= l) {
                break;
            }
            let Some(token) = continuation_token_2025(&current) else {
                break;
            };
            let Ok(response) = self
                .request(endpoint, body.clone(), "")
                .await
                .map(|_| Value::Null)
            else {
                break;
            };
            let _ = response;
            // The 2025 continuation uses a body parameter, not query params.
            let Ok(response) = self
                .post_catalog(endpoint, serde_json::json!({"continuation": token}), "")
                .await
            else {
                break;
            };
            let Some(next) = continuation_items(&response) else {
                break;
            };
            let parsed = parse(next);
            if parsed.is_empty() {
                break;
            }
            items.extend(parsed);
            current = next.to_vec();
        }
        items
    }

    // --- Browsing ---------------------------------------------------------

    pub async fn get_home(&self, limit: usize) -> Result<Vec<YtSection>, String> {
        let body = serde_json::json!({"browseId": "FEmusic_home"});
        let response = self.request("browse", body.clone(), "").await?;
        let mut sections = parse_mixed_content(p(&response, &[NavKey::Key("contents"), NavKey::Key("singleColumnBrowseResultsRenderer"), NavKey::Key("tabs"), NavKey::Index(0), NavKey::Key("tabRenderer"), NavKey::Key("content"), NavKey::Key("sectionListRenderer"), NavKey::Key("contents")]));
        if let Some(list) = p(&response, &[NavKey::Key("contents"), NavKey::Key("singleColumnBrowseResultsRenderer"), NavKey::Key("tabs"), NavKey::Index(0), NavKey::Key("tabRenderer"), NavKey::Key("content"), NavKey::Key("sectionListRenderer")]) {
            let extra = self
                .follow_continuations(
                    "browse",
                    &body,
                    list,
                    "sectionListContinuation",
                    Some(limit.saturating_sub(sections.len())),
                    |items| {
                        parse_mixed_content(Some(&Value::Array(items.to_vec())))
                            .into_iter()
                            .map(|s| serde_json::to_value(s).unwrap_or_default())
                            .collect()
                    },
                )
                .await;
            for raw in extra {
                if let Ok(s) = serde_json::from_value::<YtSection>(raw) {
                    sections.push(s);
                }
            }
        }
        Ok(sections)
    }

    pub async fn get_artist(&self, channel_id: &str) -> Result<Value, String> {
        let clean = channel_id.strip_prefix("MPLA").unwrap_or(channel_id);
        let response = self.request("browse", serde_json::json!({"browseId": clean}), "").await?;
        let results = p_arr(&response, &[NavKey::Key("contents"), NavKey::Key("singleColumnBrowseResultsRenderer"), NavKey::Key("tabs"), NavKey::Index(0), NavKey::Key("tabRenderer"), NavKey::Key("content"), NavKey::Key("sectionListRenderer"), NavKey::Key("contents")])
        .unwrap_or_default();
        let header = p(&response, &[NavKey::Key("header"), NavKey::Key("musicImmersiveHeaderRenderer")])
            .or_else(|| p(&response, &[NavKey::Key("header"), NavKey::Key("musicVisualHeaderRenderer")]))
            .unwrap_or(&Value::Null);
        let mut artist = serde_json::Map::new();
        artist.insert("name".into(), first_text(header.get("title")).map(to_value).unwrap_or(Value::Null));
        artist.insert("description".into(), Value::Null);
        artist.insert("descriptionRuns".into(), serde_json::json!([]));
        artist.insert("views".into(), Value::Null);

        if let Some(shelf) = results.iter().find(|r| r.get("musicDescriptionShelfRenderer").is_some()) {
            let shelf = shelf.get("musicDescriptionShelfRenderer").unwrap();
            let (desc, runs) = parse_description_runs(p(shelf, &[NavKey::Key("description"), NavKey::Key("runs")]));
            artist.insert("description".into(), serde_json::json!(desc));
            artist.insert("descriptionRuns".into(), serde_json::to_value(runs).unwrap_or_default());
            artist.insert("views".into(), nav_path_str(shelf, &[NavKey::Key("subheader"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("text")]).map(to_value).unwrap_or(Value::Null));
        }

        let sub = p(&response, &[NavKey::Key("header"), NavKey::Key("subscriptionButton"), NavKey::Key("subscribeButtonRenderer")]).unwrap_or(&Value::Null);
        artist.insert("channelId".into(), p_str(sub, &[NavKey::Key("channelId")]).map(to_value).unwrap_or(Value::Null));
        artist.insert("shuffleId".into(), p_str(header, &[NavKey::Key("playButton"), NavKey::Key("buttonRenderer"), NavKey::Key("navigationEndpoint"), NavKey::Key("watchPlaylistEndpoint"), NavKey::Key("playlistId")]).map(to_value).unwrap_or(Value::Null));
        artist.insert("radioId".into(), p_str(header, &[NavKey::Key("startRadioButton"), NavKey::Key("buttonRenderer"), NavKey::Key("navigationEndpoint"), NavKey::Key("watchPlaylistEndpoint"), NavKey::Key("playlistId")]).map(to_value).unwrap_or(Value::Null));
        artist.insert("subscribers".into(), nav_path_str(sub, &[NavKey::Key("subscriberCountText"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("text")]).map(to_value).unwrap_or(Value::Null));
        artist.insert("monthlyListeners".into(), nav_path_str(header, &[NavKey::Key("monthlyListenerCount"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("text")]).map(|s| s.replace(" monthly audience", "")).map(to_value).unwrap_or(Value::Null));
        artist.insert("subscribed".into(), sub.get("subscribed").cloned().unwrap_or(serde_json::json!(false)));
        artist.insert("thumbnails".into(), serde_json::to_value(thumbnail_list(p(header, &[NavKey::Key("thumbnail"), NavKey::Key("musicThumbnailRenderer"), NavKey::Key("thumbnail"), NavKey::Key("thumbnails")]))).unwrap_or_default());
        artist.insert("songs".into(), serde_json::json!({"browseId": Value::Null}));

        if let Some(shelf) = results.first().and_then(|r| r.get("musicShelfRenderer")) {
            let mut songs = serde_json::Map::new();
            songs.insert("browseId".into(), nav_path_str(shelf, &[NavKey::Key("title"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("navigationEndpoint"), NavKey::Key("browseEndpoint"), NavKey::Key("browseId")]).map(to_value).unwrap_or(Value::Null));
            let tracks = p_arr(shelf, &[NavKey::Key("contents")])
                .map(|c| parse_mrlir_items(c, false, false))
                .unwrap_or_default();
            songs.insert("results".into(), serde_json::json!(tracks));
            artist.insert("songs".into(), Value::Object(songs));
        }
        for (k, v) in parse_channel_categories(results).as_object().unwrap_or(&serde_json::Map::new()) {
            artist.insert(k.clone(), v.clone());
        }
        Ok(Value::Object(artist))
    }

    pub async fn get_artist_albums(
        &self,
        channel_id: &str,
        params: &str,
        limit: Option<usize>,
        order: Option<&str>,
    ) -> Result<Vec<YtItem>, String> {
        let body = serde_json::json!({"browseId": channel_id, "params": params});
        let mut response = self.request("browse", body.clone(), "").await?;
        let results = if let Some(order) = order {
            let options = p_arr(&response, &[NavKey::Key("contents"), NavKey::Key("singleColumnBrowseResultsRenderer"), NavKey::Key("tabs"), NavKey::Index(0), NavKey::Key("tabRenderer"), NavKey::Key("content"), NavKey::Key("sectionListRenderer"), NavKey::Key("contents"), NavKey::Index(0), NavKey::Key("sectionListRenderer"), NavKey::Key("header"), NavKey::Key("musicSideAlignedItemRenderer"), NavKey::Key("endItems"), NavKey::Index(0), NavKey::Key("musicSortFilterButtonRenderer"), NavKey::Key("menu"), NavKey::Key("musicMultiSelectMenuRenderer"), NavKey::Key("options")])
            .unwrap_or_default();
            let found = options.iter().find_map(|option| {
                let title = nav_path_str(option, &[NavKey::Key("musicMultiSelectMenuItemRenderer"), NavKey::Key("title"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("text")])?;
                if title.to_lowercase() != order.to_lowercase() {
                    return None;
                }
                nav_path(option, &[NavKey::Key("musicMultiSelectMenuItemRenderer"), NavKey::Key("selectedCommand"), NavKey::Key("commandExecutorCommand"), NavKey::Key("commands")])
                .and_then(|c| c.as_array())
                .and_then(|c| c.last())
                .and_then(|c| nav_path(c, &[NavKey::Key("browseSectionListReloadEndpoint"), NavKey::Key("continuations"), NavKey::Index(0), NavKey::Key("reloadContinuationData"), NavKey::Key("continuation")]))
                .and_then(|v| v.as_str())
            });
            let Some(token) = found else {
                return Err(format!("Invalid order parameter {order}"));
            };
            let encoded: String = url::form_urlencoded::byte_serialize(token.as_bytes()).collect();
            let additional = format!("&ctoken={encoded}&continuation={encoded}");
            response = self.request("browse", body.clone(), &additional).await?;
            p(&response, &[NavKey::Key("continuationContents"), NavKey::Key("sectionListContinuation"), NavKey::Key("content")]).cloned()
                .unwrap_or(Value::Null)
        } else {
            p(&response, &[NavKey::Key("contents"), NavKey::Key("singleColumnBrowseResultsRenderer"), NavKey::Key("tabs"), NavKey::Index(0), NavKey::Key("tabRenderer"), NavKey::Key("content"), NavKey::Key("sectionListRenderer"), NavKey::Key("contents"), NavKey::Index(0), NavKey::Key("sectionListRenderer"), NavKey::Key("content"), NavKey::Index(0)]).cloned().unwrap_or(Value::Null)
        };
        let contents = p(&results, &[NavKey::Key("gridRenderer"), NavKey::Key("items")])
            .or_else(|| p(&results, &[NavKey::Key("musicCarouselShelfRenderer"), NavKey::Key("contents")]))
            .and_then(|v| v.as_array())
            .map(|a| a.as_slice())
            .unwrap_or(&[]);
        let mut albums = parse_two_row_content(contents, "musicTwoRowItemRenderer", parse_album)
            .into_iter()
            .filter_map(|v| serde_json::from_value::<YtItem>(v).ok())
            .collect::<Vec<_>>();
        if let Some(grid) = p(&results, &[NavKey::Key("gridRenderer")]) {
            let parse = |items: &[Value]| parse_two_row_content(items, "musicTwoRowItemRenderer", parse_album);
            let rest = self
                .follow_continuations(
                    "browse",
                    &body,
                    grid,
                    "gridContinuation",
                    limit.map(|l| l.saturating_sub(albums.len())),
                    parse,
                )
                .await;
            albums.extend(rest.into_iter().filter_map(|v| serde_json::from_value::<YtItem>(v).ok()));
        }
        Ok(albums)
    }

    pub async fn get_user(&self, channel_id: &str) -> Result<Value, String> {
        let response = self.request("browse", serde_json::json!({"browseId": channel_id}), "").await?;
        let results = p_arr(&response, &[NavKey::Key("contents"), NavKey::Key("singleColumnBrowseResultsRenderer"), NavKey::Key("tabs"), NavKey::Index(0), NavKey::Key("tabRenderer"), NavKey::Key("content"), NavKey::Key("sectionListRenderer"), NavKey::Key("contents")])
        .unwrap_or_default();
        let mut user = serde_json::Map::new();
        user.insert("name".into(), first_text(p(&response, &[NavKey::Key("header"), NavKey::Key("musicVisualHeaderRenderer"), NavKey::Key("title")])).map(to_value).unwrap_or(Value::Null));
        for (k, v) in parse_channel_categories(results).as_object().unwrap_or(&serde_json::Map::new()) {
            user.insert(k.clone(), v.clone());
        }
        Ok(Value::Object(user))
    }

    pub async fn get_user_playlists(&self, channel_id: &str, params: &str) -> Result<Vec<YtItem>, String> {
        let response = self.request("browse", serde_json::json!({"browseId": channel_id, "params": params}), "").await?;
        Ok(parse_two_row_content(
            p_arr(&response, &[NavKey::Key("contents"), NavKey::Key("singleColumnBrowseResultsRenderer"), NavKey::Key("tabs"), NavKey::Index(0), NavKey::Key("tabRenderer"), NavKey::Key("content"), NavKey::Key("sectionListRenderer"), NavKey::Key("contents"), NavKey::Index(0), NavKey::Key("gridRenderer"), NavKey::Key("items")])
                .unwrap_or(&[]),
            "musicTwoRowItemRenderer",
            parse_playlist,
        )
        .into_iter()
        .filter_map(|v| serde_json::from_value::<YtItem>(v).ok())
        .collect())
    }

    pub async fn get_user_videos(&self, channel_id: &str, params: &str) -> Result<Vec<YtItem>, String> {
        let response = self.request("browse", serde_json::json!({"browseId": channel_id, "params": params}), "").await?;
        Ok(parse_two_row_content(
            p_arr(&response, &[NavKey::Key("contents"), NavKey::Key("singleColumnBrowseResultsRenderer"), NavKey::Key("tabs"), NavKey::Index(0), NavKey::Key("tabRenderer"), NavKey::Key("content"), NavKey::Key("sectionListRenderer"), NavKey::Key("contents"), NavKey::Index(0), NavKey::Key("gridRenderer"), NavKey::Key("items")])
                .unwrap_or(&[]),
            "musicTwoRowItemRenderer",
            parse_video,
        )
        .into_iter()
        .filter_map(|v| serde_json::from_value::<YtItem>(v).ok())
        .collect())
    }

    pub async fn get_album_browse_id(&self, audio_playlist_id: &str) -> Result<Option<String>, String> {
        let encoded: String = url::form_urlencoded::byte_serialize(audio_playlist_id.as_bytes()).collect();
        let url = format!("{YTM_DOMAIN}/playlist?list={encoded}");
        let text = self
            .http
            .get(&url)
            .header("User-Agent", crate::innertube::YouTubeClient::WEB_REMIX_USER_AGENT)
            .send()
            .await
            .map_err(|e| format!("Network error: {e}"))?
            .text()
            .await
            .map_err(|e| format!("YouTube's answer wasn't readable: {e}"))?;
        let decoded = crate::innertube::decode_escapes(&text);
        Ok(regex::Regex::new(r#""MPRE.+?""#)
            .ok()
            .and_then(|re| re.find(&decoded).map(|m| m.as_str().trim_matches('"').to_string())))
    }

    pub async fn get_album(&self, browse_id: &str) -> Result<Value, String> {
        if !browse_id.starts_with("MPRE") {
            return Err("Invalid album browseId provided, must start with MPRE.".into());
        }
        let response = self.request("browse", serde_json::json!({"browseId": browse_id}), "").await?;
        let header = p(&response, &[NavKey::Key("contents"), NavKey::Key("twoColumnBrowseResultsRenderer"), NavKey::Key("tabs"), NavKey::Index(0), NavKey::Key("tabRenderer"), NavKey::Key("content"), NavKey::Key("sectionListRenderer"), NavKey::Key("contents"), NavKey::Index(0), NavKey::Key("musicResponsiveHeaderRenderer")])
        .unwrap_or(&Value::Null);
        let mut album = serde_json::Map::new();
        album.insert("title".into(), first_text(header.get("title")).map(to_value).unwrap_or(Value::Null));
        album.insert("type".into(), first_text(header.get("subtitle")).map(to_value).unwrap_or(Value::Null));
        album.insert("thumbnails".into(), serde_json::to_value(thumbnail_list(p(header, &[NavKey::Key("thumbnail"), NavKey::Key("musicThumbnailRenderer"), NavKey::Key("thumbnail"), NavKey::Key("thumbnails")]))).unwrap_or_default());
        album.insert("isExplicit".into(), serde_json::json!(nav_path(header, &[NavKey::Key("subtitleBadges"), NavKey::Index(0), NavKey::Key("musicInlineBadgeRenderer"), NavKey::Key("accessibilityData"), NavKey::Key("accessibilityData"), NavKey::Key("label")]).is_some()));
        let (desc, desc_runs) = parse_description_runs(p(header, &[NavKey::Key("description"), NavKey::Key("musicDescriptionShelfRenderer"), NavKey::Key("description"), NavKey::Key("runs")]));
        album.insert("description".into(), serde_json::json!(desc));
        album.insert("descriptionRuns".into(), serde_json::to_value(desc_runs).unwrap_or_default());

        let info = p_arr(header, &[NavKey::Key("subtitle"), NavKey::Key("runs")])
            .map(|runs| {
                let rest: Vec<Value> = runs.iter().skip(2).cloned().collect();
                parse_song_runs(Some(&Value::Array(rest)))
            })
            .unwrap_or_default();
        // Modern headers put the artist in straplineTextOne (ytmusicapi_dart
        // parseAlbumHeader2024); subtitle is only "EP • 2026".
        let artists = album_header_artists(header, &info.artists);
        album.insert("artists".into(), serde_json::to_value(&artists).unwrap_or_default());
        album.insert("year".into(), info.year.map(to_value).unwrap_or(Value::Null));

        let second = p_arr(header, &[NavKey::Key("secondSubtitle"), NavKey::Key("runs")]).unwrap_or_default();
        if second.len() > 1 {
            album.insert("trackCount".into(), second.first().and_then(|r| r.get("text")).and_then(|t| t.as_str()).and_then(|s| s.chars().filter(|c| c.is_ascii_digit()).collect::<String>().parse::<i64>().ok()).map(to_value).unwrap_or(Value::Null));
            album.insert("duration".into(), second.get(2).and_then(|r| r.get("text")).cloned().unwrap_or(Value::Null));
        } else {
            album.insert("duration".into(), second.first().and_then(|r| r.get("text")).cloned().unwrap_or(Value::Null));
        }

        let buttons = p_arr(header, &[NavKey::Key("buttons")]).unwrap_or_default();
        let play = buttons.iter().find(|b| b.get("musicPlayButtonRenderer").is_some());
        let audio_playlist_id = play.and_then(|b| {
            p_str(b, &[NavKey::Key("musicPlayButtonRenderer"), NavKey::Key("playNavigationEndpoint"), NavKey::Key("watchPlaylistEndpoint"), NavKey::Key("playlistId")])
                .or_else(|| p_str(b, &[NavKey::Key("musicPlayButtonRenderer"), NavKey::Key("playNavigationEndpoint"), NavKey::Key("watchEndpoint"), NavKey::Key("playlistId")]))
        });
        album.insert("audioPlaylistId".into(), audio_playlist_id.map(to_value).unwrap_or(Value::Null));
        let toggle = buttons.iter().find(|b| b.get("toggleButtonRenderer").is_some());
        let service = toggle.and_then(|b| p(b, &[NavKey::Key("toggleButtonRenderer"), NavKey::Key("defaultServiceEndpoint")]));
        album.insert("likeStatus".into(), service.and_then(parse_like_status).map(to_value).unwrap_or(serde_json::json!("INDIFFERENT")));

        let tracks = p_arr(&response, &[NavKey::Key("contents"), NavKey::Key("twoColumnBrowseResultsRenderer"), NavKey::Key("secondaryContents"), NavKey::Key("sectionListRenderer"), NavKey::Key("contents"), NavKey::Index(0), NavKey::Key("musicShelfRenderer"), NavKey::Key("contents")])
        .map(|c| parse_mrlir_items(c, true, false))
        .unwrap_or_default();
        let title = album.get("title").cloned().unwrap_or(Value::Null);
        let artists = album.get("artists").cloned().unwrap_or(serde_json::json!([]));
        let tracks: Vec<Value> = tracks
            .into_iter()
            .map(|mut t| {
                if let Some(obj) = t.as_object_mut() {
                    obj.insert("album".into(), title.clone());
                    if obj.get("artists").map(|a| a.as_array().map(|x| x.is_empty()).unwrap_or(true)).unwrap_or(true) {
                        obj.insert("artists".into(), artists.clone());
                    }
                }
                t
            })
            .collect();
        let duration_seconds: i64 = tracks
            .iter()
            .filter_map(|t| t.get("duration_seconds").and_then(|v| v.as_i64()))
            .sum();
        album.insert("tracks".into(), serde_json::json!(tracks));
        album.insert("duration_seconds".into(), serde_json::json!(duration_seconds));

        for section in p_arr(&response, &[NavKey::Key("contents"), NavKey::Key("twoColumnBrowseResultsRenderer"), NavKey::Key("secondaryContents"), NavKey::Key("sectionListRenderer"), NavKey::Key("contents")])
            .unwrap_or(&[])
            .iter()
            .skip(1)
        {
            let Some(carousel) = section.get("musicCarouselShelfRenderer") else { continue };
            let key = match p_str(carousel, &[NavKey::Key("itemSize")]) {
                Some("COLLECTION_STYLE_ITEM_SIZE_SMALL") => "related_recommendations",
                Some("COLLECTION_STYLE_ITEM_SIZE_MEDIUM") => "other_versions",
                _ => continue,
            };
            album.insert(key.into(), serde_json::json!(parse_two_row_content(
                p_arr(carousel, &[NavKey::Key("contents")]).unwrap_or(&[]),
                "musicTwoRowItemRenderer",
                parse_album,
            )));
        }
        Ok(Value::Object(album))
    }

    pub async fn get_song_credits(&self, browse_id: &str) -> Result<Value, String> {
        if !browse_id.starts_with("MPTC") {
            return Err("Invalid song credits browseId provided, must start with MPTC.".into());
        }
        let response = self.request("browse", serde_json::json!({"browseId": browse_id}), "").await?;
        let sections = p_arr(&response, &[NavKey::Key("onResponseReceivedActions"), NavKey::Index(0), NavKey::Key("openPopupAction"), NavKey::Key("popup"), NavKey::Key("dismissableDialogRenderer"), NavKey::Key("sections")])
        .unwrap_or_default();
        let mut credits = serde_json::Map::new();
        let mut other = Vec::new();
        for section in sections {
            let content = section.get("dismissableDialogContentSectionRenderer").unwrap_or(section);
            let local = first_text(content.get("title")).unwrap_or_default();
            let snake = match local.as_str() {
                "Performed by" => Some("performed_by"),
                "Written by" => Some("written_by"),
                "Produced by" => Some("produced_by"),
                "Music metadata provided by" => Some("music_metadata_provided_by"),
                _ => None,
            };
            let runs = p_arr(content, &[NavKey::Key("subtitle"), NavKey::Key("runs")]).unwrap_or_default();
            let data: Vec<&Value> = runs.iter().step_by(2).collect();
            let entry = serde_json::json!({"localized_title": local, "data": data});
            if let Some(key) = snake {
                credits.insert(key.into(), entry);
            } else {
                other.push(entry);
            }
        }
        credits.insert("other_sections".into(), serde_json::json!(other));
        Ok(Value::Object(credits))
    }

    pub async fn get_song(&self, video_id: &str, signature_timestamp: Option<i64>) -> Result<Value, String> {
        let ts = signature_timestamp.unwrap_or_else(|| {
            let days = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap_or_default()
                .as_secs() as i64 / 86400;
            days - 1
        });
        let body = serde_json::json!({
            "playbackContext": {"contentPlaybackContext": {"signatureTimestamp": ts}},
            "videoId": video_id,
        });
        self.request("player", body, "").await
    }

    pub async fn get_song_related(&self, browse_id: &str) -> Result<Vec<YtSection>, String> {
        if browse_id.is_empty() {
            return Err("Invalid browseId provided.".into());
        }
        let response = self.request("browse", serde_json::json!({"browseId": browse_id}), "").await?;
        Ok(parse_mixed_content(p(&response, &[NavKey::Key("contents"), NavKey::Key("singleColumnBrowseResultsRenderer"), NavKey::Key("tabs"), NavKey::Index(0), NavKey::Key("tabRenderer"), NavKey::Key("content"), NavKey::Key("sectionListRenderer"), NavKey::Key("contents")])))
    }

    pub async fn get_lyrics(&self, browse_id: &str, timestamps: bool) -> Result<Option<Value>, String> {
        if browse_id.is_empty() {
            return Err("Invalid browseId provided. This song might not have lyrics.".into());
        }
        let response = self.request("browse", serde_json::json!({"browseId": browse_id}), "").await?;
        if timestamps {
            let data = p(&response, &[NavKey::Key("contents"), NavKey::Key("elementRenderer"), NavKey::Key("newElement"), NavKey::Key("type"), NavKey::Key("componentType"), NavKey::Key("model"), NavKey::Key("timedLyricsModel"), NavKey::Key("lyricsData")]);
            let Some(data) = data else { return Ok(None) };
            let lines = p_arr(data, &[NavKey::Key("timedLyricsData")]).unwrap_or_default();
            return Ok(Some(serde_json::json!({
                "lyrics": lines,
                "source": p_str(data, &[NavKey::Key("sourceMessage")]),
                "hasTimestamps": true,
            })));
        }
        let lyrics = p_str(&response, &[NavKey::Key("contents"), NavKey::Key("sectionListRenderer"), NavKey::Key("contents"), NavKey::Index(0), NavKey::Key("musicDescriptionShelfRenderer"), NavKey::Key("description"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("text")]);
        let Some(lyrics) = lyrics else { return Ok(None) };
        Ok(Some(serde_json::json!({
            "lyrics": lyrics,
            "source": p_str(&response, &[NavKey::Key("contents"), NavKey::Key("sectionListRenderer"), NavKey::Key("contents"), NavKey::Index(0), NavKey::Key("musicDescriptionShelfRenderer"), NavKey::Key("description"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("navigationEndpoint")]),
            "hasTimestamps": false,
        })))
    }

    pub async fn get_base_js_url(&self) -> Result<String, String> {
        let response = self
            .http
            .get(YTM_DOMAIN)
            .header("User-Agent", crate::innertube::YouTubeClient::WEB_REMIX_USER_AGENT)
            .send()
            .await
            .map_err(|e| format!("Network error: {e}"))?
            .text()
            .await
            .map_err(|e| format!("YouTube's answer wasn't readable: {e}"))?;
        let decoded = crate::innertube::decode_escapes(&response);
        regex::Regex::new(r#"jsUrl"\s*:\s*"([^"]+)"#)
            .ok()
            .and_then(|re| re.captures(&decoded))
            .and_then(|c| c.get(1))
            .map(|m| format!("{YTM_DOMAIN}{}", m.as_str()))
            .ok_or_else(|| "Could not identify the URL for base.js player.".into())
    }

    pub async fn get_signature_timestamp(&self, url: Option<&str>) -> Result<i64, String> {
        let url = match url {
            Some(u) => u.to_string(),
            None => self.get_base_js_url().await?,
        };
        let text = self
            .http
            .get(&url)
            .send()
            .await
            .map_err(|e| format!("Network error: {e}"))?
            .text()
            .await
            .map_err(|e| format!("YouTube's answer wasn't readable: {e}"))?;
        let decoded = crate::innertube::decode_escapes(&text);
        regex::Regex::new(r"signatureTimestamp[:=](\d+)")
            .ok()
            .and_then(|re| re.captures(&decoded))
            .and_then(|c| c.get(1))
            .and_then(|m| m.as_str().parse::<i64>().ok())
            .ok_or_else(|| "Unable to identify the signatureTimestamp.".into())
    }

    pub async fn get_taste_profile(&self) -> Result<Value, String> {
        let response = self.request("browse", serde_json::json!({"browseId": "FEmusic_tastebuilder"}), "").await?;
        let mut out = serde_json::Map::new();
        for list in p_arr(&response, &[NavKey::Key("contents"), NavKey::Key("tastebuilderRenderer"), NavKey::Key("contents")]).unwrap_or(&[]) {
            for item in p_arr(list, &[NavKey::Key("tastebuilderItemListRenderer"), NavKey::Key("contents")]).unwrap_or(&[]) {
                let item = item.get("tastebuilderItemRenderer").unwrap_or(item);
                let artist = first_text(item.get("title"))
                    .or_else(|| nav_path_str(item, &[NavKey::Key("title"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("text")]).map(|s| s.to_string()))
                    .unwrap_or_default();
                if artist.is_empty() {
                    continue;
                }
                out.insert(artist, serde_json::json!({
                    "selectionValue": p_str(item, &[NavKey::Key("selectionFormValue")]),
                    "impressionValue": p_str(item, &[NavKey::Key("impressionFormValue")]),
                }));
            }
        }
        Ok(Value::Object(out))
    }

    pub async fn set_taste_profile(&self, artists: &[String]) -> Result<(), String> {
        let profile = self.get_taste_profile().await?;
        let map = profile.as_object().ok_or("No taste profile available")?;
        let mut selected = Vec::new();
        for artist in artists {
            let entry = map.get(artist).ok_or_else(|| format!("The artist {artist} was not present in taste!"))?;
            if let Some(v) = entry.get("selectionValue") {
                selected.push(v.clone());
            }
        }
        self.request("browse", serde_json::json!({
            "browseId": "FEmusic_home",
            "formData": {
                "impressionValues": map.values().filter_map(|v| v.get("impressionValue")).collect::<Vec<_>>(),
                "selectedValues": selected,
            },
        }), "").await?;
        Ok(())
    }

    // --- Search -----------------------------------------------------------

/// Searches YouTube Music, returning only the first page with its
    /// continuation token so the UI can render immediately.
    ///
    /// The full `search()` below follows continuations sequentially to fill
    /// `limit` before returning, which stalls first paint when a filter needs
    /// multiple pages. `YtPage` carries the token so the caller can fetch
    /// subsequent pages one at a time with `search_continuation`.
    pub async fn search_page(
        &self,
        query: &str,
        filter: Option<SearchFilter>,
        scope: Option<&str>,
    ) -> Result<YtPage, String> {
        let mut body = serde_json::json!({"query": query});
        if let Some(params) = search_params(filter, scope, false) {
            body["params"] = serde_json::json!(params);
        }
        let response = self.request("search", body, "").await?;
        if response.get("contents").is_none() {
            return Ok(YtPage::default());
        }
        let contents = if let Some(tabbed) = p(&response, &[NavKey::Key("contents"), NavKey::Key("tabbedSearchResultsRenderer")]) {
            let index = if scope.is_none() || filter.is_none() {
                0
            } else {
                usize::from(scope == Some("uploads")) + 1
            };
            p(tabbed, &[NavKey::Key("tabs"), NavKey::Index(index as i64), NavKey::Key("tabRenderer"), NavKey::Key("content")])
                .cloned()
                .unwrap_or(Value::Null)
        } else {
            response["contents"].clone()
        };
        let sections = p_arr(&contents, &[NavKey::Key("sectionListRenderer"), NavKey::Key("contents")]).unwrap_or_default();
        if sections.len() == 1 && sections[0].get("itemSectionRenderer").is_some() {
            return Ok(YtPage::default());
        }

        let internal_filter = match filter {
            Some(SearchFilter::Playlists | SearchFilter::FeaturedPlaylists | SearchFilter::CommunityPlaylists) => Some(SearchFilter::Playlists),
            _ => filter,
        };
        let mut result_type: Option<String> = match internal_filter {
            Some(SearchFilter::Uploads) => Some("upload".into()),
            Some(f) if scope != Some("uploads") => Some(f.as_str().trim_end_matches('s').to_string()),
            _ => None,
        };

        let mut page = YtPage::default();
        for res in sections {
            if let Some(card) = res.get("musicCardShelfRenderer") {
                page.items.push(parse_top_result(card));
                let mut shelf = p_arr(card, &[NavKey::Key("contents")]).unwrap_or(&[]).to_vec();
                let mut category: Option<String> = None;
                if shelf.first().and_then(|x| x.get("messageRenderer")).is_some() {
                    category = first_text(p(&shelf.remove(0), &[NavKey::Key("messageRenderer"), NavKey::Key("runs")]));
                }
                if !shelf.is_empty() {
                    page.items.extend(parse_search_results(&shelf, None, category.as_deref()));
                }
                continue;
            }
            let (shelf, category) = if let Some(s) = res.get("musicShelfRenderer") {
                (
                    p_arr(s, &[NavKey::Key("contents")]).unwrap_or(&[]),
                    first_text(p(s, &[NavKey::Key("title"), NavKey::Key("runs")])),
                )
            } else if let Some(item_section) = res.get("itemSectionRenderer") {
                let contents = p_arr(item_section, &[NavKey::Key("contents")]).unwrap_or_default();
                if contents.first().and_then(|x| x.get("musicResponsiveListItemRenderer")).is_none() {
                    continue;
                }
                (contents, None)
            } else {
                continue;
            };
            let parsed = parse_search_results(shelf, None, category.as_deref());
            // Search filters (e.g. "videos") must not override the renderer's
            // real musicVideoType: ATV items are audio-video songs with YTM art,
            // while OMV/UGC items are videos with YT frames.
            let parsed: Vec<YtItem> = parsed
                .into_iter()
                .map(|mut item| {
                    if result_type.as_deref() == Some("video")
                        && item.video_type.as_deref() == Some("MUSIC_VIDEO_TYPE_ATV")
                    {
                        item.result_type = Some("song".into());
                    }
                    item
                })
                .collect();
            if !parsed.is_empty() {
                page.items.extend(parsed);
                if let Some(s) = res.get("musicShelfRenderer") {
                    page.continuation = shelf_continuation_token(s);
                }
            }
        }
        Ok(page)
    }

    /// Fetches one continuation page of a search using the token from
    /// `search_page` (or a previous `search_continuation` call).
    pub async fn search_continuation(
        &self,
        token: &str,
        filter: Option<SearchFilter>,
    ) -> Result<YtPage, String> {
        let encoded: String = url::form_urlencoded::byte_serialize(token.as_bytes()).collect();
        let params = format!("&ctoken={encoded}&continuation={encoded}");
        let response = self.request("search", serde_json::json!({"query": ""}), &params).await?;
        let Some(cont) = response
            .get("continuationContents")
            .and_then(|c| c.get("musicShelfContinuation"))
        else {
            return Ok(YtPage::default());
        };
        let result_type = filter
            .filter(|f| !matches!(f, SearchFilter::Playlists | SearchFilter::FeaturedPlaylists | SearchFilter::CommunityPlaylists | SearchFilter::Uploads))
            .map(|f| f.as_str().trim_end_matches('s').to_string());
        let parsed = continuation_slice(cont)
            .map(|slice| parse_search_results(slice, result_type.as_deref(), None))
            .unwrap_or_default()
            .into_iter()
            .map(|mut item| {
                if result_type.as_deref() == Some("video")
                    && item.video_type.as_deref() == Some("MUSIC_VIDEO_TYPE_ATV")
                {
                    item.result_type = Some("song".into());
                }
                item
            })
            .collect();
        Ok(YtPage {
            items: parsed,
            continuation: shelf_continuation_token(cont),
            sections: Vec::new(),
        })
    }

    pub async fn search(
        &self,
        query: &str,
        filter: Option<SearchFilter>,
        scope: Option<&str>,
        limit: usize,
        ignore_spelling: bool,
    ) -> Result<Vec<YtItem>, String> {
        if let Some(scope) = scope {
            if !matches!(scope, "library" | "uploads") {
                return Err("Invalid scope provided. Please use one of the following scopes or leave out the parameter: library, uploads".into());
            }
        }
        if scope == Some("uploads") && filter.is_some() {
            return Err("No filter can be set when searching uploads.".into());
        }
        if scope == Some("library")
            && matches!(filter, Some(SearchFilter::CommunityPlaylists | SearchFilter::FeaturedPlaylists))
        {
            return Err("Community/featured playlists cannot be set when searching library.".into());
        }
        let mut body = serde_json::json!({"query": query});
        if let Some(params) = search_params(filter, scope, ignore_spelling) {
            body["params"] = serde_json::json!(params);
        }
        let response = self.request("search", body.clone(), "").await?;
        if response.get("contents").is_none() {
            return Ok(Vec::new());
        }
        let contents = if let Some(tabbed) = p(&response, &[NavKey::Key("contents"), NavKey::Key("tabbedSearchResultsRenderer")]) {
            let index = if scope.is_none() || filter.is_none() {
                0
            } else {
                usize::from(scope == Some("uploads")) + 1
            };
            p(tabbed, &[NavKey::Key("tabs"), NavKey::Index(index as i64), NavKey::Key("tabRenderer"), NavKey::Key("content")])
                .cloned()
                .unwrap_or(Value::Null)
        } else {
            response["contents"].clone()
        };
        let sections = p_arr(&contents, &[NavKey::Key("sectionListRenderer"), NavKey::Key("contents")]).unwrap_or_default();
        if sections.len() == 1 && sections[0].get("itemSectionRenderer").is_some() {
            return Ok(Vec::new());
        }

        let internal_filter = match filter {
            Some(SearchFilter::Playlists | SearchFilter::FeaturedPlaylists | SearchFilter::CommunityPlaylists) => Some(SearchFilter::Playlists),
            _ => filter,
        };
        let mut result_type: Option<String> = match internal_filter {
            Some(SearchFilter::Uploads) => Some("upload".into()),
            Some(f) if scope != Some("uploads") => Some(f.as_str().trim_end_matches('s').to_string()),
            _ => None,
        };

        let mut results = Vec::new();
        for res in sections {
            if let Some(card) = res.get("musicCardShelfRenderer") {
                let top = parse_top_result(card);
                results.push(top);
                let mut shelf = p_arr(card, &[NavKey::Key("contents")]).unwrap_or(&[]).to_vec();
                let mut category: Option<String> = None;
                if shelf.first().and_then(|x| x.get("messageRenderer")).is_some() {
                    category = first_text(p(&shelf.remove(0), &[NavKey::Key("messageRenderer"), NavKey::Key("runs")]));
                }
                if shelf.is_empty() {
                    continue;
                }
                let items = parse_search_results(&shelf, result_type.as_deref(), category.as_deref());
                results.extend(items);
                continue;
            }
            let (shelf, category) = if let Some(s) = res.get("musicShelfRenderer") {
                (
                    p_arr(s, &[NavKey::Key("contents")]).unwrap_or(&[]),
                    first_text(p(s, &[NavKey::Key("title"), NavKey::Key("runs")])),
                )
            } else if let Some(item_section) = res.get("itemSectionRenderer") {
                let contents = p_arr(item_section, &[NavKey::Key("contents")]).unwrap_or_default();
                if contents.first().and_then(|x| x.get("musicResponsiveListItemRenderer")).is_none() {
                    continue;
                }
                (contents, None)
            } else {
                continue;
            };
            if internal_filter.is_some() && scope != Some("uploads") {
                result_type = internal_filter.map(|f| f.as_str().trim_end_matches('s').to_string());
            }
            results.extend(parse_search_results(shelf, result_type.as_deref(), category.as_deref()));
            if internal_filter.is_some() {
                if let Some(s) = res.get("musicShelfRenderer") {
                    let remaining = limit.saturating_sub(results.len());
                    if remaining > 0 {
                        let parse = |items: &[Value]| parse_search_results(items, result_type.as_deref(), category.as_deref()).into_iter().map(|v| serde_json::to_value(v).unwrap_or_default()).collect();
                        let more = self
                            .follow_continuations(
                                "search",
                                &body,
                                s,
                                "musicShelfContinuation",
                                Some(remaining),
                                parse,
                            )
                            .await;
                        results.extend(more.into_iter().filter_map(|v| serde_json::from_value::<YtItem>(v).ok()));
                    }
                }
            }
        }
        results.truncate(limit);
        Ok(results)
    }

    pub async fn get_search_suggestions(&self, query: &str) -> Result<Vec<String>, String> {
        let response = self.request("music/get_search_suggestions", serde_json::json!({"input": query}), "").await?;
        Ok(parse_search_suggestions(&response))
    }

    pub async fn remove_search_suggestions(
        &self,
        feedback_tokens: &[String],
    ) -> Result<bool, String> {
        if feedback_tokens.is_empty() {
            return Ok(false);
        }
        let response = self.request("feedback", serde_json::json!({"feedbackTokens": feedback_tokens}), "").await?;
        Ok(p(&response, &[NavKey::Key("feedbackResponses"), NavKey::Index(0), NavKey::Key("isProcessed")]) == Some(&serde_json::json!(true)))
    }

    // --- Explore / Charts -------------------------------------------------

    pub async fn get_explore(&self) -> Result<Value, String> {
        let response = self.request("browse", serde_json::json!({"browseId": "FEmusic_explore"}), "").await?;
        let sections = p_arr(&response, &[NavKey::Key("contents"), NavKey::Key("singleColumnBrowseResultsRenderer"), NavKey::Key("tabs"), NavKey::Index(0), NavKey::Key("tabRenderer"), NavKey::Key("content"), NavKey::Key("sectionListRenderer"), NavKey::Key("contents")])
        .unwrap_or_default();
        let mut explore = serde_json::Map::new();
        for section in sections {
            let Some(browse_id) = p_str(section, &[NavKey::Key("musicCarouselShelfRenderer"), NavKey::Key("header"), NavKey::Key("musicCarouselShelfBasicHeaderRenderer"), NavKey::Key("title"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("navigationEndpoint"), NavKey::Key("browseEndpoint"), NavKey::Key("browseId")],
            ) else { continue };
            let contents = p_arr(section, &[NavKey::Key("musicCarouselShelfRenderer"), NavKey::Key("contents")]).unwrap_or_default();
            match browse_id {
                "FEmusic_new_releases_albums" => {
                    explore.insert("new_releases".into(), serde_json::json!(parse_two_row_content(contents, "musicTwoRowItemRenderer", parse_album)));
                }
                "FEmusic_moods_and_genres" => {
                    let genres: Vec<Value> = contents
                        .iter()
                        .filter_map(|g| {
                            Some(serde_json::json!({
                                "title": nav_path_str(g, &[NavKey::Key("musicNavigationButtonRenderer"), NavKey::Key("buttonText"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("text")]),
                                "params": p_str(g, &[NavKey::Key("musicNavigationButtonRenderer"), NavKey::Key("clickCommand"), NavKey::Key("browseEndpoint"), NavKey::Key("params")]),
                            }))
                        })
                        .collect();
                    explore.insert("moods_and_genres".into(), serde_json::json!(genres));
                }
                "FEmusic_new_releases_videos" => {
                    explore.insert("new_videos".into(), serde_json::json!(parse_two_row_content(contents, "musicTwoRowItemRenderer", parse_video)));
                }
                id if id.starts_with("VLPL") => {
                    let items: Vec<Value> = contents
                        .iter()
                        .filter_map(|c| c.get("musicResponsiveListItemRenderer"))
                        .map(|d| {
                            let mut item = parse_song_flat(d, true);
                            apply_ranking(&mut item, d);
                            serde_json::to_value(item).unwrap_or_default()
                        })
                        .collect();
                    explore.insert("top_songs".into(), serde_json::json!({"playlist": browse_id, "items": items}));
                }
                id if id.starts_with("VLOLA") => {}
                _ => {}
            }
        }
        Ok(Value::Object(explore))
    }

    pub async fn get_mood_categories(&self) -> Result<Value, String> {
        let response = self.request("browse", serde_json::json!({"browseId": "FEmusic_moods_and_genres"}), "").await?;
        let mut sections = serde_json::Map::new();
        for section in p_arr(&response, &[NavKey::Key("contents"), NavKey::Key("singleColumnBrowseResultsRenderer"), NavKey::Key("tabs"), NavKey::Index(0), NavKey::Key("tabRenderer"), NavKey::Key("content"), NavKey::Key("sectionListRenderer"), NavKey::Key("contents")]).unwrap_or(&[]) {
            let Some(title) = nav_path_str(section, &[NavKey::Key("gridRenderer"), NavKey::Key("header"), NavKey::Key("gridHeaderRenderer"), NavKey::Key("title"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("text")]) else { continue };
            let categories: Vec<Value> = p_arr(section, &[NavKey::Key("gridRenderer"), NavKey::Key("items")])
                .unwrap_or(&[])
                .iter()
                .filter_map(|c| {
                    Some(serde_json::json!({
                        "title": nav_path_str(c, &[NavKey::Key("musicNavigationButtonRenderer"), NavKey::Key("buttonText"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("text")]),
                        "params": p_str(c, &[NavKey::Key("musicNavigationButtonRenderer"), NavKey::Key("clickCommand"), NavKey::Key("browseEndpoint"), NavKey::Key("params")]),
                    }))
                })
                .collect();
            sections.insert(title.to_string(), serde_json::json!(categories));
        }
        Ok(Value::Object(sections))
    }

    pub async fn get_mood_playlists(&self, params: &str) -> Result<Vec<YtItem>, String> {
        let response = self.request("browse", serde_json::json!({"browseId": "FEmusic_moods_and_genres_category", "params": params}), "").await?;
        let mut items = Vec::new();
        for section in p_arr(&response, &[NavKey::Key("contents"), NavKey::Key("singleColumnBrowseResultsRenderer"), NavKey::Key("tabs"), NavKey::Index(0), NavKey::Key("tabRenderer"), NavKey::Key("content"), NavKey::Key("sectionListRenderer"), NavKey::Key("contents")]).unwrap_or(&[]) {
            let contents = if let Some(g) = p_arr(section, &[NavKey::Key("gridRenderer"), NavKey::Key("items")]) {
                Some(g)
            } else if let Some(c) = p_arr(section, &[NavKey::Key("musicCarouselShelfRenderer"), NavKey::Key("contents")]) {
                Some(c)
            } else {
                p_arr(section, &[NavKey::Key("musicImmersiveCarouselShelfRenderer"), NavKey::Key("contents")])
            };
            if let Some(contents) = contents {
                items.extend(parse_two_row_content(contents, "musicTwoRowItemRenderer", parse_playlist)
                    .into_iter()
                    .filter_map(|v| serde_json::from_value::<YtItem>(v).ok()));
            }
        }
        Ok(items)
    }

    pub async fn get_charts(&self, country: &str) -> Result<Value, String> {
        let mut body = serde_json::json!({"browseId": "FEmusic_charts"});
        if !country.is_empty() {
            body["formData"] = serde_json::json!({"selectedValues": [country]});
        }
        let response = self.request("browse", body, "").await?;
        let results = p_arr(&response, &[NavKey::Key("contents"), NavKey::Key("singleColumnBrowseResultsRenderer"), NavKey::Key("tabs"), NavKey::Index(0), NavKey::Key("tabRenderer"), NavKey::Key("content"), NavKey::Key("sectionListRenderer"), NavKey::Key("contents")])
        .unwrap_or_default();
        let mut charts = serde_json::Map::new();
        let mut countries = serde_json::Map::new();
        let menu = p(results.first().unwrap_or(&Value::Null), &[NavKey::Key("musicShelfRenderer"), NavKey::Key("subheaders"), NavKey::Index(0), NavKey::Key("musicSideAlignedItemRenderer"), NavKey::Key("startItems"), NavKey::Index(0), NavKey::Key("musicSortFilterButtonRenderer")]);
        countries.insert("selected".into(), first_text(menu.and_then(|m| m.get("title"))).map(to_value).unwrap_or(Value::Null));
        countries.insert(
            "options".into(),
            serde_json::json!(p_arr(&response, &[NavKey::Key("frameworkUpdates"), NavKey::Key("entityBatchUpdate"), NavKey::Key("mutations")])
                .unwrap_or(&[])
                .iter()
                .filter_map(|m| p_str(m, &[NavKey::Key("payload"), NavKey::Key("musicFormBooleanChoice"), NavKey::Key("opaqueToken")]))
                .collect::<Vec<_>>()),
        );
        charts.insert("countries".into(), Value::Object(countries));

        let is_playlist_carousel = |c: &[Value]| -> bool {
            p_str(c.first().unwrap_or(&Value::Null), &[NavKey::Key("musicTwoRowItemRenderer"), NavKey::Key("title"), NavKey::Key("runs"), NavKey::Index(0), NavKey::Key("navigationEndpoint"), NavKey::Key("browseEndpoint"), NavKey::Key("browseId")])
                .is_some_and(|id| id.starts_with("VL"))
        };
        let is_artist_carousel = |c: &[Value]| -> bool {
            c.first().and_then(|x| x.get("musicResponsiveListItemRenderer")).is_some()
        };
        let carousels: Vec<&[Value]> = results
            .iter()
            .skip(1)
            .filter_map(|s| p_arr(s, &[NavKey::Key("musicCarouselShelfRenderer"), NavKey::Key("contents")]))
            .collect();
        let playlist_carousels: Vec<&[Value]> = carousels.iter().copied().filter(|c| is_playlist_carousel(c)).collect();
        let artist_carousels: Vec<&[Value]> = carousels.iter().copied().filter(|c| is_artist_carousel(c)).collect();

        let mut names = vec!["videos".to_string()];
        match country {
            "US" => names.push("genres".into()),
            "IN" => names.push("languages".into()),
            _ => {}
        }
        if playlist_carousels.len() > names.len() {
            names = vec!["daily".into(), "weekly".into()];
            match country {
                "US" => names.push("genres".into()),
                "IN" => names.push("languages".into()),
                _ => {}
            }
        }
        for (name, carousel) in names.iter().zip(playlist_carousels.iter()) {
            charts.insert(name.clone(), serde_json::json!(parse_two_row_content(
                carousel,
                "musicTwoRowItemRenderer",
                |data| {
                    let mut item = parse_playlist(data);
                    item.playlist_id = item.browse_id.as_deref().and_then(|b| b.strip_prefix("VL")).map(|s| s.to_string());
                    item.browse_id = None;
                    item
                },
            )));
        }
        if let Some(artists) = artist_carousels.first() {
            charts.insert("artists".into(), serde_json::json!(parse_two_row_content(
                artists,
                "musicResponsiveListItemRenderer",
                parse_chart_artist,
            )));
        }
        Ok(Value::Object(charts))
    }

    // --- Playlists --------------------------------------------------------

    pub async fn get_playlist(
        &self,
        playlist_id: &str,
        limit: Option<usize>,
        related: bool,
        suggestions_limit: usize,
    ) -> Result<Value, String> {
        let browse_id = if playlist_id.starts_with("VL") {
            playlist_id.to_string()
        } else {
            format!("VL{playlist_id}")
        };
        let body = serde_json::json!({"browseId": browse_id});
        let response = self.request("browse", body.clone(), "").await?;
        let is_ola = playlist_id.starts_with("OLA") || playlist_id.starts_with("VLOLA");
        let has_header = p(&response, &[NavKey::Key("contents"), NavKey::Key("twoColumnBrowseResultsRenderer"), NavKey::Key("tabs"), NavKey::Index(0), NavKey::Key("tabRenderer"), NavKey::Key("content"), NavKey::Key("sectionListRenderer"), NavKey::Key("contents"), NavKey::Index(0)]).is_some();

        if is_ola && !has_header {
            let section = p(&response, &[NavKey::Key("contents"), NavKey::Key("twoColumnBrowseResultsRenderer"), NavKey::Key("secondaryContents"), NavKey::Key("sectionListRenderer")]).unwrap_or(&Value::Null);
            let content = nav_path(section, &[NavKey::Key("contents"), NavKey::Index(0), NavKey::Key("musicPlaylistShelfRenderer")]).unwrap_or(&Value::Null);
            let mut pl = serde_json::Map::new();
            pl.insert("owned".into(), serde_json::json!(false));
            pl.insert("privacy".into(), serde_json::json!("PUBLIC"));
            pl.insert("description".into(), Value::Null);
            pl.insert("views".into(), Value::Null);
            pl.insert("duration".into(), Value::Null);
            pl.insert("id".into(), p_str(content, &[NavKey::Key("targetId")]).map(to_value).unwrap_or(Value::Null));
            let mut tracks = p_arr(content, &[NavKey::Key("contents")])
                .map(|c| parse_mrlir_items(c, false, false))
                .unwrap_or_default();
            if let Some(remaining) = limit {
                let parse = |items: &[Value]| parse_mrlir_items(items, false, false);
                let rest = self.follow_continuations_2025("browse", &body, p_arr(content, &[NavKey::Key("contents")]).unwrap_or(&[]), Some(remaining.saturating_sub(tracks.len())), parse).await;
                tracks.extend(rest);
            }
            pl.insert("tracks".into(), serde_json::json!(tracks));
            pl.insert("thumbnails".into(), serde_json::json!([]));
            pl.insert("related".into(), serde_json::json!([]));
            return Ok(Value::Object(pl));
        }

        let header_data = p(&response, &[NavKey::Key("contents"), NavKey::Key("twoColumnBrowseResultsRenderer"), NavKey::Key("tabs"), NavKey::Index(0), NavKey::Key("tabRenderer"), NavKey::Key("content"), NavKey::Key("sectionListRenderer"), NavKey::Key("contents"), NavKey::Index(0)]).unwrap_or(&Value::Null);
        let section_list = p(&response, &[NavKey::Key("contents"), NavKey::Key("twoColumnBrowseResultsRenderer"), NavKey::Key("secondaryContents"), NavKey::Key("sectionListRenderer")]).unwrap_or(&Value::Null);
        let owned = header_data.get("musicEditablePlaylistDetailHeaderRenderer").is_some();
        let header = if owned {
            p(header_data, &[NavKey::Key("musicEditablePlaylistDetailHeaderRenderer"), NavKey::Key("header"), NavKey::Key("musicResponsiveHeaderRenderer")])
        } else {
            p(header_data, &[NavKey::Key("musicResponsiveHeaderRenderer")])
        }
        .unwrap_or(&Value::Null);

        let mut playlist = parse_playlist_header(&response).unwrap_or_default();
        if let Some(obj) = playlist.as_object_mut() {
            obj.insert("owned".into(), serde_json::json!(owned));
            let privacy = if owned {
                p_str(header_data, &[NavKey::Key("musicEditablePlaylistDetailHeaderRenderer"), NavKey::Key("editHeader"), NavKey::Key("musicPlaylistEditHeaderRenderer"), NavKey::Key("privacy")])
            } else {
                None
            };
            obj.insert("privacy".into(), serde_json::json!(privacy.unwrap_or("PUBLIC")));
            obj.insert("id".into(), if owned {
                p_str(header_data, &[NavKey::Key("musicEditablePlaylistDetailHeaderRenderer"), NavKey::Key("playlistId")]).map(to_value).unwrap_or(Value::Null)
            } else {
                nav_path_str(header, &[NavKey::Key("buttons"), NavKey::Index(1), NavKey::Key("musicPlayButtonRenderer"), NavKey::Key("playNavigationEndpoint"), NavKey::Key("watchEndpoint"), NavKey::Key("playlistId")]).map(to_value).unwrap_or(Value::Null)
            });
        }
        let is_collaborative = playlist.get("collaborators").is_some();
        let subtitle_runs = p_arr(header, &[NavKey::Key("subtitle"), NavKey::Key("runs")]).unwrap_or_default();
        let offset = 2 + usize::from(owned);
        if subtitle_runs.len() >= offset {
            let rest: Vec<Value> = subtitle_runs[offset..].to_vec();
            if let Some(obj) = playlist.as_object_mut() {
                let info = parse_song_runs(Some(&Value::Array(rest)));
                obj.insert("views".into(), info.views.map(to_value).unwrap_or(Value::Null));
                obj.insert("duration".into(), info.duration.map(to_value).unwrap_or(Value::Null));
            }
        }
        if let Some(obj) = playlist.as_object_mut() {
            obj.insert("related".into(), serde_json::json!([]));
        }

        let parse_items = |items: &[Value]| parse_mrlir_items(items, false, is_collaborative);
        let content_data = nav_path(section_list, &[NavKey::Key("contents"), NavKey::Index(0), NavKey::Key("musicPlaylistShelfRenderer")]);
        let mut tracks = content_data
            .and_then(|c| p_arr(c, &[NavKey::Key("contents")]))
            .map(|c| parse_items(c))
            .unwrap_or_default();
        if let Some(content_data) = content_data {
            let parse = |items: &[Value]| parse_items(items);
            let more = self
                .follow_continuations_2025(
                    "browse",
                    &body,
                    p_arr(content_data, &[NavKey::Key("contents")]).unwrap_or(&[]),
                    limit.map(|l| l.saturating_sub(tracks.len())),
                    parse,
                )
                .await;
            tracks.extend(more);
        }
        let duration_seconds: i64 = tracks
            .iter()
            .filter_map(|t| t.get("duration_seconds").and_then(|v| v.as_i64()))
            .sum();
        if let Some(obj) = playlist.as_object_mut() {
            obj.insert("tracks".into(), serde_json::json!(tracks));
            obj.insert("duration_seconds".into(), serde_json::json!(duration_seconds));
        }
        Ok(playlist)
    }

    pub async fn get_liked_songs(&self, limit: usize) -> Result<Value, String> {
        self.get_playlist("LM", Some(limit), false, 0).await
    }

    pub async fn get_saved_episodes(&self, limit: usize) -> Result<Value, String> {
        self.get_playlist("SE", Some(limit), false, 0).await
    }

    pub async fn create_playlist(
        &self,
        title: &str,
        description: &str,
        privacy_status: &str,
        video_ids: Option<&[String]>,
        source_playlist: Option<&str>,
    ) -> Result<Value, String> {
        if title.contains('<') || title.contains('>') {
            return Err(format!("{title} contains invalid characters"));
        }
        let mut body = serde_json::json!({
            "title": title,
            "description": html_to_txt(description),
            "privacyStatus": privacy_status,
        });
        if let Some(ids) = video_ids {
            body["videoIds"] = serde_json::json!(ids);
        }
        if let Some(src) = source_playlist {
            body["sourcePlaylistId"] = serde_json::json!(src);
        }
        let response = self.request("playlist/create", body, "").await?;
        validate_write_response(&response)?;
        if let Some(id) = response.get("playlistId").and_then(|v| v.as_str()) {
            return Ok(serde_json::json!(id));
        }
        Ok(response)
    }

    pub async fn join_collaborative_playlist(
        &self,
        playlist_id: &str,
        token: &str,
    ) -> Result<Value, String> {
        let body = serde_json::json!({
            "playlistId": validate_playlist_id(playlist_id),
            "actions": [{"action": "ACTION_JOIN_COLLABORATION", "joinCollaborationToken": token}],
        });
        let response = self.request("browse/edit_playlist", body, "").await?;
        write_result(response, "status")
    }

    pub async fn edit_playlist(&self, body: Value) -> Result<Value, String> {
        let response = self.request("browse/edit_playlist", body, "").await?;
        write_result(response, "status")
    }

    pub async fn delete_playlist(&self, playlist_id: &str) -> Result<Value, String> {
        let body = serde_json::json!({"playlistId": validate_playlist_id(playlist_id)});
        let response = self.request("playlist/delete", body, "").await?;
        write_result(response, "status")
    }

    pub async fn add_playlist_items(
        &self,
        playlist_id: &str,
        video_ids: Option<&[String]>,
        source_playlist: Option<&str>,
        duplicates: bool,
    ) -> Result<Value, String> {
        let mut actions = Vec::new();
        if let Some(ids) = video_ids {
            for id in ids {
                let mut action = serde_json::json!({"action": "ACTION_ADD_VIDEO", "addedVideoId": id});
                if duplicates {
                    action["dedupeOption"] = serde_json::json!("DEDUPE_OPTION_SKIP");
                }
                actions.push(action);
            }
        }
        if let Some(src) = source_playlist {
            actions.push(serde_json::json!({"action": "ACTION_ADD_PLAYLIST", "addedFullListId": src}));
            if video_ids.is_none() {
                actions.push(serde_json::json!({"action": "ACTION_ADD_VIDEO", "addedVideoId": Value::Null}));
            }
        }
        if actions.is_empty() {
            return Err("You must provide either videoIds or a source_playlist to add to the playlist".into());
        }
        let response = self.request("browse/edit_playlist", serde_json::json!({
            "playlistId": validate_playlist_id(playlist_id),
            "actions": actions,
        }), "").await?;
        validate_write_response(&response)?;
        if response.get("status").and_then(|s| s.get("SUCCEEDED")).is_some() {
            let results = p_arr(&response, &[NavKey::Key("playlistEditResults")])
                .unwrap_or(&[])
                .iter()
                .filter_map(|r| r.get("playlistEditVideoAddedResultData").cloned())
                .collect::<Vec<_>>();
            return Ok(serde_json::json!({"status": response["status"], "playlistEditResults": results}));
        }
        Ok(response)
    }

    pub async fn remove_playlist_items(
        &self,
        playlist_id: &str,
        videos: &[Value],
    ) -> Result<Value, String> {
        let actions: Vec<Value> = videos
            .iter()
            .filter(|v| v.get("videoId").is_some() && v.get("setVideoId").is_some())
            .map(|v| serde_json::json!({
                "setVideoId": v["setVideoId"],
                "removedVideoId": v["videoId"],
                "action": "ACTION_REMOVE_VIDEO",
            }))
            .collect();
        if actions.is_empty() {
            return Err("Cannot remove songs, because setVideoId is missing. Do you own this playlist?".into());
        }
        let response = self.request("browse/edit_playlist", serde_json::json!({
            "playlistId": validate_playlist_id(playlist_id),
            "actions": actions,
        }), "").await?;
        write_result(response, "status")
    }

    // --- Watch ------------------------------------------------------------

    /// Some seeds (regular YouTube videos, not YTM ATV tracks) have no
    /// `musicQueueRenderer` on `music.youtube.com`. Ask `www.youtube.com`'s
    /// watch-next endpoint for its related playlist and normalize the items
    /// into the same `YtItem` shape.
    async fn watch_next_youtube(
        &self,
        video_id: &str,
        limit: usize,
    ) -> Result<Value, String> {
        let client = &crate::innertube::YouTubeClient::ANDROID;
        let body = serde_json::json!({
            "videoId": video_id,
            "context": client.context(self.visitor_data.read().ok().and_then(|v| v.clone()).as_deref()),
            "playbackContext": {
                "contentPlaybackContext": {
                    "html5Preference": "HTML5_PREF_WANTS"
                }
            }
        });
        let mut req = self.http.post(format!("{}/next?prettyPrint=false", client.api_base()))
            .header("Content-Type", "application/json")
            .header("User-Agent", client.user_agent)
            .header("X-YouTube-Client-Name", client.id)
            .header("X-YouTube-Client-Version", client.version)
            .header("X-Origin", client.origin())
            .header("Referer", format!("{}/", client.origin()));
        if let Some(visitor) = self.visitor_data.read().ok().and_then(|v| v.clone()) {
            req = req.header("X-Goog-Visitor-Id", visitor);
        }
        let response = req.json(&body).send().await.map_err(|e| format!("Network error: {e}"))?;
        let response: Value = response.json().await.map_err(|e| format!("Invalid response: {e}"))?;

        let contents = nav_path(
            &response,
            &[
                NavKey::Key("contents"),
                NavKey::Key("twoColumnWatchNextResults"),
                NavKey::Key("secondaryResults"),
                NavKey::Key("secondaryResults"),
                NavKey::Key("results"),
            ],
        ).or_else(|| {
            nav_path(
                &response,
                &[
                    NavKey::Key("contents"),
                    NavKey::Key("twoColumnWatchNextResults"),
                    NavKey::Key("playlist"),
                    NavKey::Key("playlist"),
                    NavKey::Key("contents"),
                ],
            )
        });
        let Some(contents) = contents.and_then(|v| v.as_array()) else {
            return Err("No related videos returned by the server.".into());
        };
        let mut tracks: Vec<Value> = contents
            .iter()
            .filter_map(|entry| {
                let renderer = entry.get("compactVideoRenderer")
                    .or_else(|| entry.get("playlistPanelVideoRenderer"));
                let data = renderer?;
                let video_id = data.get("videoId")?.as_str()?;
                if data.get("unplayableText").is_some() {
                    return None;
                }
                let mut item = parse_watch_playlist_item(data);
                item.result_type = Some("video".into());
                item.video_id = Some(video_id.to_string());
                serde_json::to_value(item).ok()
            })
            .take(limit)
            .collect();
        if tracks.is_empty() {
            return Err("No related videos returned by the server.".into());
        }
        if let Some(first) = tracks.first_mut().and_then(|v| v.as_object_mut()) {
            first.remove("result_type");
        }
        Ok(serde_json::json!({ "tracks": tracks }))
    }

    pub async fn get_watch_playlist(
        &self,
        video_id: Option<&str>,
        playlist_id: Option<&str>,
        limit: usize,
        radio: bool,
        shuffle: bool,
    ) -> Result<Value, String> {
        if video_id.is_none() && playlist_id.is_none() {
            return Err("You must provide either a video id, a playlist id, or both".into());
        }
        let mut body = serde_json::json!({
            "enablePersistentPlaylistPanel": true,
            "isAudioOnly": true,
            "tunerSettingValue": "AUTOMIX_SETTING_NORMAL",
        });
        let mut resolved_playlist = playlist_id.map(|s| s.to_string());
        if let Some(vid) = video_id {
            body["videoId"] = serde_json::json!(vid);
            if resolved_playlist.is_none() {
                resolved_playlist = Some(format!("RDAMVM{vid}"));
            }
            if !radio && !shuffle {
                body["watchEndpointMusicSupportedConfigs"] = serde_json::json!({
                    "watchEndpointMusicConfig": {
                        "hasPersistentPlaylistPanel": true,
                        "musicVideoType": "MUSIC_VIDEO_TYPE_ATV",
                    }
                });
            }
        }
        let is_playlist = resolved_playlist
            .as_deref()
            .map(|id| {
                let clean = validate_playlist_id(id);
                clean.starts_with("PL") || clean.starts_with("OLA")
            })
            .unwrap_or(false);
        if let Some(ref pid) = resolved_playlist {
            body["playlistId"] = serde_json::json!(validate_playlist_id(pid));
        }
        if shuffle && playlist_id.is_some() {
            body["params"] = serde_json::json!("wAEB8gECKAE%3D");
        }
        if radio {
            body["params"] = serde_json::json!("wAEB");
        }
        let response = self.request("next", body.clone(), "").await?;
        let renderer = p(&response, &[NavKey::Key("contents"), NavKey::Key("singleColumnMusicWatchNextResultsRenderer"), NavKey::Key("tabbedRenderer"), NavKey::Key("watchNextTabbedResultsRenderer")])
        .unwrap_or(&Value::Null);

        let mut browse_ids = HashMap::new();
        for tab in p_arr(renderer, &[NavKey::Key("tabs")]).unwrap_or(&[]) {
            if p(tab, &[NavKey::Key("tabRenderer"), NavKey::Key("unselectable")]).is_some() {
                continue;
            }
            if let Some(endpoint) = p(tab, &[NavKey::Key("tabRenderer"), NavKey::Key("endpoint"), NavKey::Key("browseEndpoint")]) {
                let page_type = p_str(endpoint, &[NavKey::Key("browseEndpointContextSupportedConfigs"), NavKey::Key("browseEndpointContextMusicConfig"), NavKey::Key("pageType")]);
                if let (Some(pt), Some(id)) = (page_type, p_str(endpoint, &[NavKey::Key("browseId")])) {
                    browse_ids.insert(pt.to_string(), id.to_string());
                }
            }
        }

        let panel = nav_path(renderer, &[NavKey::Key("tabs"), NavKey::Index(0), NavKey::Key("tabRenderer"), NavKey::Key("content"), NavKey::Key("musicQueueRenderer"), NavKey::Key("content"), NavKey::Key("playlistPanelRenderer")]);
        let Some(panel) = panel else {
            if radio {
                if let Some(vid) = video_id {
                    return self.watch_next_youtube(vid, limit).await;
                }
            }
            return Err("No content returned by the server. Ensure you have access to this playlist - a private playlist may cause this.".into());
        };
        let contents = p_arr(panel, &[NavKey::Key("contents")]).unwrap_or_default();
        let playlist = contents.iter().find_map(|x| {
            p_str(x, &[NavKey::Key("playlistPanelVideoRenderer"), NavKey::Key("navigationEndpoint"), NavKey::Key("watchEndpoint"), NavKey::Key("playlistId")])
        });
        let mut tracks = parse_watch_playlist(Some(&Value::Array(contents.to_vec())))
            .into_iter()
            .map(|item| serde_json::to_value(item).unwrap_or_default())
            .collect::<Vec<_>>();
        if panel.get("continuations").is_some() {
            let parse = |items: &[Value]| {
                parse_watch_playlist(Some(&Value::Array(items.to_vec())))
                    .into_iter()
                    .map(|item| serde_json::to_value(item).unwrap_or_default())
                    .collect()
            };
            let remaining = limit.saturating_sub(tracks.len());
            if remaining > 0 {
                let mut current = panel.clone();
                for _ in 0..MAX_CONTINUATIONS {
                    if tracks.len() >= limit {
                        break;
                    }
                    let Some(params) = continuation_params(&current) else { break };
                    let params = if is_playlist { params } else { format!("{params}Radio") };
                    let Ok(response) = self.request("next", body.clone(), &params).await else { break };
                    let Some(cont) = p(&response, &[NavKey::Key("continuationContents"), NavKey::Key("playlistPanelContinuation")]) else { break };
                    let Some(slice) = continuation_slice(cont) else { break };
                    let parsed: Vec<_> = parse(slice);
                    if parsed.is_empty() { break }
                    tracks.extend(parsed);
                    current = cont.clone();
                }
            }
        }
        tracks.truncate(limit);
        Ok(serde_json::json!({
            "tracks": tracks,
            "playlistId": playlist,
            "lyrics": browse_ids.get("MUSIC_PAGE_TYPE_TRACK_LYRICS"),
            "related": browse_ids.get("MUSIC_PAGE_TYPE_TRACK_RELATED"),
        }))
    }

    // --- Podcasts / uploads -----------------------------------------------

    pub async fn get_channel(&self, channel_id: &str) -> Result<Value, String> {
        let response = self.request("browse", serde_json::json!({"browseId": channel_id}), "").await?;
        let results = p_arr(&response, &[NavKey::Key("contents"), NavKey::Key("singleColumnBrowseResultsRenderer"), NavKey::Key("tabs"), NavKey::Index(0), NavKey::Key("tabRenderer"), NavKey::Key("content"), NavKey::Key("sectionListRenderer"), NavKey::Key("contents")]).unwrap_or_default();
        let mut channel = serde_json::Map::new();
        channel.insert("title".into(), first_text(p(&response, &[NavKey::Key("header"), NavKey::Key("musicVisualHeaderRenderer"), NavKey::Key("title")])).map(to_value).unwrap_or(Value::Null));
        channel.insert("thumbnails".into(), serde_json::to_value(thumbnail_list(p(&response, &[NavKey::Key("header"), NavKey::Key("musicVisualHeaderRenderer"), NavKey::Key("thumbnail"), NavKey::Key("musicThumbnailRenderer"), NavKey::Key("thumbnail"), NavKey::Key("thumbnails")]))).unwrap_or_default());
        for (k, v) in parse_channel_categories(results).as_object().unwrap_or(&serde_json::Map::new()) {
            channel.insert(k.clone(), v.clone());
        }
        Ok(Value::Object(channel))
    }

    pub async fn get_channel_episodes(&self, channel_id: &str, params: &str) -> Result<Vec<YtItem>, String> {
        let response = self.request("browse", serde_json::json!({"browseId": channel_id, "params": params}), "").await?;
        Ok(parse_two_row_content(
            p_arr(&response, &[NavKey::Key("contents"), NavKey::Key("singleColumnBrowseResultsRenderer"), NavKey::Key("tabs"), NavKey::Index(0), NavKey::Key("tabRenderer"), NavKey::Key("content"), NavKey::Key("sectionListRenderer"), NavKey::Key("contents"), NavKey::Index(0), NavKey::Key("gridRenderer"), NavKey::Key("items")]).unwrap_or(&[]),
            "musicMultiRowListItemRenderer",
            parse_episode,
        )
        .into_iter()
        .filter_map(|v| serde_json::from_value::<YtItem>(v).ok())
        .collect())
    }

    pub async fn get_podcast(&self, playlist_id: &str, limit: Option<usize>) -> Result<Value, String> {
        let browse_id = if playlist_id.starts_with("MPSP") { playlist_id.to_string() } else { format!("MPSP{playlist_id}") };
        let response = self.request("browse", serde_json::json!({"browseId": browse_id}), "").await?;
        let two_col = p(&response, &[NavKey::Key("contents"), NavKey::Key("twoColumnBrowseResultsRenderer")]).unwrap_or(&Value::Null);
        let header = nav_path(two_col, &[NavKey::Key("tabs"), NavKey::Index(0), NavKey::Key("tabRenderer"), NavKey::Key("content"), NavKey::Key("sectionListRenderer"), NavKey::Key("contents"), NavKey::Index(0), NavKey::Key("musicResponsiveHeaderRenderer")]).unwrap_or(&Value::Null);
        let mut podcast = parse_podcast_header(header);
        let contents = p_arr(two_col, &[NavKey::Key("secondaryContents"), NavKey::Key("sectionListRenderer"), NavKey::Key("contents"), NavKey::Index(0), NavKey::Key("musicShelfRenderer"), NavKey::Key("contents")]).unwrap_or_default();
        let mut episodes = parse_two_row_content(contents, "musicMultiRowListItemRenderer", parse_episode);
        if let Some(limit) = limit {
            episodes.truncate(limit);
        }
        if let Some(obj) = podcast.as_object_mut() {
            obj.insert("episodes".into(), serde_json::json!(episodes));
        }
        Ok(podcast)
    }

    pub async fn get_episode(&self, video_id: &str) -> Result<Value, String> {
        let response = self.request("player", serde_json::json!({"videoId": video_id}), "").await?;
        Ok(response)
    }

    pub async fn get_episodes_playlist(&self, playlist_id: &str) -> Result<Value, String> {
        let browse_id = if playlist_id.starts_with("VL") { playlist_id.to_string() } else { format!("VL{playlist_id}") };
        let response = self.request("browse", serde_json::json!({"browseId": browse_id}), "").await?;
        let mut playlist = parse_playlist_header(&response).unwrap_or_default();
        let episodes = parse_two_row_content(
            p_arr(&response, &[NavKey::Key("contents"), NavKey::Key("twoColumnBrowseResultsRenderer"), NavKey::Key("secondaryContents"), NavKey::Key("sectionListRenderer"), NavKey::Key("contents"), NavKey::Index(0), NavKey::Key("musicShelfRenderer"), NavKey::Key("contents")]).unwrap_or(&[]),
            "musicMultiRowListItemRenderer",
            parse_episode,
        );
        if let Some(obj) = playlist.as_object_mut() {
            obj.insert("episodes".into(), serde_json::json!(episodes));
        }
        Ok(playlist)
    }

    // --- Account ----------------------------------------------------------

    pub async fn get_account_name(&self) -> Result<Option<String>, String> {
        let response = self.request("account/account_menu", serde_json::json!({}), "").await?;
        Ok(walk_for_simple_text(&response, "accountName"))
    }
}

fn walk_for_simple_text(value: &Value, key: &str) -> Option<String> {
    match value {
        Value::Object(map) => {
            if let Some(v) = map.get(key) {
                if let Some(s) = v.as_str() {
                    return Some(s.to_string());
                }
                if let Some(s) = v.get("simpleText").and_then(|x| x.as_str()) {
                    return Some(s.to_string());
                }
            }
            for v in map.values() {
                if let Some(found) = walk_for_simple_text(v, key) {
                    return Some(found);
                }
            }
            None
        }
        Value::Array(arr) => arr.iter().find_map(|v| walk_for_simple_text(v, key)),
        _ => None,
    }
}

fn parse_podcast_header(header: &Value) -> Value {
    let mut podcast = serde_json::Map::new();
    podcast.insert("author".into(), nav_path(header, &[NavKey::Key("straplineTextOne"), NavKey::Key("runs"), NavKey::Index(0)])
        .and_then(|r| parse_id_name(Some(r)))
        .map(|id| serde_json::to_value(id).unwrap_or_default())
        .unwrap_or(Value::Null));
    podcast.insert("title".into(), first_text(header.get("title")).map(to_value).unwrap_or(Value::Null));
    podcast.insert("description".into(), first_text(nav_path(header, &[NavKey::Key("description"), NavKey::Key("musicDescriptionShelfRenderer"), NavKey::Key("description"), NavKey::Key("runs"), NavKey::Index(0)])).map(to_value).unwrap_or(Value::Null));
    podcast.insert("saved".into(), serde_json::json!(nav_path(header, &[NavKey::Key("buttons"), NavKey::Index(1), NavKey::Key("toggleButtonRenderer"), NavKey::Key("isToggled")]) == Some(&serde_json::json!(true))));
    podcast.insert("thumbnails".into(), serde_json::to_value(thumbnail_list(p(header, &[NavKey::Key("thumbnail"), NavKey::Key("musicThumbnailRenderer"), NavKey::Key("thumbnail"), NavKey::Key("thumbnails")]))).unwrap_or_default());
    Value::Object(podcast)
}

fn parse_search_results(contents: &[Value], result_type: Option<&str>, category: Option<&str>) -> Vec<YtItem> {
    contents
        .iter()
        .filter_map(|r| r.get("musicResponsiveListItemRenderer"))
        .filter_map(|data| parse_search_result(data, result_type, category))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shelf_continuation_token_reads_next_continuation_data() {
        let shelf = serde_json::json!({
            "continuations": [{"nextContinuationData": {"continuation": "TOKEN123"}}]
        });
        assert_eq!(shelf_continuation_token(&shelf).as_deref(), Some("TOKEN123"));
    }

    #[test]
    fn nav_is_null_safe_on_missing_and_wrong_types() {
        let data = serde_json::json!({"a": {"b": [{"c": "ok"}]}});
        assert_eq!(
            nav_path_str(&data, &[NavKey::Key("a"), NavKey::Key("b"), NavKey::Index(0), NavKey::Key("c")]),
            Some("ok")
        );
        assert_eq!(nav_path_str(&data, &[NavKey::Key("a"), NavKey::Key("b"), NavKey::Index(9), NavKey::Key("c")]), None);
        assert_eq!(nav_path_str(&data, &[NavKey::Key("a"), NavKey::Key("b"), NavKey::Index(0), NavKey::Key("missing")]), None);
        assert_eq!(nav_path_str(&data, &[NavKey::Key("missing")]), None);
    }

    #[test]
    fn parse_song_runs_extracts_artists_album_duration_and_views() {
        let runs = serde_json::json!([
            {"text": "Artist A", "navigationEndpoint": {"browseEndpoint": {"browseId": "UC123"}}},
            {"text": " • "},
            {"text": "3:45"},
            {"text": " • "},
            {"text": "1.2M views"}
        ]);
        let parsed = parse_song_runs(Some(&runs));
        assert_eq!(parsed.artists.len(), 1);
        assert_eq!(parsed.artists[0].name, "Artist A");
        assert_eq!(parsed.duration.as_deref(), Some("3:45"));
        assert_eq!(parsed.duration_seconds, Some(225));
        assert_eq!(parsed.views.as_deref(), Some("1.2M\u{A0}views"));
    }

    #[test]
    fn duration_and_count_parsers_handle_localized_strings() {
        assert_eq!(parse_duration(Some("1:02:03")), Some(3723));
        assert_eq!(parse_duration(Some("3:45")), Some(225));
        assert_eq!(parse_duration(Some("nope")), None);
        assert_eq!(parse_count("1,234 songs"), Some(1234));
    }

    #[test]
    fn search_params_match_ytmusicapi_dart_table() {
        assert_eq!(search_params(None, None, false), None);
        assert_eq!(
            search_params(Some(SearchFilter::Songs), None, false),
            Some("EgWKAQIIAWoMEA4QChADEAQQCRAF".into())
        );
        assert_eq!(
            search_params(Some(SearchFilter::Albums), None, false),
            Some("EgWKAQIYAWoMEA4QChADEAQQCRAF".into())
        );
        assert_eq!(
            search_params(Some(SearchFilter::Playlists), None, false),
            Some("Eg-KAQwIABAAGAAgACgBMABqChAEEAMQCRAFEAo%3D".into())
        );
        assert_eq!(
            search_params(Some(SearchFilter::FeaturedPlaylists), None, false),
            Some("EgeKAQQoADgBagwQDhAKEAMQBBAJEAU%3D".into())
        );
    }

    #[test]
    fn watch_playlist_skips_malformed_and_unplayable_items() {
        let panel = serde_json::json!([
            {"playlistPanelVideoWrapperRenderer": {
                "primaryRenderer": {"playlistPanelVideoRenderer": {
                    "videoId": "abc",
                    "title": {"runs": [{"text": "Good song"}]},
                    "lengthText": {"runs": [{"text": "3:20"}]},
                    "thumbnail": {"thumbnails": [{"url": "https://img/1.jpg"}]},
                    "longBylineText": {"runs": [
                        {"text": "Singer", "navigationEndpoint": {"browseEndpoint": {"browseId": "UC1"}}},
                        {"text": " • "}, {"text": "3:20"}
                    ]}
                }}
            }},
            {"playlistPanelVideoRenderer": {"videoId": "bad", "unplayableText": "Unavailable"}},
            {"unexpectedRenderer": {}}
        ]);
        let tracks = parse_watch_playlist(Some(&panel));
        assert_eq!(tracks.len(), 1, "tracks: {tracks:?}");
        assert_eq!(tracks[0].video_id.as_deref(), Some("abc"));
        assert_eq!(tracks[0].duration_seconds, Some(200));
        assert_eq!(tracks[0].artists.first().map(|a| a.name.as_str()), Some("Singer"), "track={:?}", tracks[0]);
        assert_eq!(
            tracks[0].thumbnails.first().map(|t| t.url.as_str()),
            Some("https://img/1.jpg"),
            "track={:?}",
            tracks[0]
        );
    }

    #[test]
    fn search_suggestions_extract_plain_strings() {
        let resp = serde_json::json!({"contents": [
            {"searchSuggestionRenderer": {"suggestion": {"runs": [{"text": "faded alan walker"}]}}}
        ]});
        assert_eq!(
            parse_search_suggestions(&resp),
            vec!["faded alan walker"]
        );
    }

    #[test]
    fn mixed_content_handles_carousel_and_two_row_items() {
        let rows = serde_json::json!([
            {"musicCarouselShelfRenderer": {
                "header": {"musicCarouselShelfBasicHeaderRenderer": {"title": {"runs": [{"text": "Listen again"}]}}},
                "contents": [{"musicTwoRowItemRenderer": {
                    "title": {"runs": [{"text": "Album A", "navigationEndpoint": {"browseEndpoint": {"browseId": "MPREabc", "browseEndpointContextSupportedConfigs": {"browseEndpointContextMusicConfig": {"pageType": "MUSIC_PAGE_TYPE_ALBUM"}}}}}]},
                    "subtitle": {"runs": [{"text": "Artist", "navigationEndpoint": {"browseEndpoint": {"browseId": "UC1"}}}, {"text": " • "}, {"text": "2024"}]}
                }}]
            }}
        ]);
        let sections = parse_mixed_content(Some(&rows));
        assert_eq!(sections.len(), 1);
        assert_eq!(sections[0].title.as_deref(), Some("Listen again"));
        assert_eq!(sections[0].items.len(), 1);
        assert_eq!(sections[0].items[0].title.as_deref(), Some("Album A"));
        assert_eq!(sections[0].items[0].result_type.as_deref(), Some("album"));
    }

    #[test]
    fn song_menu_extracts_in_library_and_feedback_tokens() {
        let data = serde_json::json!({"menu": {"menuRenderer": {"items": [{
            "toggleMenuServiceItemRenderer": {
                "defaultIcon": {"iconType": "BOOKMARK_BORDER"},
                "isToggled": true,
                "defaultServiceEndpoint": {"feedbackEndpoint": {"feedbackToken": "add-tok"}},
                "toggledServiceEndpoint": {"feedbackEndpoint": {"feedbackToken": "remove-tok"}}
            }
        }]}}});
        let menu = parse_song_menu(&data);
        assert_eq!(menu.in_library, Some(true));
        assert_eq!(menu.feedback_tokens.get("add").map(String::as_str), Some("add-tok"));
        assert_eq!(menu.feedback_tokens.get("remove").map(String::as_str), Some("remove-tok"));
    }

    #[test]
    fn parse_album_plain_text_artist_and_subtitle() {
        // New Releases card: EP • 菜小花 with no navigationEndpoint on the artist run.
        let data = serde_json::json!({"musicTwoRowItemRenderer": {
            "title": {"runs": [{"text": "Can't Give Up", "navigationEndpoint": {"browseEndpoint": {"browseId": "MPREb_5N2bMIpmdhe"}}}]},
            "subtitle": {"runs": [{"text": "EP"}, {"text": " • "}, {"text": "菜小花"}]}
        }});
        let item = parse_album(&data);
        assert_eq!(item.artists.iter().map(|a| a.name.as_str()).collect::<Vec<_>>(), vec!["菜小花"]);
        assert_eq!(item.subtitle.as_deref(), Some("EP • 菜小花"));
        let v = serde_json::to_value(&item).unwrap();
        assert_eq!(v["browseId"].as_str(), Some("MPREb_5N2bMIpmdhe"));
        assert_eq!(v["artists"][0]["name"].as_str(), Some("菜小花"));
    }

    #[test]
    fn parse_album_linked_artists_win_over_plain_text() {
        let data = serde_json::json!({
            "title": {"runs": [{"text": "Album A"}]},
            "subtitle": {"runs": [
                {"text": "Album"}, {"text": " • "},
                {"text": "Artist A", "navigationEndpoint": {"browseEndpoint": {"browseId": "UC1"}}},
                {"text": " & "},
                {"text": "Artist B", "navigationEndpoint": {"browseEndpoint": {"browseId": "UC2"}}}
            ]}
        });
        let item = parse_album(&data);
        assert_eq!(item.artists.iter().map(|a| a.name.as_str()).collect::<Vec<_>>(), vec!["Artist A", "Artist B"]);
        assert_eq!(item.artists[0].id.as_deref(), Some("UC1"));
    }

    #[test]
    fn parse_single_extracts_artist_and_subtitle() {
        let data = serde_json::json!({"musicTwoRowItemRenderer": {
            "title": {"runs": [{"text": "Single A"}]},
            "subtitle": {"runs": [{"text": "Single"}, {"text": " • "}, {"text": "菜小花"}]}
        }});
        let item = parse_single(&data);
        assert_eq!(item.artists.iter().map(|a| a.name.as_str()).collect::<Vec<_>>(), vec!["菜小花"]);
        assert_eq!(item.subtitle.as_deref(), Some("Single • 菜小花"));
        assert_eq!(item.type_name.as_deref(), Some("Single"));
    }

    #[test]
    fn album_header_artists_prefers_strapline_then_fallback() {
        // Can't Give Up header: subtitle is EP • 2026, artist is in straplineTextOne.
        let header = serde_json::json!({
            "subtitle": {"runs": [{"text": "EP"}, {"text": " • "}, {"text": "2026"}]},
            "straplineTextOne": {"runs": [{"text": "菜小花", "navigationEndpoint": {"browseEndpoint": {"browseId": "UCdQxaeA6_xiNXD5zYgbbDsA"}}}]}
        });
        let artists = album_header_artists(&header, &[]);
        assert_eq!(artists.len(), 1);
        assert_eq!(artists[0].name, "菜小花");
        assert_eq!(artists[0].id.as_deref(), Some("UCdQxaeA6_xiNXD5zYgbbDsA"));

        let fallback = vec![IdName { name: "Sub Artist".into(), id: None }];
        let bare = serde_json::json!({"subtitle": {"runs": [{"text": "EP"}]}});
        assert_eq!(album_header_artists(&bare, &fallback), fallback);
    }
}
