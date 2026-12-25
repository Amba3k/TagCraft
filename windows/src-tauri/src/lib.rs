mod audio;
mod lookup;
mod models;

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

use tauri::{AppHandle, Emitter, State};
use tokio::sync::Semaphore;

use models::{
    ArtworkPayload, AudioMetadata, AutoTagOptions, CoverArtOption, LoadedTrack, LookupTrackInput,
    RenameTrackInput, RenameTrackOutcome, SaveTrackInput, SaveTrackOutcome, SearchCandidate,
    TrackLookupResult,
};

struct AppState {
    cancel_lookup: Arc<AtomicBool>,
}

#[tauri::command]
async fn import_paths(paths: Vec<String>) -> Result<Vec<LoadedTrack>, String> {
    let audio_paths = tokio::task::spawn_blocking(move || audio::collect_audio_paths(&paths))
        .await
        .map_err(|e| e.to_string())?;

    let mut handles = Vec::with_capacity(audio_paths.len());
    for p in audio_paths {
        handles.push(tokio::task::spawn_blocking(move || audio::load_track(&p)));
    }

    let mut loaded = Vec::new();
    for h in handles {
        if let Ok(Ok(track)) = h.await {
            loaded.push(track);
        }
    }
    Ok(loaded)
}

#[tauri::command]
async fn save_tracks(inputs: Vec<SaveTrackInput>) -> Result<Vec<SaveTrackOutcome>, String> {
    let mut handles = Vec::with_capacity(inputs.len());
    for inp in inputs {
        handles.push(tokio::task::spawn_blocking(move || audio::save_track(&inp)));
    }
    let mut outcomes = Vec::new();
    for h in handles {
        if let Ok(o) = h.await {
            outcomes.push(o);
        }
    }
    Ok(outcomes)
}

#[tauri::command]
async fn lookup_single_track(
    input: LookupTrackInput,
    options: AutoTagOptions,
) -> Result<TrackLookupResult, String> {
    Ok(lookup::lookup_single(input, Arc::new(options)).await)
}

#[tauri::command]
async fn lookup_batch_tracks(
    app: AppHandle,
    state: State<'_, AppState>,
    inputs: Vec<LookupTrackInput>,
    options: AutoTagOptions,
) -> Result<(), String> {
    state.cancel_lookup.store(false, Ordering::SeqCst);
    let cancel_flag = state.cancel_lookup.clone();
    let concurrency = options.max_concurrency.clamp(1, 16);
    let sem = Arc::new(Semaphore::new(concurrency));
    let opts = Arc::new(options);

    let mut tasks = Vec::with_capacity(inputs.len());
    for inp in inputs {
        let sem = sem.clone();
        let opts = opts.clone();
        let app = app.clone();
        let cancel_flag = cancel_flag.clone();

        tasks.push(tokio::spawn(async move {
            let Ok(_permit) = sem.acquire().await else {
                return;
            };
            if cancel_flag.load(Ordering::SeqCst) {
                return;
            }
            let _ = app.emit("lookup-start", &inp.id);
            let result = lookup::lookup_single(inp, opts).await;
            if cancel_flag.load(Ordering::SeqCst) {
                return;
            }
            let _ = app.emit("lookup-complete", &result);
        }));
    }

    for t in tasks {
        let _ = t.await;
    }

    let _ = app.emit("lookup-finished", cancel_flag.load(Ordering::SeqCst));
    Ok(())
}

#[tauri::command]
fn cancel_batch_lookup(state: State<'_, AppState>) {
    state.cancel_lookup.store(true, Ordering::SeqCst);
}

#[tauri::command]
async fn enrich_candidate(
    candidate: SearchCandidate,
    all_candidates: Vec<SearchCandidate>,
    fetch_artwork: bool,
) -> Result<AudioMetadata, String> {
    Ok(lookup::build_enriched_metadata(&candidate, &all_candidates, fetch_artwork).await)
}

#[tauri::command]
async fn search_covers(query: String) -> Result<Vec<CoverArtOption>, String> {
    Ok(lookup::search_cover_gallery(&query).await)
}

#[tauri::command]
async fn fetch_artwork_url(url: String) -> Result<Option<ArtworkPayload>, String> {
    Ok(lookup::fetch_artwork(&url).await)
}

#[tauri::command]
async fn load_artwork_file(path: String) -> Result<ArtworkPayload, String> {
    tokio::task::spawn_blocking(move || {
        let bytes = std::fs::read(&path).map_err(|e| format!("Failed to read image: {}", e))?;
        let (norm, mime) = audio::normalize_image_for_embedding(&bytes, 1200)
            .unwrap_or_else(|_| (bytes, String::new()));
        audio::build_artwork_payload(&norm, if mime.is_empty() { None } else { Some(&mime) })
            .ok_or_else(|| "Unsupported image format".into())
    })
    .await
    .map_err(|e| e.to_string())?
}

#[tauri::command]
async fn rename_tracks(inputs: Vec<RenameTrackInput>) -> Result<Vec<RenameTrackOutcome>, String> {
    tokio::task::spawn_blocking(move || inputs.iter().map(audio::rename_track_file).collect())
        .await
        .map_err(|e| e.to_string())
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .manage(AppState {
            cancel_lookup: Arc::new(AtomicBool::new(false)),
        })
        .invoke_handler(tauri::generate_handler![
            import_paths,
            save_tracks,
            lookup_single_track,
            lookup_batch_tracks,
            cancel_batch_lookup,
            enrich_candidate,
            search_covers,
            fetch_artwork_url,
            load_artwork_file,
            rename_tracks,
        ])
        .run(tauri::generate_context!())
        .expect("error while running TagCraft");
}
