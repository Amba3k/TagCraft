use std::collections::hash_map::DefaultHasher;
use std::fs;
use std::hash::{Hash, Hasher};
use std::io::Cursor;
use std::path::{Path, PathBuf};

use base64::engine::general_purpose::STANDARD as BASE64;
use base64::Engine;
use image::imageops::FilterType;
use image::ImageFormat;
use lofty::config::WriteOptions;
use lofty::file::{AudioFile, TaggedFileExt};
use lofty::picture::{MimeType, Picture, PictureType};
use lofty::probe::Probe;
use lofty::tag::{Accessor, ItemKey, Tag, TagExt, TagType};
use uuid::Uuid;
use walkdir::WalkDir;

use crate::models::{
    ArtworkPayload, AudioMetadata, AudioProperties, LoadedTrack, RenameTrackInput,
    RenameTrackOutcome, SaveTrackInput, SaveTrackOutcome,
};

const SUPPORTED_EXTS: &[&str] = &[
    "mp3", "flac", "m4a", "mp4", "m4b", "alac", "wav", "wave", "aif", "aiff", "aifc", "ogg", "oga",
    "opus",
];

pub fn is_supported_audio(path: &Path) -> bool {
    path.extension()
        .and_then(|e| e.to_str())
        .map(|e| SUPPORTED_EXTS.contains(&e.to_ascii_lowercase().as_str()))
        .unwrap_or(false)
}

pub fn format_label(path: &Path) -> String {
    match path
        .extension()
        .and_then(|e| e.to_str())
        .map(|e| e.to_ascii_lowercase())
        .as_deref()
    {
        Some("mp3") => "MP3".into(),
        Some("flac") => "FLAC".into(),
        Some("m4a" | "mp4" | "m4b" | "alac") => "M4A".into(),
        Some("wav" | "wave") => "WAV".into(),
        Some("aif" | "aiff" | "aifc") => "AIFF".into(),
        Some("ogg" | "oga") => "OGG".into(),
        Some("opus") => "OPUS".into(),
        Some(other) => other.to_uppercase(),
        None => "AUDIO".into(),
    }
}

pub fn collect_audio_paths(input_paths: &[String]) -> Vec<PathBuf> {
    let mut results = Vec::new();
    for raw in input_paths {
        let p = Path::new(raw);
        if !p.exists() {
            continue;
        }
        if p.is_dir() {
            let mut folder_files: Vec<PathBuf> = WalkDir::new(p)
                .into_iter()
                .filter_map(|e| e.ok())
                .filter(|e| e.file_type().is_file() && is_supported_audio(e.path()))
                .map(|e| e.into_path())
                .collect();
            folder_files.sort();
            results.extend(folder_files);
        } else if is_supported_audio(p) {
            results.push(p.to_path_buf());
        }
    }
    results
}

pub fn compute_hash(bytes: &[u8]) -> String {
    let mut hasher = DefaultHasher::new();
    bytes.hash(&mut hasher);
    format!("{:016x}", hasher.finish())
}

pub fn build_artwork_payload(raw: &[u8], hint_mime: Option<&str>) -> Option<ArtworkPayload> {
    if raw.len() < 32 {
        return None;
    }
    let (width, height) = image::load_from_memory(raw)
        .map(|img| (img.width(), img.height()))
        .unwrap_or((0, 0));

    let mime = hint_mime
        .filter(|m| !m.is_empty() && m.contains('/'))
        .map(|s| s.to_string())
        .unwrap_or_else(|| detect_mime(raw).to_string());

    let encoded = BASE64.encode(raw);
    let data_url = format!("data:{};base64,{}", mime, encoded);
    Some(ArtworkPayload {
        data_url,
        mime_type: mime,
        width,
        height,
        byte_size: raw.len(),
        content_hash: compute_hash(raw),
    })
}

pub fn normalize_image_for_embedding(raw: &[u8], max_dim: u32) -> Result<(Vec<u8>, String), String> {
    let img = image::load_from_memory(raw).map_err(|e| format!("Invalid image: {}", e))?;
    let detected = detect_mime(raw);
    let needs_convert = detected != "image/jpeg" && detected != "image/png";
    let needs_resize = img.width().max(img.height()) > max_dim && max_dim > 0;

    if !needs_convert && !needs_resize {
        return Ok((raw.to_vec(), detected.to_string()));
    }

    let resized = if needs_resize {
        img.resize(max_dim, max_dim, FilterType::Lanczos3)
    } else {
        img
    };

    let mut out = Cursor::new(Vec::new());
    resized
        .to_rgb8()
        .write_to(&mut out, ImageFormat::Jpeg)
        .map_err(|e| format!("Failed to encode JPEG: {}", e))?;
    Ok((out.into_inner(), "image/jpeg".to_string()))
}

pub fn detect_mime(bytes: &[u8]) -> &'static str {
    if bytes.len() >= 8 && bytes[0..4] == [0x89, 0x50, 0x4E, 0x47] {
        "image/png"
    } else if bytes.len() >= 3 && bytes[0..3] == [0xFF, 0xD8, 0xFF] {
        "image/jpeg"
    } else if bytes.len() >= 4 && bytes[0..4] == [0x52, 0x49, 0x46, 0x46] {
        "image/webp"
    } else {
        "image/jpeg"
    }
}

pub fn load_track(path: &Path) -> Result<LoadedTrack, String> {
    let file_size = fs::metadata(path).map(|m| m.len()).unwrap_or(0);
    let tagged_file = Probe::open(path)
        .map_err(|e| format!("Failed to open file: {}", e))?
        .read()
        .map_err(|e| format!("Failed to read tags: {}", e))?;

    let props = tagged_file.properties();
    let audio_props = AudioProperties {
        duration: props.duration().as_secs_f64(),
        bitrate_kbps: props.audio_bitrate().unwrap_or(0),
        sample_rate_hz: props.sample_rate().unwrap_or(0),
        channels: props.channels().unwrap_or(0),
        file_size_bytes: file_size,
    };

    let mut meta = AudioMetadata::default();
    if let Some(tag) = tagged_file
        .primary_tag()
        .or_else(|| tagged_file.first_tag())
    {
        meta.title = tag.title().map(|s| s.to_string()).unwrap_or_default();
        meta.artist = tag.artist().map(|s| s.to_string()).unwrap_or_default();
        meta.album = tag.album().map(|s| s.to_string()).unwrap_or_default();
        meta.genre = tag.genre().map(|s| s.to_string()).unwrap_or_default();
        meta.comment = tag.comment().map(|s| s.to_string()).unwrap_or_default();

        if let Some(y) = tag.year() {
            if y > 0 {
                meta.year = y.to_string();
            }
        }
        if meta.year.is_empty() {
            if let Some(date) = tag.get_string(&ItemKey::RecordingDate) {
                meta.year = extract_year(date);
            }
        }

        if let Some(n) = tag.track() {
            meta.track_number = n.to_string();
        }
        if let Some(t) = tag.track_total() {
            meta.track_total = t.to_string();
        }
        if let Some(d) = tag.disk() {
            meta.disc_number = d.to_string();
        }
        if let Some(dt) = tag.disk_total() {
            meta.disc_total = dt.to_string();
        }

        meta.album_artist = tag
            .get_string(&ItemKey::AlbumArtist)
            .unwrap_or_default()
            .to_string();
        meta.composer = tag
            .get_string(&ItemKey::Composer)
            .unwrap_or_default()
            .to_string();
        meta.bpm = tag
            .get_string(&ItemKey::Bpm)
            .or_else(|| tag.get_string(&ItemKey::IntegerBpm))
            .unwrap_or_default()
            .to_string();
        meta.isrc = tag
            .get_string(&ItemKey::Isrc)
            .unwrap_or_default()
            .to_string();

        // Pick FrontCover first, otherwise first picture
        let pic = tag
            .pictures()
            .iter()
            .find(|p| p.pic_type() == PictureType::CoverFront)
            .or_else(|| tag.pictures().first());

        if let Some(pic) = pic {
            let hint_mime = pic.mime_type().map(|m| m.as_str());
            meta.artwork = build_artwork_payload(pic.data(), hint_mime);
        }
    }

    let file_name = path
        .file_name()
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_default();
    let file_base_name = path
        .file_stem()
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_default();
    let parent_folder = path
        .parent()
        .and_then(|p| p.file_name())
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_default();

    Ok(LoadedTrack {
        id: Uuid::new_v4().to_string(),
        path: path.to_string_lossy().to_string(),
        file_name,
        file_base_name,
        parent_folder,
        format: format_label(path),
        properties: audio_props,
        metadata: meta,
    })
}

pub fn save_track(input: &SaveTrackInput) -> SaveTrackOutcome {
    match save_track_inner(Path::new(&input.path), &input.metadata) {
        Ok(()) => SaveTrackOutcome {
            id: input.id.clone(),
            ok: true,
            error: None,
        },
        Err(e) => SaveTrackOutcome {
            id: input.id.clone(),
            ok: false,
            error: Some(e),
        },
    }
}

fn save_track_inner(path: &Path, meta: &AudioMetadata) -> Result<(), String> {
    let mut tagged_file = Probe::open(path)
        .map_err(|e| format!("Failed to open file: {}", e))?
        .read()
        .map_err(|e| format!("Failed to read file: {}", e))?;

    let tag_type = tagged_file.primary_tag_type();
    if tagged_file.tag(tag_type).is_none() {
        tagged_file.insert_tag(Tag::new(tag_type));
    }
    let tag = tagged_file
        .tag_mut(tag_type)
        .ok_or_else(|| "Failed to create tag block".to_string())?;

    set_or_remove_text(tag, ItemKey::TrackTitle, &meta.title);
    set_or_remove_text(tag, ItemKey::TrackArtist, &meta.artist);
    set_or_remove_text(tag, ItemKey::AlbumTitle, &meta.album);
    set_or_remove_text(tag, ItemKey::AlbumArtist, &meta.album_artist);
    set_or_remove_text(tag, ItemKey::Genre, &meta.genre);
    set_or_remove_text(tag, ItemKey::Composer, &meta.composer);
    set_or_remove_text(tag, ItemKey::Comment, &meta.comment);
    set_or_remove_text(tag, ItemKey::Isrc, &meta.isrc);

    let year_clean = extract_year(&meta.year);
    if let Ok(y) = year_clean.parse::<u32>() {
        if y > 0 {
            tag.set_year(y);
        }
    } else if year_clean.is_empty() {
        tag.remove_year();
    }

    if let Ok(n) = meta.track_number.trim().parse::<u32>() {
        if n > 0 {
            tag.set_track(n);
        }
    } else if meta.track_number.trim().is_empty() {
        tag.remove_track();
    }

    if let Ok(t) = meta.track_total.trim().parse::<u32>() {
        if t > 0 {
            tag.set_track_total(t);
        }
    } else if meta.track_total.trim().is_empty() {
        tag.remove_track_total();
    }

    if let Ok(d) = meta.disc_number.trim().parse::<u32>() {
        if d > 0 {
            tag.set_disk(d);
        }
    } else if meta.disc_number.trim().is_empty() {
        tag.remove_disk();
    }

    if let Ok(dt) = meta.disc_total.trim().parse::<u32>() {
        if dt > 0 {
            tag.set_disk_total(dt);
        }
    } else if meta.disc_total.trim().is_empty() {
        tag.remove_disk_total();
    }

    let bpm_trimmed = meta.bpm.trim();
    if !bpm_trimmed.is_empty() {
        tag.insert_text(ItemKey::Bpm, bpm_trimmed.to_string());
    } else {
        tag.remove_key(&ItemKey::Bpm);
        tag.remove_key(&ItemKey::IntegerBpm);
    }

    // Update artwork
    tag.remove_picture_type(PictureType::CoverFront);
    if let Some(art) = &meta.artwork {
        if let Some(bytes) = decode_data_url(&art.data_url) {
            let (norm_bytes, norm_mime) =
                normalize_image_for_embedding(&bytes, 1200).unwrap_or((bytes, art.mime_type.clone()));
            let mime_enum = if norm_mime.contains("png") {
                MimeType::Png
            } else {
                MimeType::Jpeg
            };
            let mut pic = Picture::new_unchecked(
                PictureType::CoverFront,
                Some(mime_enum),
                None,
                norm_bytes,
            );
            pic.set_description(None);
            tag.push_picture(pic);
        }
    } else {
        // User explicitly removed cover art
        while !tag.pictures().is_empty() {
            tag.remove_picture(0);
        }
    }

    let write_opts = if tag_type == TagType::Id3v2 {
        WriteOptions::default()
    } else {
        WriteOptions::default()
    };

    tag.save_to_path(path, write_opts)
        .map_err(|e| format!("Failed to write tags: {}", e))?;

    Ok(())
}

fn set_or_remove_text(tag: &mut Tag, key: ItemKey, value: &str) {
    let trimmed = value.trim();
    if trimmed.is_empty() {
        tag.remove_key(&key);
    } else {
        tag.insert_text(key, trimmed.to_string());
    }
}

pub fn decode_data_url(data_url: &str) -> Option<Vec<u8>> {
    if let Some(idx) = data_url.find(";base64,") {
        let b64 = &data_url[(idx + 8)..];
        BASE64.decode(b64.as_bytes()).ok()
    } else {
        BASE64.decode(data_url.as_bytes()).ok()
    }
}

pub fn extract_year(raw: &str) -> String {
    let trimmed = raw.trim();
    if trimmed.len() >= 4 {
        let prefix = &trimmed[..4];
        if prefix.chars().all(|c| c.is_ascii_digit()) {
            return prefix.to_string();
        }
    }
    trimmed.to_string()
}

pub fn rename_track_file(input: &RenameTrackInput) -> RenameTrackOutcome {
    let old_path = Path::new(&input.path);
    let Some(parent) = old_path.parent() else {
        return RenameTrackOutcome {
            id: input.id.clone(),
            new_path: input.path.clone(),
            new_file_name: String::new(),
            ok: false,
            error: Some("Invalid path".into()),
        };
    };

    let current_name = old_path
        .file_name()
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_default();
    if input.new_file_name == current_name {
        return RenameTrackOutcome {
            id: input.id.clone(),
            new_path: input.path.clone(),
            new_file_name: current_name,
            ok: true,
            error: None,
        };
    }

    let mut dest = parent.join(&input.new_file_name);
    if dest.exists() && dest != old_path {
        let stem = dest
            .file_stem()
            .map(|s| s.to_string_lossy().to_string())
            .unwrap_or_default();
        let ext = dest
            .extension()
            .map(|s| s.to_string_lossy().to_string())
            .unwrap_or_default();
        let mut suffix = 2;
        while dest.exists() {
            let candidate = if ext.is_empty() {
                format!("{} ({})", stem, suffix)
            } else {
                format!("{} ({}).{}", stem, suffix, ext)
            };
            dest = parent.join(candidate);
            suffix += 1;
        }
    }

    match fs::rename(old_path, &dest) {
        Ok(()) => RenameTrackOutcome {
            id: input.id.clone(),
            new_path: dest.to_string_lossy().to_string(),
            new_file_name: dest
                .file_name()
                .map(|s| s.to_string_lossy().to_string())
                .unwrap_or_default(),
            ok: true,
            error: None,
        },
        Err(e) => RenameTrackOutcome {
            id: input.id.clone(),
            new_path: input.path.clone(),
            new_file_name: current_name,
            ok: false,
            error: Some(e.to_string()),
        },
    }
}
