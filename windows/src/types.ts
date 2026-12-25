export interface ArtworkPayload {
  dataUrl: string;
  mimeType: string;
  width: number;
  height: number;
  byteSize: number;
  contentHash: string;
}

export interface AudioMetadata {
  title: string;
  artist: string;
  album: string;
  albumArtist: string;
  year: string;
  genre: string;
  trackNumber: string;
  trackTotal: string;
  discNumber: string;
  discTotal: string;
  bpm: string;
  comment: string;
  composer: string;
  isrc: string;
  artwork: ArtworkPayload | null;
}

export interface AudioProperties {
  duration: number;
  bitrateKbps: number;
  sampleRateHz: number;
  channels: number;
  fileSizeBytes: number;
}

export interface LoadedTrack {
  id: string;
  path: string;
  fileName: string;
  fileBaseName: string;
  parentFolder: string;
  format: string;
  properties: AudioProperties;
  metadata: AudioMetadata;
}

export interface SearchCandidate {
  id: string;
  source: string;
  metadata: AudioMetadata;
  artworkUrl: string | null;
  thumbnailUrl: string | null;
  duration: number | null;
  score: number;
  releaseId: string | null;
  isCompilation: boolean;
}

export interface CoverArtOption {
  id: string;
  source: string;
  title: string;
  subtitle: string;
  thumbnailUrl: string;
  fullResUrl: string;
}

export interface AutoTagOptions {
  overwriteExistingTags: boolean;
  fetchArtwork: boolean;
  useItunes: boolean;
  useDeezer: boolean;
  useMusicbrainzFallback: boolean;
  minimumConfidence: number;
  maxConcurrency: number;
}

export interface TrackLookupResult {
  trackId: string;
  bestCandidate: SearchCandidate | null;
  allCandidates: SearchCandidate[];
  enrichedMetadata: AudioMetadata | null;
  errorMessage: string | null;
}

export interface SaveTrackOutcome {
  id: string;
  ok: boolean;
  error: string | null;
}

export interface RenameTrackOutcome {
  id: string;
  newPath: string;
  newFileName: string;
  ok: boolean;
  error: string | null;
}

export type TrackStatus =
  | { kind: "idle" }
  | { kind: "searching" }
  | { kind: "matched"; confidence: number; source: string }
  | { kind: "notFound" }
  | { kind: "error"; message: string };

export interface TrackState {
  id: string;
  path: string;
  fileName: string;
  fileBaseName: string;
  parentFolder: string;
  format: string;
  properties: AudioProperties;
  original: AudioMetadata;
  draft: AudioMetadata;
  status: TrackStatus;
  candidates: SearchCandidate[];
  selectedCandidateId: string | null;
  lastSavedAt: number | null;
  saveError: string | null;
}

export type TrackFilter = "all" | "modified" | "missingArtwork" | "notFound";

export type EditableField = Exclude<keyof AudioMetadata, "artwork">;

export function emptyMetadata(): AudioMetadata {
  return {
    title: "",
    artist: "",
    album: "",
    albumArtist: "",
    year: "",
    genre: "",
    trackNumber: "",
    trackTotal: "",
    discNumber: "",
    discTotal: "",
    bpm: "",
    comment: "",
    composer: "",
    isrc: "",
    artwork: null,
  };
}

export function getModifiedFields(draft: AudioMetadata, original: AudioMetadata): Set<keyof AudioMetadata> {
  const diff = new Set<keyof AudioMetadata>();
  const textKeys: EditableField[] = [
    "title",
    "artist",
    "album",
    "albumArtist",
    "year",
    "genre",
    "trackNumber",
    "trackTotal",
    "discNumber",
    "discTotal",
    "bpm",
    "comment",
    "composer",
    "isrc",
  ];
  for (const k of textKeys) {
    if (draft[k] !== original[k]) diff.add(k);
  }
  const a1 = draft.artwork?.contentHash ?? null;
  const a2 = original.artwork?.contentHash ?? null;
  if (a1 !== a2) diff.add("artwork");
  return diff;
}

export function mergeMetadata(
  base: AudioMetadata,
  incoming: AudioMetadata,
  overwrite: boolean,
  includeArtwork: boolean
): AudioMetadata {
  const next: AudioMetadata = { ...base };
  const textKeys: EditableField[] = [
    "title",
    "artist",
    "album",
    "albumArtist",
    "year",
    "genre",
    "trackNumber",
    "trackTotal",
    "discNumber",
    "discTotal",
    "bpm",
    "composer",
    "isrc",
  ];
  for (const k of textKeys) {
    const val = (incoming[k] || "").trim();
    if (!val) continue;
    if (overwrite || !base[k].trim()) {
      next[k] = val;
    }
  }
  if (includeArtwork && incoming.artwork) {
    if (overwrite || !base.artwork) {
      next.artwork = incoming.artwork;
    }
  }
  return next;
}

export function formatDuration(seconds: number): string {
  if (!Number.isFinite(seconds) || seconds <= 0) return "—:—";
  const total = Math.round(seconds);
  const m = Math.floor(total / 60);
  const s = total % 60;
  return `${m}:${String(s).padStart(2, "0")}`;
}

export function formatBytes(bytes: number): string {
  if (bytes <= 0) return "";
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(0)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

export function cleanJunkText(input: string): string {
  let s = input.replace(/_/g, " ");
  const patterns = [
    /\[\s*\d{2,4}\s*k(?:bps)?\s*\]/gi,
    /\(\s*\d{2,4}\s*k(?:bps)?\s*\)/gi,
    /\[\s*(?:flac|mp3|wav|alac|aac|ogg|hq|hd|lossless|web|cd|vinyl|24bit|16bit)[^\]]*\]/gi,
    /\(\s*(?:official\s*(?:music\s*)?video|official\s*audio|lyric\s*video|lyrics|hq|hd|audio|video|visualizer|full\s*version)\s*\)/gi,
    /(?:https?:\/\/)?(?:www\.)?[a-z0-9-]+\.(?:net|com|ru|org|me|cc|fm|mp3|club|info)\b/gi,
    /\b(?:zaycev|mp3party|muzofond|drivemusic|hitmo|kissvk|mp3uk|sefon|lightaudio|pesni)\b/gi,
    /\(\s*\)/g,
    /\[\s*\]/g,
  ];
  for (const re of patterns) {
    s = s.replace(re, " ");
  }
  return s.replace(/\s{2,}/g, " ").replace(/^[\s\-–—_.]+|[\s\-–—_.]+$/g, "");
}

export function parseFilenameSimple(baseName: string): { trackNumber: string; artist: string; title: string } {
  let name = cleanJunkText(baseName);
  let trackNumber = "";
  const m = name.match(/^(?:(?:\d{1,2}-)?(\d{1,3}))(?:\s*[.\-)_]\s*|\s+)(.+)$/);
  if (m) {
    const n = parseInt(m[1], 10);
    if (n >= 1 && n <= 199 && m[2].trim()) {
      trackNumber = String(n);
      name = m[2].trim();
    }
  }
  for (const sep of [" - ", " – ", " — ", " _ "]) {
    const idx = name.indexOf(sep);
    if (idx > 0) {
      const left = name.slice(0, idx).trim();
      const right = name.slice(idx + sep.length).trim();
      if (left && right && Number.isNaN(Number(left))) {
        return { trackNumber, artist: left, title: right };
      }
    }
  }
  return { trackNumber, artist: "", title: name };
}

export function buildProposedFileName(track: TrackState, template: string): string {
  const num = parseInt(track.draft.trackNumber, 10);
  const padded = num > 0 ? String(num).padStart(2, "0") : "";
  let out = template
    .replaceAll("{track}", padded)
    .replaceAll("{artist}", track.draft.artist || "Unknown Artist")
    .replaceAll("{title}", track.draft.title || track.fileBaseName)
    .replaceAll("{album}", track.draft.album)
    .replaceAll("{year}", track.draft.year);
  out = out
    .replace(/^\s*[.\-\s]+/, "")
    .replace(/\s*-\s*-\s*/g, " - ")
    .replace(/[\\/:*?"<>|]/g, " ")
    .replace(/\s{2,}/g, " ")
    .trim();
  if (!out) out = track.fileBaseName;
  const dot = track.fileName.lastIndexOf(".");
  const ext = dot >= 0 ? track.fileName.slice(dot) : "";
  return `${out}${ext}`;
}
