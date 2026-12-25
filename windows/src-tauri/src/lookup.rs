use std::collections::{HashMap, HashSet};
use std::path::Path;
use std::sync::Arc;
use std::time::{Duration, Instant};

use once_cell::sync::Lazy;
use regex::Regex;
use reqwest::Client;
use serde::Deserialize;
use tokio::sync::Mutex;

use crate::audio::{build_artwork_payload, extract_year, normalize_image_for_embedding};
use crate::models::{
    ArtworkPayload, AudioMetadata, AutoTagOptions, CoverArtOption, LookupTrackInput,
    SearchCandidate, TrackLookupResult,
};

static HTTP_CLIENT: Lazy<Client> = Lazy::new(|| {
    Client::builder()
        .timeout(Duration::from_secs(15))
        .user_agent("TagCraft/1.0 (https://github.com/amboorg/TagCraft)")
        .build()
        .expect("Failed to create HTTP client")
});

static ARTWORK_CACHE: Lazy<Mutex<HashMap<String, ArtworkPayload>>> =
    Lazy::new(|| Mutex::new(HashMap::new()));

static MB_RATE_LIMIT: Lazy<Mutex<Instant>> =
    Lazy::new(|| Mutex::new(Instant::now() - Duration::from_secs(5)));

static JUNK_REGEXES: Lazy<Vec<Regex>> = Lazy::new(|| {
    let patterns = [
        r"(?i)\[\s*\d{2,4}\s*k(?:bps)?\s*\]",
        r"(?i)\(\s*\d{2,4}\s*k(?:bps)?\s*\)",
        r"(?i)\[\s*(?:flac|mp3|wav|alac|aac|ogg|hq|hd|lossless|web|cd|vinyl|24bit|16bit)[^\]]*\]",
        r"(?i)\(\s*(?:official\s*(?:music\s*)?video|official\s*audio|lyric\s*video|lyrics|hq|hd|audio|video|visualizer|full\s*version)\s*\)",
        r"(?i)\[\s*(?:official\s*(?:music\s*)?video|official\s*audio|lyric\s*video|lyrics|hq|hd)\s*\]",
        r"(?i)(?:https?://)?(?:www\.)?[a-z0-9\-]+\.(?:net|com|ru|org|me|cc|fm|mp3|club|info)\b",
        r"(?i)\b(?:zaycev|mp3party|muzofond|drivemusic|hitmo|kissvk|mp3uk|sefon|lightaudio|pesni)\b",
        r"\(\s*\)",
        r"\[\s*\]",
    ];
    patterns
        .iter()
        .filter_map(|p| Regex::new(p).ok())
        .collect()
});

static LEADING_TRACK_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"^(?:(?:\d{1,2}-)?(\d{1,3}))(?:\s*[\.\-\)_]\s*|\s+)(.+)$").unwrap());

static PAREN_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"[\(\[].*?[\)\]]").unwrap());
static FEAT_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"(?i)\b(?:feat|ft|featuring|prod|with)\.?\b.*").unwrap());
static NON_ALNUM_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"[^\p{L}\p{N}\s]").unwrap());
static MULTISPACE_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"\s{2,}").unwrap());
static FOLDER_YEAR_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"(?:\(|\[|^)\s*((?:19|20)\d{2})\s*(?:\)|\]|\s*[\-\.]\s*)").unwrap());

#[derive(Debug, Clone)]
pub struct ParsedTrackQuery {
    pub artist: String,
    pub title: String,
    pub album_hint: String,
}

impl ParsedTrackQuery {
    pub fn search_query(&self) -> String {
        [self.artist.trim(), self.title.trim()]
            .iter()
            .filter(|s| !s.is_empty())
            .copied()
            .collect::<Vec<_>>()
            .join(" ")
    }

    pub fn contains_cyrillic(&self) -> bool {
        self.artist
            .chars()
            .chain(self.title.chars())
            .chain(self.album_hint.chars())
            .any(|c| ('\u{0400}'..='\u{04FF}').contains(&c))
    }
}

pub fn clean_string(input: &str) -> String {
    let mut text = input.replace('_', " ");
    for re in JUNK_REGEXES.iter() {
        text = re.replace_all(&text, " ").to_string();
    }
    text = MULTISPACE_RE.replace_all(&text, " ").to_string();
    text.trim_matches(|c: char| c.is_whitespace() || matches!(c, '-' | '–' | '—' | '_' | '.'))
        .to_string()
}

pub fn split_artist_title(text: &str) -> Option<(String, String)> {
    for sep in [" - ", " – ", " — ", " _ "] {
        if let Some(idx) = text.find(sep) {
            let left = text[..idx].trim();
            let right = text[(idx + sep.len())..].trim();
            if !left.is_empty() && !right.is_empty() && left.parse::<u32>().is_err() {
                return Some((left.to_string(), right.to_string()));
            }
        }
    }
    None
}

pub fn parse_filename(raw_name: &str) -> (String, String) {
    let mut name = clean_string(raw_name);
    if let Some(caps) = LEADING_TRACK_RE.captures(&name.clone()) {
        if let (Some(num_m), Some(rem_m)) = (caps.get(1), caps.get(2)) {
            if let Ok(n) = num_m.as_str().parse::<u32>() {
                let rem = rem_m.as_str().trim();
                if (1..=199).contains(&n) && !rem.is_empty() {
                    name = rem.to_string();
                }
            }
        }
    }
    if let Some((a, t)) = split_artist_title(&name) {
        (a, t)
    } else {
        (String::new(), name)
    }
}

fn parse_parent_folder(path_str: &str) -> (String, String) {
    let generic = [
        "music", "downloads", "desktop", "documents", "songs", "tracks", "audio", "mp3", "flac",
        "new folder", "новая папка", "музыка", "загрузки", "рабочий стол", "треки", "песни",
        "альбомы", "сборник", "разное", "various", "unknown", "inbox", "tmp", "temp",
    ];
    let p = Path::new(path_str);
    let parent = p
        .parent()
        .and_then(|d| d.file_name())
        .map(|s| clean_string(&s.to_string_lossy()))
        .unwrap_or_default();
    if parent.is_empty() || generic.contains(&parent.to_lowercase().as_str()) {
        return (String::new(), String::new());
    }
    let folder = FOLDER_YEAR_RE
        .replace_all(&parent, " ")
        .trim_matches(|c: char| c.is_whitespace() || matches!(c, '-' | '–' | '—' | '.'))
        .to_string();
    if let Some((a, alb)) = split_artist_title(&folder) {
        return (a, alb);
    }
    let grand = p
        .parent()
        .and_then(|d| d.parent())
        .and_then(|d| d.file_name())
        .map(|s| clean_string(&s.to_string_lossy()))
        .unwrap_or_default();
    let artist = if !grand.is_empty() && !generic.contains(&grand.to_lowercase().as_str()) {
        grand
    } else {
        String::new()
    };
    (artist, folder)
}

pub fn extract_query(input: &LookupTrackInput) -> ParsedTrackQuery {
    if let Some(custom) = &input.custom_query {
        let trimmed = custom.trim();
        if !trimmed.is_empty() {
            if let Some((a, t)) = split_artist_title(trimmed) {
                return ParsedTrackQuery {
                    artist: a,
                    title: t,
                    album_hint: String::new(),
                };
            }
            return ParsedTrackQuery {
                artist: String::new(),
                title: trimmed.to_string(),
                album_hint: String::new(),
            };
        }
    }

    let tag_artist = clean_string(&input.current.artist);
    let tag_title = clean_string(&input.current.title);
    let tag_album = clean_string(&input.current.album);
    let (file_artist, file_title) = parse_filename(&input.file_base_name);
    let (folder_artist, folder_album) = parse_parent_folder(&input.path);

    let mut artist = if !tag_artist.is_empty() {
        tag_artist
    } else {
        file_artist
    };
    let mut title = if !tag_title.is_empty() {
        tag_title
    } else {
        file_title
    };
    let album_hint = if !tag_album.is_empty() {
        tag_album
    } else {
        folder_album
    };

    if artist.is_empty() {
        if let Some((a, t)) = split_artist_title(&title) {
            artist = a;
            title = t;
        }
    }
    if artist.is_empty() && !folder_artist.is_empty() {
        artist = folder_artist;
    }
    if title.is_empty() {
        title = clean_string(&input.file_base_name);
    }

    ParsedTrackQuery {
        artist,
        title,
        album_hint,
    }
}

pub fn normalize_for_match(input: &str) -> String {
    let mut s = input.to_lowercase().replace('ё', "е");
    s = PAREN_RE.replace_all(&s, " ").to_string();
    s = FEAT_RE.replace_all(&s, " ").to_string();
    s = NON_ALNUM_RE.replace_all(&s, " ").to_string();
    s = MULTISPACE_RE.replace_all(&s, " ").to_string();
    s.trim().to_string()
}

fn levenshtein_ratio(a: &str, b: &str) -> f64 {
    let ac: Vec<char> = a.chars().collect();
    let bc: Vec<char> = b.chars().collect();
    let n = ac.len();
    let m = bc.len();
    if n == 0 || m == 0 || n > 120 || m > 120 {
        return 0.0;
    }
    let mut prev: Vec<usize> = (0..=m).collect();
    let mut curr = vec![0usize; m + 1];
    for i in 1..=n {
        curr[0] = i;
        for j in 1..=m {
            let cost = if ac[i - 1] == bc[j - 1] { 0 } else { 1 };
            curr[j] = (prev[j] + 1).min(curr[j - 1] + 1).min(prev[j - 1] + cost);
        }
        std::mem::swap(&mut prev, &mut curr);
    }
    1.0 - (prev[m] as f64 / n.max(m) as f64)
}

pub fn string_similarity(a: &str, b: &str) -> f64 {
    let na = normalize_for_match(a);
    let nb = normalize_for_match(b);
    if na.is_empty() || nb.is_empty() {
        return 0.0;
    }
    if na == nb {
        return 1.0;
    }
    if na.contains(&nb) || nb.contains(&na) {
        let ratio = na.chars().count().min(nb.chars().count()) as f64
            / na.chars().count().max(nb.chars().count()) as f64;
        return 0.72 + 0.25 * ratio;
    }
    let ta: HashSet<&str> = na.split_whitespace().collect();
    let tb: HashSet<&str> = nb.split_whitespace().collect();
    let inter = ta.intersection(&tb).count() as f64;
    let union = ta.union(&tb).count() as f64;
    let jaccard = if union > 0.0 { inter / union } else { 0.0 };
    let lev = levenshtein_ratio(&na, &nb);
    (jaccard * 0.65 + lev * 0.35).max(lev * 0.9)
}

pub fn score_candidate(
    cand: &SearchCandidate,
    query: &ParsedTrackQuery,
    track_duration: f64,
) -> f64 {
    let title_sim = string_similarity(&query.title, &cand.metadata.title);
    let artist_sim = if !query.artist.is_empty() {
        string_similarity(&query.artist, &cand.metadata.artist)
    } else {
        let qn = normalize_for_match(&query.title);
        let an = normalize_for_match(&cand.metadata.artist);
        if !an.is_empty() && qn.contains(&an) {
            0.85
        } else {
            0.55
        }
    };

    let mut score = if !query.artist.is_empty() {
        title_sim * 0.52 + artist_sim * 0.36
    } else {
        title_sim * 0.75 + artist_sim * 0.13
    };

    if track_duration > 10.0 {
        if let Some(cd) = cand.duration {
            if cd > 10.0 {
                let diff = (track_duration - cd).abs();
                if diff <= 2.5 {
                    score += 0.12;
                } else if diff <= 6.0 {
                    score += 0.08;
                } else if diff <= 14.0 {
                    score += 0.03;
                } else if diff > 35.0 {
                    score -= 0.18;
                } else if diff > 20.0 {
                    score -= 0.08;
                }
            }
        } else {
            score += 0.04;
        }
    } else {
        score += 0.04;
    }

    if !query.album_hint.is_empty() && !cand.metadata.album.is_empty() {
        let alb_sim = string_similarity(&query.album_hint, &cand.metadata.album);
        if alb_sim > 0.75 {
            score += 0.09;
        } else if alb_sim > 0.45 {
            score += 0.04;
        }
    }

    if cand.artwork_url.is_some() {
        score += 0.02;
    }

    let q_lower = format!("{} {} {}", query.title, query.artist, query.album_hint).to_lowercase();
    let c_lower = format!(
        "{} {} {}",
        cand.metadata.title, cand.metadata.album, cand.metadata.artist
    )
    .to_lowercase();

    if cand.is_compilation && !q_lower.contains("hits") && !q_lower.contains("compilation") {
        score -= 0.10;
    }

    let bad_words = [
        "karaoke",
        "tribute",
        "ringtone",
        "8-bit",
        "lullaby",
        "made famous by",
        "originally performed by",
        "instrumental version",
        "cover version",
        "piano version",
        "workout",
        "top 100",
        "best of 20",
        "summer hits",
        "party hits",
        "greatest hits",
        "compilation",
        "club hits",
        "mega mix",
        "tiktok",
        "sped up",
        "slowed + reverb",
    ];
    for w in bad_words {
        if c_lower.contains(w) && !q_lower.contains(w) {
            score -= 0.22;
            break;
        }
    }

    for tag in [
        "remix",
        "live",
        "acoustic",
        "instrumental",
        "acapella",
        "demo",
        "radio edit",
    ] {
        let in_q = q_lower.contains(tag);
        let in_c = c_lower.contains(tag);
        if in_c && !in_q {
            score -= 0.12;
        } else if in_q && in_c {
            score += 0.06;
        }
    }

    score.clamp(0.0, 1.0)
}

pub async fn fetch_artwork(url: &str) -> Option<ArtworkPayload> {
    {
        let cache = ARTWORK_CACHE.lock().await;
        if let Some(hit) = cache.get(url) {
            return Some(hit.clone());
        }
    }

    let resp = HTTP_CLIENT.get(url).send().await.ok()?;
    if !resp.status().is_success() {
        return None;
    }
    let bytes = resp.bytes().await.ok()?;
    if bytes.len() < 512 {
        return None;
    }
    let (norm, mime) =
        normalize_image_for_embedding(&bytes, 1200).unwrap_or_else(|_| (bytes.to_vec(), String::new()));
    let payload = build_artwork_payload(&norm, if mime.is_empty() { None } else { Some(&mime) })?;

    let mut cache = ARTWORK_CACHE.lock().await;
    cache.insert(url.to_string(), payload.clone());
    Some(payload)
}

async fn search_itunes(query: &ParsedTrackQuery, track_duration: f64) -> Vec<SearchCandidate> {
    let term = query.search_query();
    if term.is_empty() {
        return Vec::new();
    }
    let country = if query.contains_cyrillic() { "RU" } else { "US" };
    let mut results = fetch_itunes_tracks(&term, country, query, track_duration).await;
    if results.is_empty() && country == "RU" {
        results = fetch_itunes_tracks(&term, "US", query, track_duration).await;
    }
    results
}

async fn fetch_itunes_tracks(
    term: &str,
    country: &str,
    query: &ParsedTrackQuery,
    track_duration: f64,
) -> Vec<SearchCandidate> {
    let url = format!(
        "https://itunes.apple.com/search?term={}&media=music&entity=song&country={}&limit=10",
        urlencoding::encode(term),
        country
    );
    let Ok(resp) = HTTP_CLIENT.get(&url).send().await else {
        return Vec::new();
    };
    let Ok(decoded) = resp.json::<ITunesResponse>().await else {
        return Vec::new();
    };
    decoded
        .results
        .into_iter()
        .filter_map(|item| {
            let title = item.track_name?;
            if title.is_empty() {
                return None;
            }
            let mut meta = AudioMetadata::default();
            meta.title = title;
            meta.artist = item.artist_name.unwrap_or_default();
            meta.album = item.collection_name.clone().unwrap_or_default();
            meta.album_artist = item
                .collection_artist_name
                .clone()
                .unwrap_or_else(|| meta.artist.clone());
            meta.genre = item.primary_genre_name.unwrap_or_default();
            if let Some(d) = item.release_date {
                meta.year = extract_year(&d);
            }
            if let Some(n) = item.track_number {
                if n > 0 {
                    meta.track_number = n.to_string();
                }
            }
            if let Some(t) = item.track_count {
                if t > 0 {
                    meta.track_total = t.to_string();
                }
            }
            if let Some(d) = item.disc_number {
                if d > 0 {
                    meta.disc_number = d.to_string();
                }
            }
            if let Some(dt) = item.disc_count {
                if dt > 0 {
                    meta.disc_total = dt.to_string();
                }
            }
            let thumb = item
                .artwork_url_100
                .as_ref()
                .map(|s| s.replace("100x100bb", "300x300bb"));
            let hd = item
                .artwork_url_100
                .as_ref()
                .map(|s| s.replace("100x100bb", "1000x1000bb"));
            let is_comp = meta.album.to_lowercase().contains("various")
                || meta.album_artist.to_lowercase().contains("various");
            let mut cand = SearchCandidate {
                id: format!("itunes-{}", item.track_id.unwrap_or(0)),
                source: "iTunes".into(),
                metadata: meta,
                artwork_url: hd,
                thumbnail_url: thumb,
                duration: item.track_time_millis.map(|ms| ms as f64 / 1000.0),
                score: 0.0,
                release_id: item.collection_id.map(|id| id.to_string()),
                is_compilation: is_comp,
            };
            cand.score = score_candidate(&cand, query, track_duration);
            Some(cand)
        })
        .collect()
}

async fn search_deezer(query: &ParsedTrackQuery, track_duration: f64) -> Vec<SearchCandidate> {
    let q = if !query.artist.is_empty() && !query.title.is_empty() {
        format!("artist:\"{}\" track:\"{}\"", query.artist, query.title)
    } else {
        query.search_query()
    };
    if q.is_empty() {
        return Vec::new();
    }
    let mut results = fetch_deezer_tracks(&q, query, track_duration).await;
    if results.is_empty() && !query.artist.is_empty() {
        results = fetch_deezer_tracks(&query.search_query(), query, track_duration).await;
    }
    results
}

async fn fetch_deezer_tracks(
    q: &str,
    query: &ParsedTrackQuery,
    track_duration: f64,
) -> Vec<SearchCandidate> {
    let url = format!(
        "https://api.deezer.com/search?q={}&limit=10",
        urlencoding::encode(q)
    );
    let Ok(resp) = HTTP_CLIENT.get(&url).send().await else {
        return Vec::new();
    };
    let Ok(decoded) = resp.json::<DeezerSearchResponse>().await else {
        return Vec::new();
    };
    decoded
        .data
        .into_iter()
        .filter(|i| !i.title.is_empty())
        .map(|item| {
            let mut meta = AudioMetadata::default();
            meta.title = item.title;
            meta.artist = item.artist.as_ref().map(|a| a.name.clone()).unwrap_or_default();
            meta.album = item.album.as_ref().map(|a| a.title.clone()).unwrap_or_default();
            meta.album_artist = meta.artist.clone();
            if let Some(p) = item.track_position {
                if p > 0 {
                    meta.track_number = p.to_string();
                }
            }
            if let Some(d) = item.disk_number {
                if d > 0 {
                    meta.disc_number = d.to_string();
                }
            }
            if let Some(b) = item.bpm {
                if b > 0.0 {
                    meta.bpm = (b.round() as u32).to_string();
                }
            }
            if let Some(isrc) = item.isrc {
                meta.isrc = isrc;
            }
            let hd = item.album.as_ref().and_then(|a| {
                a.cover_xl
                    .clone()
                    .or_else(|| a.cover_big.clone())
                    .or_else(|| a.cover_medium.clone())
            });
            let thumb = item
                .album
                .as_ref()
                .and_then(|a| a.cover_medium.clone().or_else(|| a.cover_big.clone()));
            let is_comp = meta.album.to_lowercase().contains("various");
            let mut cand = SearchCandidate {
                id: format!("deezer-{}", item.id),
                source: "Deezer".into(),
                metadata: meta,
                artwork_url: hd,
                thumbnail_url: thumb,
                duration: item.duration.map(|d| d as f64),
                score: 0.0,
                release_id: item.album.map(|a| a.id.to_string()),
                is_compilation: is_comp,
            };
            cand.score = score_candidate(&cand, query, track_duration);
            cand
        })
        .collect()
}

async fn enrich_deezer(meta: &mut AudioMetadata, track_id: &str, album_id: Option<&str>) {
    let num_id = track_id.trim_start_matches("deezer-");
    let track_url = format!("https://api.deezer.com/track/{}", num_id);
    if let Ok(resp) = HTTP_CLIENT.get(&track_url).send().await {
        if let Ok(detail) = resp.json::<DeezerTrackDetail>().await {
            if meta.year.is_empty() {
                if let Some(r) = detail.release_date {
                    meta.year = extract_year(&r);
                }
            }
            if meta.bpm.is_empty() {
                if let Some(b) = detail.bpm {
                    if b > 0.0 {
                        meta.bpm = (b.round() as u32).to_string();
                    }
                }
            }
            if meta.track_number.is_empty() {
                if let Some(p) = detail.track_position {
                    if p > 0 {
                        meta.track_number = p.to_string();
                    }
                }
            }
        }
    }
    if let Some(alb_id) = album_id {
        let alb_url = format!("https://api.deezer.com/album/{}", alb_id);
        if let Ok(resp) = HTTP_CLIENT.get(&alb_url).send().await {
            if let Ok(alb) = resp.json::<DeezerAlbumDetail>().await {
                if meta.year.is_empty() {
                    if let Some(r) = alb.release_date {
                        meta.year = extract_year(&r);
                    }
                }
                if meta.track_total.is_empty() {
                    if let Some(nb) = alb.nb_tracks {
                        if nb > 0 {
                            meta.track_total = nb.to_string();
                        }
                    }
                }
                if meta.genre.is_empty() {
                    if let Some(g) = alb.genres.and_then(|w| w.data.into_iter().next()) {
                        meta.genre = g.name;
                    }
                }
            }
        }
    }
}

async fn search_musicbrainz(query: &ParsedTrackQuery, track_duration: f64) -> Vec<SearchCandidate> {
    if query.search_query().is_empty() {
        return Vec::new();
    }
    {
        let mut last = MB_RATE_LIMIT.lock().await;
        let elapsed = last.elapsed();
        let min_gap = Duration::from_millis(1050);
        if elapsed < min_gap {
            tokio::time::sleep(min_gap - elapsed).await;
        }
        *last = Instant::now();
    }

    let lucene = if !query.artist.is_empty() && !query.title.is_empty() {
        format!(
            "recording:\"{}\" AND artist:\"{}\"",
            query.title.replace('"', ""),
            query.artist.replace('"', "")
        )
    } else {
        query.search_query()
    };

    let url = format!(
        "https://musicbrainz.org/ws/2/recording/?query={}&fmt=json&limit=6",
        urlencoding::encode(&lucene)
    );
    let Ok(resp) = HTTP_CLIENT.get(&url).send().await else {
        return Vec::new();
    };
    let Ok(decoded) = resp.json::<MBResponse>().await else {
        return Vec::new();
    };

    decoded
        .recordings
        .into_iter()
        .map(|rec| {
            let mut meta = AudioMetadata::default();
            meta.title = rec.title;
            meta.artist = rec
                .artist_credit
                .unwrap_or_default()
                .into_iter()
                .map(|c| {
                    let n = c
                        .name
                        .or_else(|| c.artist.map(|a| a.name))
                        .unwrap_or_default();
                    let j = c.joinphrase.unwrap_or_default();
                    format!("{}{}", n, j)
                })
                .collect::<String>();

            let release = rec
                .releases
                .as_ref()
                .and_then(|rs| rs.iter().find(|r| r.status.as_deref() == Some("Official")))
                .or_else(|| rec.releases.as_ref().and_then(|rs| rs.first()));

            if let Some(rel) = release {
                meta.album = rel.title.clone().unwrap_or_default();
                meta.album_artist = meta.artist.clone();
                if let Some(d) = rel.date.as_ref().or(rec.first_release_date.as_ref()) {
                    meta.year = extract_year(d);
                }
                if let Some(m) = rel.media.as_ref().and_then(|ms| ms.first()) {
                    if let Some(cnt) = m.track_count {
                        if cnt > 0 {
                            meta.track_total = cnt.to_string();
                        }
                    }
                    if let Some(num) = m
                        .track
                        .as_ref()
                        .and_then(|ts| ts.first())
                        .and_then(|t| t.number.clone())
                    {
                        meta.track_number = num;
                    }
                }
            }
            if let Some(top_tag) = rec
                .tags
                .unwrap_or_default()
                .into_iter()
                .max_by_key(|t| t.count.unwrap_or(0))
            {
                meta.genre = capitalize_first(&top_tag.name.unwrap_or_default());
            }

            let caa = release.map(|r| format!("https://coverartarchive.org/release/{}/front-500", r.id));
            let mut cand = SearchCandidate {
                id: format!("mb-{}", rec.id),
                source: "MusicBrainz".into(),
                metadata: meta,
                artwork_url: caa.clone(),
                thumbnail_url: caa,
                duration: rec.length.map(|ms| ms as f64 / 1000.0),
                score: 0.0,
                release_id: release.map(|r| r.id.clone()),
                is_compilation: false,
            };
            cand.score = score_candidate(&cand, query, track_duration);
            cand
        })
        .collect()
}

fn capitalize_first(s: &str) -> String {
    let mut c = s.chars();
    match c.next() {
        None => String::new(),
        Some(f) => f.to_uppercase().collect::<String>() + c.as_str(),
    }
}

pub async fn build_enriched_metadata(
    best: &SearchCandidate,
    all_candidates: &[SearchCandidate],
    fetch_art: bool,
) -> AudioMetadata {
    let mut meta = best.metadata.clone();

    for alt in all_candidates {
        if alt.id == best.id || alt.score < best.score - 0.12 {
            continue;
        }
        if meta.year.is_empty() && !alt.metadata.year.is_empty() {
            meta.year = alt.metadata.year.clone();
        }
        if meta.genre.is_empty() && !alt.metadata.genre.is_empty() {
            meta.genre = alt.metadata.genre.clone();
        }
        if meta.bpm.is_empty() && !alt.metadata.bpm.is_empty() {
            meta.bpm = alt.metadata.bpm.clone();
        }
        if meta.isrc.is_empty() && !alt.metadata.isrc.is_empty() {
            meta.isrc = alt.metadata.isrc.clone();
        }
        if meta.track_number.is_empty() && !alt.metadata.track_number.is_empty() {
            meta.track_number = alt.metadata.track_number.clone();
        }
        if meta.track_total.is_empty() && !alt.metadata.track_total.is_empty() {
            meta.track_total = alt.metadata.track_total.clone();
        }
        if meta.album_artist.is_empty() && !alt.metadata.album_artist.is_empty() {
            meta.album_artist = alt.metadata.album_artist.clone();
        }
    }

    if best.source == "Deezer"
        && (meta.year.is_empty() || meta.genre.is_empty() || meta.bpm.is_empty())
    {
        enrich_deezer(&mut meta, &best.id, best.release_id.as_deref()).await;
    }

    if fetch_art {
        let mut urls: Vec<String> = Vec::new();
        if let Some(u) = &best.artwork_url {
            urls.push(u.clone());
        }
        for c in all_candidates {
            if let Some(u) = &c.artwork_url {
                if !urls.contains(u) {
                    urls.push(u.clone());
                }
            }
        }
        for u in urls {
            if let Some(art) = fetch_artwork(&u).await {
                meta.artwork = Some(art);
                break;
            }
        }
    }

    meta
}

pub async fn lookup_single(
    input: LookupTrackInput,
    options: Arc<AutoTagOptions>,
) -> TrackLookupResult {
    let query = extract_query(&input);
    if query.search_query().is_empty() {
        return TrackLookupResult {
            track_id: input.id,
            best_candidate: None,
            all_candidates: Vec::new(),
            enriched_metadata: None,
            error_message: Some("Not enough data to search".into()),
        };
    }

    let (itunes_res, deezer_res) = tokio::join!(
        async {
            if options.use_itunes {
                search_itunes(&query, input.duration).await
            } else {
                Vec::new()
            }
        },
        async {
            if options.use_deezer {
                search_deezer(&query, input.duration).await
            } else {
                Vec::new()
            }
        }
    );

    let mut all = Vec::with_capacity(itunes_res.len() + deezer_res.len());
    all.extend(itunes_res);
    all.extend(deezer_res);
    all.sort_by(|a, b| b.score.partial_cmp(&a.score).unwrap_or(std::cmp::Ordering::Equal));

    let top_score = all.first().map(|c| c.score).unwrap_or(0.0);
    if options.use_musicbrainz_fallback && top_score < 0.72 {
        let mb = search_musicbrainz(&query, input.duration).await;
        all.extend(mb);
        all.sort_by(|a, b| b.score.partial_cmp(&a.score).unwrap_or(std::cmp::Ordering::Equal));
    }

    let mut seen = HashSet::new();
    let mut deduped = Vec::new();
    for c in all {
        let key = format!(
            "{}|{}|{}|{}",
            normalize_for_match(&c.metadata.artist),
            normalize_for_match(&c.metadata.title),
            normalize_for_match(&c.metadata.album),
            c.source
        );
        if seen.insert(key) {
            deduped.push(c);
            if deduped.len() >= 8 {
                break;
            }
        }
    }

    let Some(best) = deduped.first().cloned() else {
        return TrackLookupResult {
            track_id: input.id,
            best_candidate: None,
            all_candidates: deduped,
            enriched_metadata: None,
            error_message: None,
        };
    };

    if best.score < options.minimum_confidence {
        return TrackLookupResult {
            track_id: input.id,
            best_candidate: None,
            all_candidates: deduped,
            enriched_metadata: None,
            error_message: None,
        };
    }

    let enriched = build_enriched_metadata(&best, &deduped, options.fetch_artwork).await;
    TrackLookupResult {
        track_id: input.id,
        best_candidate: Some(best),
        all_candidates: deduped,
        enriched_metadata: Some(enriched),
        error_message: None,
    }
}

pub async fn search_cover_gallery(query: &str) -> Vec<CoverArtOption> {
    let q = query.trim();
    if q.is_empty() {
        return Vec::new();
    }
    let (it, dz) = tokio::join!(fetch_itunes_albums(q), fetch_deezer_albums(q));
    let mut seen = HashSet::new();
    let mut out = Vec::new();
    for item in it.into_iter().chain(dz.into_iter()) {
        if seen.insert(item.full_res_url.clone()) {
            out.push(item);
        }
    }
    out
}

async fn fetch_itunes_albums(term: &str) -> Vec<CoverArtOption> {
    let url = format!(
        "https://itunes.apple.com/search?term={}&media=music&entity=album&limit=12",
        urlencoding::encode(term)
    );
    let Ok(resp) = HTTP_CLIENT.get(&url).send().await else {
        return Vec::new();
    };
    let Ok(decoded) = resp.json::<ITunesResponse>().await else {
        return Vec::new();
    };
    decoded
        .results
        .into_iter()
        .filter_map(|item| {
            let raw = item.artwork_url_100?;
            Some(CoverArtOption {
                id: format!("itunes-alb-{}", item.collection_id.unwrap_or(0)),
                source: "iTunes".into(),
                title: item.collection_name.unwrap_or_else(|| "Album".into()),
                subtitle: item.artist_name.unwrap_or_default(),
                thumbnail_url: raw.replace("100x100bb", "300x300bb"),
                full_res_url: raw.replace("100x100bb", "1200x1200bb"),
            })
        })
        .collect()
}

async fn fetch_deezer_albums(term: &str) -> Vec<CoverArtOption> {
    let url = format!(
        "https://api.deezer.com/search/album?q={}&limit=12",
        urlencoding::encode(term)
    );
    let Ok(resp) = HTTP_CLIENT.get(&url).send().await else {
        return Vec::new();
    };
    let Ok(decoded) = resp.json::<DeezerAlbumSearchResponse>().await else {
        return Vec::new();
    };
    decoded
        .data
        .into_iter()
        .filter_map(|item| {
            let thumb = item.cover_medium.or_else(|| item.cover_big.clone())?;
            let hd = item.cover_xl.or(item.cover_big).unwrap_or_else(|| thumb.clone());
            Some(CoverArtOption {
                id: format!("deezer-alb-{}", item.id),
                source: "Deezer".into(),
                title: item.title,
                subtitle: item.artist.map(|a| a.name).unwrap_or_default(),
                thumbnail_url: thumb,
                full_res_url: hd,
            })
        })
        .collect()
}

// --- DTOs ---

#[derive(Deserialize)]
struct ITunesResponse {
    results: Vec<ITunesItem>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ITunesItem {
    track_id: Option<i64>,
    collection_id: Option<i64>,
    track_name: Option<String>,
    artist_name: Option<String>,
    collection_name: Option<String>,
    collection_artist_name: Option<String>,
    primary_genre_name: Option<String>,
    release_date: Option<String>,
    track_number: Option<u32>,
    track_count: Option<u32>,
    disc_number: Option<u32>,
    disc_count: Option<u32>,
    track_time_millis: Option<u64>,
    artwork_url_100: Option<String>,
}

#[derive(Deserialize)]
struct DeezerSearchResponse {
    data: Vec<DeezerTrackItem>,
}

#[derive(Deserialize)]
struct DeezerTrackItem {
    id: i64,
    title: String,
    duration: Option<u64>,
    track_position: Option<u32>,
    disk_number: Option<u32>,
    bpm: Option<f64>,
    isrc: Option<String>,
    artist: Option<DeezerArtist>,
    album: Option<DeezerAlbum>,
}

#[derive(Deserialize)]
struct DeezerArtist {
    name: String,
}

#[derive(Deserialize)]
struct DeezerAlbum {
    id: i64,
    title: String,
    cover_medium: Option<String>,
    cover_big: Option<String>,
    cover_xl: Option<String>,
}

#[derive(Deserialize)]
struct DeezerTrackDetail {
    release_date: Option<String>,
    bpm: Option<f64>,
    track_position: Option<u32>,
}

#[derive(Deserialize)]
struct DeezerAlbumDetail {
    release_date: Option<String>,
    nb_tracks: Option<u32>,
    genres: Option<DeezerGenresWrapper>,
}

#[derive(Deserialize)]
struct DeezerGenresWrapper {
    data: Vec<DeezerGenreItem>,
}

#[derive(Deserialize)]
struct DeezerGenreItem {
    name: String,
}

#[derive(Deserialize)]
struct DeezerAlbumSearchResponse {
    data: Vec<DeezerAlbumSearchItem>,
}

#[derive(Deserialize)]
struct DeezerAlbumSearchItem {
    id: i64,
    title: String,
    cover_medium: Option<String>,
    cover_big: Option<String>,
    cover_xl: Option<String>,
    artist: Option<DeezerArtist>,
}

#[derive(Deserialize)]
struct MBResponse {
    recordings: Vec<MBRecording>,
}

#[derive(Deserialize)]
struct MBRecording {
    id: String,
    title: String,
    length: Option<u64>,
    #[serde(rename = "first-release-date")]
    first_release_date: Option<String>,
    #[serde(rename = "artist-credit")]
    artist_credit: Option<Vec<MBArtistCredit>>,
    releases: Option<Vec<MBRelease>>,
    tags: Option<Vec<MBTag>>,
}

#[derive(Deserialize)]
struct MBArtistCredit {
    name: Option<String>,
    joinphrase: Option<String>,
    artist: Option<MBArtist>,
}

#[derive(Deserialize)]
struct MBArtist {
    name: String,
}

#[derive(Deserialize)]
struct MBRelease {
    id: String,
    title: Option<String>,
    status: Option<String>,
    date: Option<String>,
    media: Option<Vec<MBMedia>>,
}

#[derive(Deserialize)]
struct MBMedia {
    #[serde(rename = "track-count")]
    track_count: Option<u32>,
    track: Option<Vec<MBTrackNum>>,
}

#[derive(Deserialize)]
struct MBTrackNum {
    number: Option<String>,
}

#[derive(Deserialize)]
struct MBTag {
    count: Option<i64>,
    name: Option<String>,
}
