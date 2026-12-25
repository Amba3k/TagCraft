import React, { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { convertFileSrc, invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { getCurrentWebview } from "@tauri-apps/api/webview";
import { open as openDialog } from "@tauri-apps/plugin-dialog";
import {
  Check,
  CheckCircle2,
  ChevronDown,
  FolderOpen,
  ImagePlus,
  ListOrdered,
  Loader2,
  Music2,
  PanelRight,
  Pause,
  Pencil,
  Play,
  Plus,
  RotateCcw,
  Search,
  SlidersHorizontal,
  Sparkles,
  Square,
  Tag,
  Trash2,
  Wand2,
  Wrench,
  X,
} from "lucide-react";
import {
  ArtworkPayload,
  AudioMetadata,
  AutoTagOptions,
  buildProposedFileName,
  cleanJunkText,
  CoverArtOption,
  EditableField,
  formatBytes,
  formatDuration,
  getModifiedFields,
  LoadedTrack,
  mergeMetadata,
  parseFilenameSimple,
  RenameTrackOutcome,
  SaveTrackOutcome,
  SearchCandidate,
  TrackFilter,
  TrackLookupResult,
  TrackState,
} from "./types";

const FORMATS = ["MP3", "FLAC", "M4A", "ALAC", "WAV", "AIFF", "OGG", "OPUS"];

const DEFAULT_OPTIONS: AutoTagOptions = {
  overwriteExistingTags: true,
  fetchArtwork: true,
  useItunes: true,
  useDeezer: true,
  useMusicbrainzFallback: true,
  minimumConfidence: 0.48,
  maxConcurrency: 10,
};

export default function App() {
  const [tracks, setTracks] = useState<TrackState[]>([]);
  const [selectedIds, setSelectedIds] = useState<Set<string>>(new Set());
  const [lastClickedId, setLastClickedId] = useState<string | null>(null);
  const [searchQuery, setSearchQuery] = useState("");
  const [activeFilter, setActiveFilter] = useState<TrackFilter>("all");
  const [options, setOptions] = useState<AutoTagOptions>(DEFAULT_OPTIONS);

  const [isAutoTagging, setIsAutoTagging] = useState(false);
  const [progress, setProgress] = useState({ done: 0, total: 0, found: 0 });
  const [isImporting, setIsImporting] = useState(false);
  const [isSaving, setIsSaving] = useState(false);
  const [isDragOver, setIsDragOver] = useState(false);
  const [showInspector, setShowInspector] = useState(true);
  const [showToolsMenu, setShowToolsMenu] = useState(false);
  const [showSettings, setShowSettings] = useState(false);
  const [showAllCandidates, setShowAllCandidates] = useState(false);
  const [toast, setToast] = useState<{ text: string; isError?: boolean } | null>(null);

  // Modals
  const [showCoverModal, setShowCoverModal] = useState(false);
  const [showFilenameModal, setShowFilenameModal] = useState(false);
  const [showRenameModal, setShowRenameModal] = useState(false);
  const [customQueryModal, setCustomQueryModal] = useState<{ id: string; query: string } | null>(null);

  // Cover gallery state
  const [coverQuery, setCoverQuery] = useState("");
  const [coverResults, setCoverResults] = useState<CoverArtOption[]>([]);
  const [coverLoading, setCoverLoading] = useState(false);

  // Filename -> Tags state
  const [fnOverwrite, setFnOverwrite] = useState(false);
  const [fnOnlySelected, setFnOnlySelected] = useState(false);

  // Rename files state
  const [renameTemplate, setRenameTemplate] = useState("{track} - {artist} - {title}");
  const [renameOnlySelected, setRenameOnlySelected] = useState(false);

  // Audio preview player
  const audioRef = useRef<HTMLAudioElement | null>(null);
  const [playingId, setPlayingId] = useState<string | null>(null);
  const [isPlaying, setIsPlaying] = useState(false);
  const [currentTime, setCurrentTime] = useState(0);
  const [duration, setDuration] = useState(0);

  const toastTimer = useRef<number | null>(null);
  const optionsRef = useRef(options);
  optionsRef.current = options;

  const notify = useCallback((text: string, isError = false) => {
    if (toastTimer.current) window.clearTimeout(toastTimer.current);
    setToast({ text, isError });
    toastTimer.current = window.setTimeout(() => setToast(null), 3600);
  }, []);

  // Derived counters
  const modifiedCount = useMemo(
    () => tracks.filter((t) => getModifiedFields(t.draft, t.original).size > 0).length,
    [tracks]
  );
  const missingArtCount = useMemo(() => tracks.filter((t) => !t.draft.artwork).length, [tracks]);
  const notFoundCount = useMemo(() => tracks.filter((t) => t.status.kind === "notFound").length, [tracks]);

  const filteredTracks = useMemo(() => {
    const q = searchQuery.trim().toLowerCase();
    return tracks.filter((t) => {
      if (activeFilter === "modified" && getModifiedFields(t.draft, t.original).size === 0) return false;
      if (activeFilter === "missingArtwork" && t.draft.artwork) return false;
      if (activeFilter === "notFound" && t.status.kind !== "notFound") return false;
      if (!q) return true;
      return (
        t.draft.title.toLowerCase().includes(q) ||
        t.draft.artist.toLowerCase().includes(q) ||
        t.draft.album.toLowerCase().includes(q) ||
        t.draft.genre.toLowerCase().includes(q) ||
        t.fileName.toLowerCase().includes(q)
      );
    });
  }, [tracks, searchQuery, activeFilter]);

  const selectedTracks = useMemo(() => tracks.filter((t) => selectedIds.has(t.id)), [tracks, selectedIds]);
  const singleSelected = selectedTracks.length === 1 ? selectedTracks[0] : null;
  const playingTrack = useMemo(
    () => tracks.find((t) => t.id === playingId) ?? singleSelected ?? tracks[0] ?? null,
    [tracks, playingId, singleSelected]
  );

  // Import helper
  const importPaths = useCallback(
    async (paths: string[]) => {
      if (!paths.length) return;
      setIsImporting(true);
      try {
        const loaded = await invoke<LoadedTrack[]>("import_paths", { paths });
        if (!loaded.length) {
          notify("No supported audio files found", true);
          return;
        }
        setTracks((prev) => {
          const existing = new Set(prev.map((t) => t.path.toLowerCase()));
          const fresh: TrackState[] = loaded
            .filter((item) => !existing.has(item.path.toLowerCase()))
            .map((item) => ({
              id: item.id,
              path: item.path,
              fileName: item.fileName,
              fileBaseName: item.fileBaseName,
              parentFolder: item.parentFolder,
              format: item.format,
              properties: item.properties,
              original: item.metadata,
              draft: { ...item.metadata },
              status: { kind: "idle" },
              candidates: [],
              selectedCandidateId: null,
              lastSavedAt: null,
              saveError: null,
            }));
          if (fresh.length === 0) {
            notify("These files are already in the list");
            return prev;
          }
          if (prev.length === 0) {
            setSelectedIds(new Set([fresh[0].id]));
            setLastClickedId(fresh[0].id);
          }
          notify(`Added tracks: ${fresh.length}`);
          return [...prev, ...fresh];
        });
      } catch (e) {
        notify(`Load error: ${String(e)}`, true);
      } finally {
        setIsImporting(false);
      }
    },
    [notify]
  );

  // File & Folder Open Dialogs
  const pickFiles = useCallback(async () => {
    const res = await openDialog({
      multiple: true,
      directory: false,
      title: "Select audio files",
      filters: [
        {
          name: "Audio",
          extensions: ["mp3", "flac", "m4a", "mp4", "m4b", "alac", "wav", "wave", "aif", "aiff", "aifc", "ogg", "oga", "opus"],
        },
      ],
    });
    if (typeof res === "string") await importPaths([res]);
    else if (Array.isArray(res) && res.length) await importPaths(res);
  }, [importPaths]);

  const pickFolder = useCallback(async () => {
    const res = await openDialog({
      multiple: false,
      directory: true,
      title: "Select music folder",
    });
    if (typeof res === "string") await importPaths([res]);
  }, [importPaths]);

  const pickArtworkFile = useCallback(
    async (targetIds: Set<string>) => {
      const res = await openDialog({
        multiple: false,
        directory: false,
        title: "Select cover art",
        filters: [{ name: "Images", extensions: ["jpg", "jpeg", "png", "webp"] }],
      });
      if (typeof res !== "string") return;
      try {
        const art = await invoke<ArtworkPayload>("load_artwork_file", { path: res });
        setTracks((prev) =>
          prev.map((t) => (targetIds.has(t.id) ? { ...t, draft: { ...t.draft, artwork: art } } : t))
        );
        notify(`Cover art applied (${art.width}×${art.height})`);
      } catch (e) {
        notify(String(e), true);
      }
    },
    [notify]
  );

  // Listen for native Tauri drag-drop + batch lookup events
  useEffect(() => {
    const unlistenDrop = getCurrentWebview().onDragDropEvent((event) => {
      if (event.payload.type === "over" || event.payload.type === "enter") {
        setIsDragOver(true);
      } else if (event.payload.type === "leave") {
        setIsDragOver(false);
      } else if (event.payload.type === "drop") {
        setIsDragOver(false);
        const paths = event.payload.paths;
        if (paths && paths.length > 0) {
          importPaths(paths);
        }
      }
    });

    const unlistenStart = listen<string>("lookup-start", (ev) => {
      const id = ev.payload;
      setTracks((prev) => prev.map((t) => (t.id === id ? { ...t, status: { kind: "searching" } } : t)));
    });

    const unlistenComplete = listen<TrackLookupResult>("lookup-complete", (ev) => {
      const res = ev.payload;
      const opts = optionsRef.current;
      setProgress((p) => ({
        done: p.done + 1,
        total: p.total,
        found: p.found + (res.bestCandidate ? 1 : 0),
      }));
      setTracks((prev) =>
        prev.map((t) => {
          if (t.id !== res.trackId) return t;
          if (res.bestCandidate && res.enrichedMetadata) {
            return {
              ...t,
              candidates: res.allCandidates,
              selectedCandidateId: res.bestCandidate.id,
              status: {
                kind: "matched",
                confidence: res.bestCandidate.score,
                source: res.bestCandidate.source,
              },
              draft: mergeMetadata(t.draft, res.enrichedMetadata, opts.overwriteExistingTags, opts.fetchArtwork),
            };
          }
          if (res.errorMessage) {
            return { ...t, candidates: res.allCandidates, status: { kind: "error", message: res.errorMessage } };
          }
          return { ...t, candidates: res.allCandidates, status: { kind: "notFound" } };
        })
      );
    });

    const unlistenFinished = listen<boolean>("lookup-finished", (ev) => {
      setIsAutoTagging(false);
      setProgress((p) => {
        if (ev.payload) {
          notify("Search stopped");
        } else if (p.total > 0) {
          notify(`Found ${p.found} of ${p.total} tracks`);
        }
        return p;
      });
    });

    return () => {
      unlistenDrop.then((fn) => fn());
      unlistenStart.then((fn) => fn());
      unlistenComplete.then((fn) => fn());
      unlistenFinished.then((fn) => fn());
    };
  }, [importPaths, notify]);

  // Batch Auto-Tag
  const startAutoTag = useCallback(
    async (onlySelected = false) => {
      const targets = onlySelected && selectedIds.size > 0 ? selectedTracks : tracks;
      if (!targets.length) return;
      setIsAutoTagging(true);
      setProgress({ done: 0, total: targets.length, found: 0 });
      const inputs = targets.map((t) => ({
        id: t.id,
        path: t.path,
        fileBaseName: t.fileBaseName,
        duration: t.properties.duration,
        current: t.draft,
        customQuery: null,
      }));
      try {
        await invoke("lookup_batch_tracks", { inputs, options });
      } catch (e) {
        setIsAutoTagging(false);
        notify(`Search error: ${String(e)}`, true);
      }
    },
    [selectedIds, selectedTracks, tracks, options, notify]
  );

  const stopAutoTag = useCallback(async () => {
    await invoke("cancel_batch_lookup");
  }, []);

  const lookupSingle = useCallback(
    async (trackId: string, customQuery: string | null = null) => {
      const target = tracks.find((t) => t.id === trackId);
      if (!target) return;
      setTracks((prev) => prev.map((t) => (t.id === trackId ? { ...t, status: { kind: "searching" } } : t)));
      try {
        const res = await invoke<TrackLookupResult>("lookup_single_track", {
          input: {
            id: target.id,
            path: target.path,
            fileBaseName: target.fileBaseName,
            duration: target.properties.duration,
            current: target.draft,
            customQuery,
          },
          options,
        });
        setTracks((prev) =>
          prev.map((t) => {
            if (t.id !== trackId) return t;
            if (res.bestCandidate && res.enrichedMetadata) {
              notify("Tags and cover art updated");
              return {
                ...t,
                candidates: res.allCandidates,
                selectedCandidateId: res.bestCandidate.id,
                status: {
                  kind: "matched",
                  confidence: res.bestCandidate.score,
                  source: res.bestCandidate.source,
                },
                draft: mergeMetadata(t.draft, res.enrichedMetadata, options.overwriteExistingTags, options.fetchArtwork),
              };
            }
            notify("No matches found — try refining the query", true);
            return { ...t, candidates: res.allCandidates, status: { kind: "notFound" } };
          })
        );
      } catch (e) {
        notify(String(e), true);
      }
    },
    [tracks, options, notify]
  );

  const pickCandidate = useCallback(async (track: TrackState, cand: SearchCandidate) => {
    setTracks((prev) =>
      prev.map((t) =>
        t.id === track.id
          ? {
              ...t,
              selectedCandidateId: cand.id,
              status: { kind: "matched", confidence: cand.score, source: cand.source },
            }
          : t
      )
    );
    const enriched = await invoke<AudioMetadata>("enrich_candidate", {
      candidate: cand,
      allCandidates: track.candidates,
      fetchArtwork: true,
    });
    setTracks((prev) =>
      prev.map((t) =>
        t.id === track.id ? { ...t, draft: mergeMetadata(t.draft, enriched, true, true) } : t
      )
    );
  }, []);

  // Save all modified tracks
  const saveAll = useCallback(async () => {
    const dirty = tracks.filter((t) => getModifiedFields(t.draft, t.original).size > 0);
    if (!dirty.length) {
      notify("No unsaved changes");
      return;
    }
    if (playingId && dirty.some((d) => d.id === playingId)) {
      audioRef.current?.pause();
      setIsPlaying(false);
    }
    setIsSaving(true);
    try {
      const outcomes = await invoke<SaveTrackOutcome[]>("save_tracks", {
        inputs: dirty.map((t) => ({ id: t.id, path: t.path, metadata: t.draft })),
      });
      const map = new Map(outcomes.map((o) => [o.id, o]));
      let saved = 0;
      let failed = 0;
      const now = Date.now();
      setTracks((prev) =>
        prev.map((t) => {
          const out = map.get(t.id);
          if (!out) return t;
          if (out.ok) {
            saved++;
            return { ...t, original: { ...t.draft }, saveError: null, lastSavedAt: now };
          }
          failed++;
          return { ...t, saveError: out.error ?? "Save error" };
        })
      );
      if (failed > 0) notify(`Saved: ${saved}, errors: ${failed}`, true);
      else notify(`Saved tracks: ${saved}`);
    } catch (e) {
      notify(`Save error: ${String(e)}`, true);
    } finally {
      setIsSaving(false);
    }
  }, [tracks, playingId, notify]);

  // Keyboard shortcuts
  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      const tag = (e.target as HTMLElement)?.tagName;
      const editing = tag === "INPUT" || tag === "TEXTAREA";
      if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "s") {
        e.preventDefault();
        saveAll();
      } else if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "o") {
        e.preventDefault();
        if (e.shiftKey) pickFolder();
        else pickFiles();
      } else if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "a" && !editing) {
        e.preventDefault();
        setSelectedIds(new Set(filteredTracks.map((t) => t.id)));
      } else if (e.key === " " && !editing && playingTrack) {
        e.preventDefault();
        togglePlay(playingTrack);
      }
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  });

  // Playback
  const togglePlay = (track: TrackState) => {
    const el = audioRef.current;
    if (!el) return;
    if (playingId === track.id) {
      if (isPlaying) {
        el.pause();
        setIsPlaying(false);
      } else {
        el.play().catch(() => {});
        setIsPlaying(true);
      }
    } else {
      setPlayingId(track.id);
      el.src = convertFileSrc(track.path);
      el.play().catch(() => {});
      setIsPlaying(true);
    }
  };

  // Row selection
  const handleRowClick = (e: React.MouseEvent, id: string) => {
    if (e.shiftKey && lastClickedId) {
      const a = filteredTracks.findIndex((t) => t.id === lastClickedId);
      const b = filteredTracks.findIndex((t) => t.id === id);
      if (a >= 0 && b >= 0) {
        const range = filteredTracks.slice(Math.min(a, b), Math.max(a, b) + 1).map((t) => t.id);
        setSelectedIds((prev) => (e.ctrlKey || e.metaKey ? new Set([...prev, ...range]) : new Set(range)));
        return;
      }
    }
    if (e.ctrlKey || e.metaKey) {
      setSelectedIds((prev) => {
        const next = new Set(prev);
        if (next.has(id)) next.delete(id);
        else next.add(id);
        return next;
      });
      setLastClickedId(id);
    } else {
      setSelectedIds(new Set([id]));
      setLastClickedId(id);
    }
  };

  // Editing helpers
  const updateSingleField = (id: string, field: EditableField, value: string) => {
    setTracks((prev) => prev.map((t) => (t.id === id ? { ...t, draft: { ...t.draft, [field]: value } } : t)));
  };

  const updateBatchField = (field: EditableField, value: string) => {
    setTracks((prev) =>
      prev.map((t) => (selectedIds.has(t.id) ? { ...t, draft: { ...t.draft, [field]: value } } : t))
    );
  };

  const revertTracks = (ids?: Set<string>) => {
    setTracks((prev) =>
      prev.map((t) => {
        if (ids && !ids.has(t.id)) return t;
        return { ...t, draft: { ...t.original }, status: { kind: "idle" }, selectedCandidateId: null };
      })
    );
    notify("Changes reverted");
  };

  const numberSelected = () => {
    const targetIds = selectedIds.size > 0 ? selectedIds : new Set(tracks.map((t) => t.id));
    let i = 0;
    const total = String(targetIds.size);
    setTracks((prev) =>
      prev.map((t) => {
        if (!targetIds.has(t.id)) return t;
        i++;
        return { ...t, draft: { ...t.draft, trackNumber: String(i), trackTotal: total } };
      })
    );
    notify(`Numbered tracks: ${targetIds.size}`);
  };

  const cleanJunkAll = () => {
    const targetIds = selectedIds.size > 1 ? selectedIds : new Set(tracks.map((t) => t.id));
    setTracks((prev) =>
      prev.map((t) => {
        if (!targetIds.has(t.id)) return t;
        return {
          ...t,
          draft: {
            ...t.draft,
            title: cleanJunkText(t.draft.title),
            artist: cleanJunkText(t.draft.artist),
            album: cleanJunkText(t.draft.album),
            comment: cleanJunkText(t.draft.comment),
          },
        };
      })
    );
    notify(`Cleaned junk characters and URLs (${targetIds.size})`);
  };

  const openCoverGallery = () => {
    const t = singleSelected ?? selectedTracks[0];
    if (t) {
      const q = [t.draft.artist, t.draft.album || t.draft.title].filter(Boolean).join(" ") || cleanJunkText(t.fileBaseName);
      setCoverQuery(q);
      setShowCoverModal(true);
      runCoverSearch(q);
    } else {
      setShowCoverModal(true);
    }
  };

  const runCoverSearch = async (q: string) => {
    if (!q.trim()) return;
    setCoverLoading(true);
    try {
      const res = await invoke<CoverArtOption[]>("search_covers", { query: q });
      setCoverResults(res);
    } finally {
      setCoverLoading(false);
    }
  };

  const applyCoverOption = async (opt: CoverArtOption) => {
    const targets = selectedIds.size > 0 ? selectedIds : new Set(tracks.map((t) => t.id));
    const art = await invoke<ArtworkPayload | null>("fetch_artwork_url", { url: opt.fullResUrl });
    if (art) {
      setTracks((prev) => prev.map((t) => (targets.has(t.id) ? { ...t, draft: { ...t.draft, artwork: art } } : t)));
      notify(`HD cover art applied (${art.width}×${art.height})`);
      setShowCoverModal(false);
    } else {
      notify("Failed to download cover art", true);
    }
  };

  const applyFilenameToTags = () => {
    const targetIds = fnOnlySelected && selectedIds.size > 0 ? selectedIds : new Set(tracks.map((t) => t.id));
    setTracks((prev) =>
      prev.map((t) => {
        if (!targetIds.has(t.id)) return t;
        const parsed = parseFilenameSimple(t.fileBaseName);
        return {
          ...t,
          draft: {
            ...t.draft,
            trackNumber: fnOverwrite || !t.draft.trackNumber ? parsed.trackNumber || t.draft.trackNumber : t.draft.trackNumber,
            artist: fnOverwrite || !t.draft.artist ? parsed.artist || t.draft.artist : t.draft.artist,
            title: fnOverwrite || !t.draft.title ? parsed.title || t.draft.title : t.draft.title,
          },
        };
      })
    );
    setShowFilenameModal(false);
    notify(`Extracted tags from filenames (${targetIds.size})`);
  };

  const applyRenameFiles = async () => {
    const targets = renameOnlySelected && selectedIds.size > 0 ? selectedTracks : tracks;
    const outcomes = await invoke<RenameTrackOutcome[]>("rename_tracks", {
      inputs: targets.map((t) => ({
        id: t.id,
        path: t.path,
        newFileName: buildProposedFileName(t, renameTemplate),
      })),
    });
    const map = new Map(outcomes.map((o) => [o.id, o]));
    let okCount = 0;
    setTracks((prev) =>
      prev.map((t) => {
        const out = map.get(t.id);
        if (!out || !out.ok) return t;
        if (out.newFileName !== t.fileName) okCount++;
        const dot = out.newFileName.lastIndexOf(".");
        const base = dot >= 0 ? out.newFileName.slice(0, dot) : out.newFileName;
        return { ...t, path: out.newPath, fileName: out.newFileName, fileBaseName: base };
      })
    );
    setShowRenameModal(false);
    notify(okCount > 0 ? `Renamed files: ${okCount}` : "Filenames already match the pattern");
  };

  const pct = progress.total > 0 ? Math.min(100, (progress.done / progress.total) * 100) : 0;

  return (
    <div className="app-shell" onClick={() => { if (showToolsMenu) setShowToolsMenu(false); if (showSettings) setShowSettings(false); }}>
      <audio
        ref={audioRef}
        onTimeUpdate={(e) => setCurrentTime(e.currentTarget.currentTime)}
        onLoadedMetadata={(e) => setDuration(e.currentTarget.duration || 0)}
        onEnded={() => {
          setIsPlaying(false);
          setCurrentTime(0);
        }}
      />

      {/* Toolbar */}
      <header className="toolbar">
        <div className="toolbar-row">
          <div className="brand-mark">
            <div className="brand-dot">
              <Tag size={13} />
            </div>
            <span>TagCraft</span>
          </div>

          <button className="btn" onClick={pickFiles} title="Add files (Ctrl+O)">
            <Plus size={14} /> Add
          </button>

          {tracks.length > 0 && (
            <div className="popover-anchor" onClick={(e) => e.stopPropagation()}>
              <button className="btn" onClick={() => setShowToolsMenu((v) => !v)}>
                <Wrench size={13} /> Tools <ChevronDown size={12} />
              </button>
              {showToolsMenu && (
                <div className="popover-menu left">
                  <button className="menu-item" onClick={() => { setShowToolsMenu(false); setShowFilenameModal(true); }}>
                    <Pencil size={14} /> Tags from Filename…
                  </button>
                  <button className="menu-item" onClick={() => { setShowToolsMenu(false); setShowRenameModal(true); }}>
                    <FolderOpen size={14} /> Rename Files from Tags…
                  </button>
                  <div className="menu-sep" />
                  <button className="menu-item" onClick={() => { setShowToolsMenu(false); cleanJunkAll(); }}>
                    <Wand2 size={14} /> Clean Junk & URLs
                  </button>
                  <button className="menu-item" onClick={() => { setShowToolsMenu(false); numberSelected(); }}>
                    <ListOrdered size={14} /> Number Tracks (1…N)
                  </button>
                  <div className="menu-sep" />
                  <button className="menu-item" disabled={modifiedCount === 0} onClick={() => { setShowToolsMenu(false); revertTracks(); }}>
                    <RotateCcw size={14} /> Revert All Changes
                  </button>
                  <button className="menu-item danger" onClick={() => { setShowToolsMenu(false); setTracks([]); setSelectedIds(new Set()); }}>
                    <Trash2 size={14} /> Clear List
                  </button>
                </div>
              )}
            </div>
          )}

          {tracks.length > 0 && (
            <div className="search-box">
              <Search size={13} color="var(--text-sec)" />
              <input
                placeholder="Filter by title, artist, album…"
                value={searchQuery}
                onChange={(e) => setSearchQuery(e.target.value)}
              />
              {searchQuery && (
                <button className="row-play" style={{ width: 18, height: 18 }} onClick={() => setSearchQuery("")}>
                  <X size={12} />
                </button>
              )}
            </div>
          )}

          <div className="spacer" />

          {tracks.length > 0 && (
            <>
              {isAutoTagging ? (
                <div className="progress-pill">
                  <Loader2 size={14} className="spin" color="#9ba8ff" />
                  <div>
                    <div style={{ fontSize: 11.5, fontWeight: 600 }}>
                      Searching {progress.done}/{progress.total}{" "}
                      <span style={{ color: "var(--text-sec)", fontWeight: 400 }}>· found {progress.found}</span>
                    </div>
                    <div className="progress-track">
                      <div className="progress-fill" style={{ width: `${pct}%` }} />
                    </div>
                  </div>
                  <button
                    className="btn btn-icon"
                    style={{ width: 24, height: 24, background: "var(--danger-soft)", borderColor: "transparent", color: "var(--danger)" }}
                    onClick={stopAutoTag}
                    title="Stop search"
                  >
                    <Square size={10} fill="currentColor" />
                  </button>
                </div>
              ) : (
                <div style={{ display: "flex", gap: 5 }}>
                  <button className="btn btn-primary" onClick={() => startAutoTag(selectedIds.size > 1)}>
                    <Sparkles size={13} />
                    {selectedIds.size > 1 ? `Auto-Tag (${selectedIds.size})` : "Auto-Tag All & Covers"}
                  </button>
                  <div className="popover-anchor" onClick={(e) => e.stopPropagation()}>
                    <button className="btn btn-icon" onClick={() => setShowSettings((v) => !v)} title="Auto-tag settings">
                      <SlidersHorizontal size={13} />
                    </button>
                    {showSettings && (
                      <div className="popover-menu" style={{ width: 295, padding: 10 }}>
                        <div style={{ fontWeight: 600, fontSize: 12.5, padding: "4px 8px 8px" }}>Auto-Tag Settings</div>
                        <label className="settings-row">
                          <span>Overwrite existing tags</span>
                          <input
                            type="checkbox"
                            checked={options.overwriteExistingTags}
                            onChange={(e) => setOptions({ ...options, overwriteExistingTags: e.target.checked })}
                          />
                        </label>
                        <label className="settings-row">
                          <span>Download HD cover art (1000×1000)</span>
                          <input
                            type="checkbox"
                            checked={options.fetchArtwork}
                            onChange={(e) => setOptions({ ...options, fetchArtwork: e.target.checked })}
                          />
                        </label>
                        <div className="menu-sep" />
                        <label className="settings-row">
                          <span>iTunes / Apple Music (global + Cyrillic)</span>
                          <input
                            type="checkbox"
                            checked={options.useItunes}
                            onChange={(e) => setOptions({ ...options, useItunes: e.target.checked })}
                          />
                        </label>
                        <label className="settings-row">
                          <span>Deezer (BPM, electronic)</span>
                          <input
                            type="checkbox"
                            checked={options.useDeezer}
                            onChange={(e) => setOptions({ ...options, useDeezer: e.target.checked })}
                          />
                        </label>
                        <label className="settings-row">
                          <span>MusicBrainz + Cover Art Archive</span>
                          <input
                            type="checkbox"
                            checked={options.useMusicbrainzFallback}
                            onChange={(e) => setOptions({ ...options, useMusicbrainzFallback: e.target.checked })}
                          />
                        </label>
                        <div className="menu-sep" />
                        <div className="settings-row">
                          <span>Concurrent threads</span>
                          <input
                            type="number"
                            min={2}
                            max={16}
                            step={2}
                            value={options.maxConcurrency}
                            onChange={(e) => setOptions({ ...options, maxConcurrency: Math.max(1, Math.min(16, Number(e.target.value) || 8)) })}
                            className="field-input"
                            style={{ width: 58, textAlign: "center", padding: "3px 5px" }}
                          />
                        </div>
                      </div>
                    )}
                  </div>
                </div>
              )}

              <button
                className={`btn ${modifiedCount > 0 ? "btn-success" : ""}`}
                disabled={modifiedCount === 0 || isSaving}
                onClick={saveAll}
                title="Save all changes (Ctrl+S)"
              >
                {isSaving ? <Loader2 size={13} className="spin" /> : <CheckCircle2 size={13} />}
                {modifiedCount > 0 ? `Save (${modifiedCount})` : "Save"}
              </button>

              <button
                className={`btn btn-icon ${showInspector ? "active" : ""}`}
                onClick={() => setShowInspector((v) => !v)}
                title="Show / hide inspector"
              >
                <PanelRight size={14} />
              </button>
            </>
          )}
        </div>

        {tracks.length > 0 && (
          <div className="toolbar-filters">
            <button className={`chip ${activeFilter === "all" ? "active-accent" : ""}`} onClick={() => setActiveFilter("all")}>
              All <span className="chip-count">{tracks.length}</span>
            </button>
            <button className={`chip ${activeFilter === "modified" ? "active-success" : ""}`} onClick={() => setActiveFilter("modified")}>
              Modified <span className="chip-count">{modifiedCount}</span>
            </button>
            <button className={`chip ${activeFilter === "missingArtwork" ? "active-warning" : ""}`} onClick={() => setActiveFilter("missingArtwork")}>
              No Cover <span className="chip-count">{missingArtCount}</span>
            </button>
            {(notFoundCount > 0 || activeFilter === "notFound") && (
              <button className={`chip ${activeFilter === "notFound" ? "active-danger" : ""}`} onClick={() => setActiveFilter("notFound")}>
                Not Found <span className="chip-count">{notFoundCount}</span>
              </button>
            )}
            <div className="spacer" />
            {selectedIds.size > 0 && (
              <span style={{ fontSize: 11.5, color: "var(--text-sec)" }}>Selected: {selectedIds.size}</span>
            )}
          </div>
        )}
      </header>

      {/* Main Content */}
      {tracks.length === 0 ? (
        <main className="empty-zone">
          <div className={`drop-card ${isDragOver ? "drag-over" : ""}`}>
            <div className="drop-emblem">
              <Sparkles size={32} />
            </div>
            <div>
              <h1 style={{ fontSize: 21, fontWeight: 650, letterSpacing: "-0.02em", marginBottom: 8 }}>
                {isDragOver ? "Drop to load tracks" : "Drop tracks or folders here"}
              </h1>
              <p style={{ color: "var(--text-sec)", fontSize: 13.5, lineHeight: 1.45 }}>
                Drop 100+ files at once — TagCraft quickly finds accurate tags & HD cover art
              </p>
            </div>
            <div style={{ display: "flex", gap: 10 }}>
              <button className="btn btn-primary" onClick={pickFiles} style={{ padding: "8px 16px" }}>
                <Plus size={14} /> Add Files
              </button>
              <button className="btn" onClick={pickFolder} style={{ padding: "8px 16px" }}>
                <FolderOpen size={14} /> Open Folder
              </button>
            </div>
            <div className="format-pills">
              {FORMATS.map((f) => (
                <span key={f} className="format-pill">
                  {f}
                </span>
              ))}
            </div>
          </div>
        </main>
      ) : (
        <main className="workspace">
          {/* Track Table */}
          <section className="list-pane">
            <div className="list-header">
              <span style={{ textAlign: "center" }}>#</span>
              <span />
              <span>Track / Artist</span>
              <span>Album</span>
              <span>Year</span>
              <span>Genre</span>
              <span style={{ textAlign: "right" }}>Format</span>
              <span style={{ textAlign: "right" }}>Status</span>
            </div>

            <div className="list-scroll">
              {filteredTracks.map((track, idx) => {
                const diff = getModifiedFields(track.draft, track.original);
                const selected = selectedIds.has(track.id);
                const rowPlaying = playingId === track.id && isPlaying;
                return (
                  <div
                    key={track.id}
                    className={`track-row ${selected ? "selected" : ""}`}
                    onClick={(e) => handleRowClick(e, track.id)}
                  >
                    <button
                      className={`row-play ${rowPlaying ? "playing" : ""}`}
                      onClick={(e) => {
                        e.stopPropagation();
                        togglePlay(track);
                      }}
                    >
                      {rowPlaying ? <Pause size={12} fill="currentColor" /> : idx + 1}
                    </button>

                    <div className="art-thumb">
                      {track.draft.artwork ? (
                        <img src={track.draft.artwork.dataUrl} alt="" />
                      ) : (
                        <Music2 size={15} />
                      )}
                      {diff.has("artwork") && <span className="art-mod-dot" />}
                    </div>

                    <div className="cell-ellipsis">
                      <div className={`cell-title cell-ellipsis ${diff.has("title") ? "mod-text" : ""}`}>
                        {track.draft.title || track.fileBaseName}
                        {track.draft.trackNumber && (
                          <span style={{ marginLeft: 6, fontSize: 10, color: "var(--text-ter)" }}>
                            #{track.draft.trackNumber}
                          </span>
                        )}
                      </div>
                      <div className={`cell-sub cell-ellipsis ${diff.has("artist") ? "mod-text" : ""}`}>
                        {track.draft.artist || track.fileName}
                      </div>
                    </div>

                    <div className={`cell-ellipsis ${diff.has("album") ? "mod-text" : ""}`} style={{ fontSize: 12, color: "var(--text-sec)" }}>
                      {track.draft.album || "—"}
                    </div>

                    <div className={diff.has("year") ? "mod-text" : ""} style={{ fontSize: 12, color: "var(--text-sec)", fontVariantNumeric: "tabular-nums" }}>
                      {track.draft.year || "—"}
                    </div>

                    <div className={`cell-ellipsis ${diff.has("genre") ? "mod-text" : ""}`} style={{ fontSize: 11.5, color: "var(--text-sec)" }}>
                      {track.draft.genre || "—"}
                    </div>

                    <div style={{ textAlign: "right" }}>
                      <div style={{ fontSize: 11.5, color: "var(--text-sec)", fontVariantNumeric: "tabular-nums" }}>
                        {formatDuration(track.properties.duration)}
                      </div>
                      <div style={{ fontSize: 9.5, color: "var(--text-ter)", fontFamily: "ui-monospace, Consolas, monospace" }}>
                        {track.format}
                      </div>
                    </div>

                    <div style={{ textAlign: "right" }}>
                      {track.status.kind === "searching" && (
                        <span className="badge badge-accent">
                          <Loader2 size={10} className="spin" /> Searching…
                        </span>
                      )}
                      {track.status.kind === "matched" && (() => {
                        const p = Math.round(track.status.confidence * 100);
                        const cls = p >= 80 ? "badge-success" : p >= 62 ? "badge-warning" : "badge-accent";
                        return (
                          <span className={`badge ${cls}`}>
                            {track.status.source} {p}%
                          </span>
                        );
                      })()}
                      {track.status.kind === "notFound" && <span className="badge badge-danger">Not Found</span>}
                      {track.status.kind === "error" && <span className="badge badge-danger">Error</span>}
                      {track.status.kind === "idle" &&
                        (track.saveError ? (
                          <span className="badge badge-danger">Save Error</span>
                        ) : diff.size > 0 ? (
                          <span className="badge badge-accent">Modified</span>
                        ) : track.lastSavedAt ? (
                          <span className="badge badge-success">
                            <Check size={10} /> Saved
                          </span>
                        ) : (
                          <span style={{ fontSize: 11, color: "var(--text-ter)" }}>Ready</span>
                        ))}
                    </div>
                  </div>
                );
              })}
            </div>
          </section>

          {/* Inspector Panel */}
          {showInspector && (
            <aside className="inspector">
              {singleSelected ? (
                <>
                  {(() => {
                    const diff = getModifiedFields(singleSelected.draft, singleSelected.original);
                    return (
                      <>
                        <div className="artwork-card">
                          {singleSelected.draft.artwork ? (
                            <>
                              <img src={singleSelected.draft.artwork.dataUrl} alt="" />
                              <span className="artwork-res">
                                {singleSelected.draft.artwork.width}×{singleSelected.draft.artwork.height}
                              </span>
                            </>
                          ) : (
                            <Music2 size={46} />
                          )}
                        </div>

                        <div style={{ display: "flex", gap: 6 }}>
                          <button className="btn" style={{ flex: 1 }} onClick={openCoverGallery}>
                            <ImagePlus size={13} /> Find Cover
                          </button>
                          <button className="btn btn-icon" onClick={() => pickArtworkFile(new Set([singleSelected.id]))} title="Choose image from disk">
                            <FolderOpen size={13} />
                          </button>
                          {singleSelected.draft.artwork && (
                            <button
                              className="btn btn-icon"
                              style={{ color: "var(--danger)" }}
                              onClick={() =>
                                setTracks((prev) =>
                                  prev.map((t) =>
                                    t.id === singleSelected.id ? { ...t, draft: { ...t.draft, artwork: null } } : t
                                  )
                                )
                              }
                              title="Remove cover art"
                            >
                              <Trash2 size={13} />
                            </button>
                          )}
                        </div>

                        <div style={{ display: "flex", gap: 6 }}>
                          <button className="btn btn-primary" style={{ flex: 1 }} onClick={() => lookupSingle(singleSelected.id)}>
                            {singleSelected.status.kind === "searching" ? (
                              <Loader2 size={13} className="spin" />
                            ) : (
                              <Sparkles size={13} />
                            )}
                            Lookup
                          </button>
                          <button
                            className="btn btn-icon"
                            title="Refine query"
                            onClick={() =>
                              setCustomQueryModal({
                                id: singleSelected.id,
                                query: [singleSelected.draft.artist, singleSelected.draft.title].filter(Boolean).join(" - ") || singleSelected.fileBaseName,
                              })
                            }
                          >
                            <Search size={13} />
                          </button>
                          {diff.size > 0 && (
                            <button className="btn btn-icon" title="Revert changes" onClick={() => revertTracks(new Set([singleSelected.id]))}>
                              <RotateCcw size={13} />
                            </button>
                          )}
                        </div>

                        {singleSelected.candidates.length > 1 && (
                          <div style={{ display: "flex", flexDirection: "column", gap: 5 }}>
                            <div style={{ display: "flex", justifyContent: "space-between", fontSize: 11, color: "var(--text-sec)" }}>
                              <span>Match Candidates ({singleSelected.candidates.length})</span>
                              {singleSelected.candidates.length > 3 && (
                                <button
                                  style={{ background: "none", border: "none", color: "#9ba8ff", fontSize: 11 }}
                                  onClick={() => setShowAllCandidates((v) => !v)}
                                >
                                  {showAllCandidates ? "Collapse" : "All"}
                                </button>
                              )}
                            </div>
                            {(showAllCandidates ? singleSelected.candidates : singleSelected.candidates.slice(0, 3)).map((c) => (
                              <button
                                key={c.id}
                                className={`cand-item ${singleSelected.selectedCandidateId === c.id ? "active" : ""}`}
                                onClick={() => pickCandidate(singleSelected, c)}
                              >
                                {c.thumbnailUrl ? (
                                  <img src={c.thumbnailUrl} alt="" />
                                ) : (
                                  <div style={{ width: 30, height: 30, borderRadius: 5, background: "var(--surface)" }} />
                                )}
                                <div style={{ flex: 1, minWidth: 0 }}>
                                  <div className="cell-ellipsis" style={{ fontSize: 11.5, fontWeight: 500 }}>
                                    {c.metadata.title}
                                  </div>
                                  <div className="cell-ellipsis" style={{ fontSize: 10.5, color: "var(--text-sec)" }}>
                                    {[c.metadata.artist, c.metadata.album, c.metadata.year].filter(Boolean).join(" · ")}
                                  </div>
                                </div>
                                <div style={{ textAlign: "right", fontSize: 10, color: "var(--text-sec)" }}>
                                  <div style={{ fontWeight: 600 }}>{Math.round(c.score * 100)}%</div>
                                  <div>{c.source}</div>
                                </div>
                              </button>
                            ))}
                          </div>
                        )}

                        <FieldInput label="Title" value={singleSelected.draft.title} modified={diff.has("title")} onChange={(v) => updateSingleField(singleSelected.id, "title", v)} />
                        <FieldInput label="Artist" value={singleSelected.draft.artist} modified={diff.has("artist")} onChange={(v) => updateSingleField(singleSelected.id, "artist", v)} />
                        <FieldInput label="Album" value={singleSelected.draft.album} modified={diff.has("album")} onChange={(v) => updateSingleField(singleSelected.id, "album", v)} />
                        <FieldInput label="Album Artist" value={singleSelected.draft.albumArtist} modified={diff.has("albumArtist")} onChange={(v) => updateSingleField(singleSelected.id, "albumArtist", v)} />

                        <div className="grid-2">
                          <FieldInput label="Year" value={singleSelected.draft.year} modified={diff.has("year")} onChange={(v) => updateSingleField(singleSelected.id, "year", v)} />
                          <FieldInput label="Genre" value={singleSelected.draft.genre} modified={diff.has("genre")} onChange={(v) => updateSingleField(singleSelected.id, "genre", v)} />
                        </div>

                        <div className="grid-4">
                          <FieldInput label="Track" value={singleSelected.draft.trackNumber} modified={diff.has("trackNumber")} onChange={(v) => updateSingleField(singleSelected.id, "trackNumber", v)} />
                          <FieldInput label="Of" value={singleSelected.draft.trackTotal} modified={diff.has("trackTotal")} onChange={(v) => updateSingleField(singleSelected.id, "trackTotal", v)} />
                          <FieldInput label="Disc" value={singleSelected.draft.discNumber} modified={diff.has("discNumber")} onChange={(v) => updateSingleField(singleSelected.id, "discNumber", v)} />
                          <FieldInput label="BPM" value={singleSelected.draft.bpm} modified={diff.has("bpm")} onChange={(v) => updateSingleField(singleSelected.id, "bpm", v)} />
                        </div>

                        <FieldInput label="Composer" value={singleSelected.draft.composer} modified={diff.has("composer")} onChange={(v) => updateSingleField(singleSelected.id, "composer", v)} />
                        <FieldInput label="Comment" value={singleSelected.draft.comment} modified={diff.has("comment")} onChange={(v) => updateSingleField(singleSelected.id, "comment", v)} />

                        <div style={{ borderTop: "1px solid var(--hairline)", paddingTop: 10, fontSize: 11, color: "var(--text-ter)" }}>
                          <div style={{ color: "var(--text-sec)", fontWeight: 500, wordBreak: "break-all" }}>{singleSelected.fileName}</div>
                          <div style={{ marginTop: 4 }}>
                            {singleSelected.format} · {formatDuration(singleSelected.properties.duration)}
                            {singleSelected.properties.bitrateKbps > 0 ? ` · ${singleSelected.properties.bitrateKbps} kbps` : ""}
                            {singleSelected.properties.sampleRateHz > 0 ? ` · ${(singleSelected.properties.sampleRateHz / 1000).toFixed(1)} kHz` : ""}
                            {singleSelected.properties.fileSizeBytes > 0 ? ` · ${formatBytes(singleSelected.properties.fileSizeBytes)}` : ""}
                          </div>
                          {singleSelected.saveError && (
                            <div style={{ color: "var(--danger)", marginTop: 4 }}>Error: {singleSelected.saveError}</div>
                          )}
                        </div>
                      </>
                    );
                  })()}
                </>
              ) : selectedTracks.length > 1 ? (
                <>
                  <div>
                    <div style={{ fontSize: 14, fontWeight: 600 }}>Batch Edit</div>
                    <div style={{ fontSize: 12, color: "var(--text-sec)" }}>Selected tracks: {selectedTracks.length}</div>
                  </div>
                  <div style={{ display: "flex", gap: 6 }}>
                    <button className="btn btn-primary" style={{ flex: 1 }} onClick={() => startAutoTag(true)}>
                      <Sparkles size={13} /> Lookup Selected
                    </button>
                  </div>
                  <div style={{ display: "flex", gap: 6 }}>
                    <button className="btn" style={{ flex: 1 }} onClick={openCoverGallery}>
                      <ImagePlus size={13} /> Cover
                    </button>
                    <button className="btn" style={{ flex: 1 }} onClick={() => pickArtworkFile(selectedIds)}>
                      <FolderOpen size={13} /> From Disk
                    </button>
                  </div>
                  <div className="menu-sep" />
                  <BatchField label="Artist" field="artist" tracks={selectedTracks} onChange={updateBatchField} />
                  <BatchField label="Album" field="album" tracks={selectedTracks} onChange={updateBatchField} />
                  <BatchField label="Album Artist" field="albumArtist" tracks={selectedTracks} onChange={updateBatchField} />
                  <div className="grid-2">
                    <BatchField label="Year" field="year" tracks={selectedTracks} onChange={updateBatchField} />
                    <BatchField label="Genre" field="genre" tracks={selectedTracks} onChange={updateBatchField} />
                  </div>
                  <BatchField label="Comment" field="comment" tracks={selectedTracks} onChange={updateBatchField} />
                </>
              ) : (
                <div style={{ flex: 1, display: "flex", flexDirection: "column", alignItems: "center", justifyContent: "center", gap: 8, color: "var(--text-ter)", textAlign: "center" }}>
                  <Tag size={28} />
                  <div style={{ color: "var(--text-sec)", fontWeight: 500 }}>Select a Track</div>
                  <div style={{ fontSize: 11.5 }}>Click a track or select multiple with Ctrl / Shift</div>
                </div>
              )}
            </aside>
          )}
        </main>
      )}

      {/* Mini Player Bar */}
      <footer className="player-bar">
        {playingTrack ? (
          <>
            <button className="play-circle" onClick={() => togglePlay(playingTrack)}>
              {playingId === playingTrack.id && isPlaying ? <Pause size={12} fill="currentColor" /> : <Play size={12} fill="currentColor" />}
            </button>
            <div className="art-thumb" style={{ width: 28, height: 28, borderRadius: 5 }}>
              {playingTrack.draft.artwork ? <img src={playingTrack.draft.artwork.dataUrl} alt="" /> : <Music2 size={12} />}
            </div>
            <div style={{ maxWidth: 200, minWidth: 80 }}>
              <div className="cell-ellipsis" style={{ fontSize: 12, fontWeight: 500 }}>
                {playingTrack.draft.title || playingTrack.fileBaseName}
              </div>
              <div className="cell-ellipsis" style={{ fontSize: 10.5, color: "var(--text-sec)" }}>
                {playingTrack.draft.artist || "Unknown Artist"}
              </div>
            </div>
            <span style={{ fontSize: 10.5, color: "var(--text-sec)", fontVariantNumeric: "tabular-nums" }}>
              {formatDuration(playingId === playingTrack.id ? currentTime : 0)}
            </span>
            <input
              type="range"
              className="scrub"
              min={0}
              max={Math.max(1, playingId === playingTrack.id ? duration : playingTrack.properties.duration)}
              step={0.1}
              value={playingId === playingTrack.id ? currentTime : 0}
              onChange={(e) => {
                const v = Number(e.target.value);
                if (audioRef.current && playingId === playingTrack.id) {
                  audioRef.current.currentTime = v;
                  setCurrentTime(v);
                }
              }}
            />
            <span style={{ fontSize: 10.5, color: "var(--text-sec)", fontVariantNumeric: "tabular-nums" }}>
              {formatDuration(playingId === playingTrack.id ? duration : playingTrack.properties.duration)}
            </span>
          </>
        ) : (
          <span style={{ color: "var(--text-sec)", fontSize: 11.5 }}>Ready — drop tracks into the window</span>
        )}
        <div className="spacer" />
        {toast ? (
          <span className={`toast ${toast.isError ? "error" : ""}`}>{toast.text}</span>
        ) : tracks.length > 0 ? (
          <span style={{ color: "var(--text-sec)", fontSize: 11.5 }}>
            Tracks: {tracks.length}
            {modifiedCount > 0 ? ` · Modified: ${modifiedCount}` : ""}
          </span>
        ) : null}
      </footer>

      {/* Drag Overlay */}
      {isDragOver && tracks.length > 0 && (
        <div className="drop-overlay">
          <div className="drop-overlay-box">
            <Plus size={36} color="var(--accent)" />
            <span>Drop files or folders to add them to the list</span>
          </div>
        </div>
      )}

      {isImporting && (
        <div className="drop-overlay">
          <div className="drop-overlay-box" style={{ flexDirection: "row", gap: 12, padding: "14px 22px", borderWidth: 1 }}>
            <Loader2 size={18} className="spin" color="var(--accent)" />
            <span style={{ fontSize: 13.5 }}>Loading audio files…</span>
          </div>
        </div>
      )}

      {/* Cover Gallery Modal */}
      {showCoverModal && (
        <div className="modal-backdrop" onClick={() => setShowCoverModal(false)}>
          <div className="modal-card" style={{ height: 540 }} onClick={(e) => e.stopPropagation()}>
            <div style={{ padding: 16, display: "flex", justifyContent: "space-between", alignItems: "center", borderBottom: "1px solid var(--hairline)" }}>
              <div>
                <div style={{ fontSize: 15, fontWeight: 600 }}>HD Cover Art Search</div>
                <div style={{ fontSize: 12, color: "var(--text-sec)" }}>Click a cover to apply</div>
              </div>
              <button className="btn" onClick={() => setShowCoverModal(false)}>Done</button>
            </div>
            <div style={{ padding: "12px 16px", display: "flex", gap: 8, borderBottom: "1px solid var(--hairline)" }}>
              <input
                className="field-input"
                placeholder="Artist, album, or track…"
                value={coverQuery}
                onChange={(e) => setCoverQuery(e.target.value)}
                onKeyDown={(e) => { if (e.key === "Enter") runCoverSearch(coverQuery); }}
              />
              <button className="btn btn-primary" onClick={() => runCoverSearch(coverQuery)} disabled={coverLoading}>
                Search
              </button>
            </div>
            {coverLoading ? (
              <div style={{ flex: 1, display: "flex", alignItems: "center", justifyContent: "center", gap: 10, color: "var(--text-sec)" }}>
                <Loader2 size={18} className="spin" /> Searching iTunes & Deezer…
              </div>
            ) : (
              <div className="cover-grid">
                {coverResults.map((opt) => (
                  <button key={opt.id} className="cover-tile" onClick={() => applyCoverOption(opt)}>
                    <img src={opt.thumbnailUrl} alt={opt.title} />
                    <div className="cell-ellipsis" style={{ fontSize: 11.5, fontWeight: 500 }}>{opt.title}</div>
                    <div style={{ display: "flex", justifyContent: "space-between", fontSize: 10.5, color: "var(--text-sec)" }}>
                      <span className="cell-ellipsis">{opt.subtitle}</span>
                      <span>{opt.source}</span>
                    </div>
                  </button>
                ))}
              </div>
            )}
          </div>
        </div>
      )}

      {/* Filename -> Tags Modal */}
      {showFilenameModal && (
        <div className="modal-backdrop" onClick={() => setShowFilenameModal(false)}>
          <div className="modal-card" style={{ width: 520, padding: 18, gap: 12 }} onClick={(e) => e.stopPropagation()}>
            <div style={{ fontSize: 15, fontWeight: 600 }}>Tags from Filename</div>
            <label className="settings-row" style={{ padding: 0 }}>
              <span>Overwrite existing fields</span>
              <input type="checkbox" checked={fnOverwrite} onChange={(e) => setFnOverwrite(e.target.checked)} />
            </label>
            {selectedIds.size > 0 && (
              <label className="settings-row" style={{ padding: 0 }}>
                <span>Selected only ({selectedIds.size})</span>
                <input type="checkbox" checked={fnOnlySelected} onChange={(e) => setFnOnlySelected(e.target.checked)} />
              </label>
            )}
            <div style={{ display: "flex", justifyContent: "flex-end", gap: 8, marginTop: 8 }}>
              <button className="btn" onClick={() => setShowFilenameModal(false)}>Cancel</button>
              <button className="btn btn-primary" onClick={applyFilenameToTags}>Apply</button>
            </div>
          </div>
        </div>
      )}

      {/* Rename Files Modal */}
      {showRenameModal && (
        <div className="modal-backdrop" onClick={() => setShowRenameModal(false)}>
          <div className="modal-card" style={{ width: 560, padding: 18, gap: 12 }} onClick={(e) => e.stopPropagation()}>
            <div style={{ fontSize: 15, fontWeight: 600 }}>Rename Files from Tags</div>
            <div style={{ fontSize: 11.5, color: "var(--text-sec)" }}>
              Pattern (variables: {"{track}"}, {"{artist}"}, {"{title}"}, {"{album}"}, {"{year}"})
            </div>
            <input className="field-input" value={renameTemplate} onChange={(e) => setRenameTemplate(e.target.value)} />
            {selectedIds.size > 0 && (
              <label className="settings-row" style={{ padding: 0 }}>
                <span>Selected only ({selectedIds.size})</span>
                <input type="checkbox" checked={renameOnlySelected} onChange={(e) => setRenameOnlySelected(e.target.checked)} />
              </label>
            )}
            <div style={{ maxHeight: 190, overflowY: "auto", display: "flex", flexDirection: "column", gap: 5 }}>
              {(renameOnlySelected && selectedIds.size > 0 ? selectedTracks : tracks).slice(0, 8).map((t) => (
                <div key={t.id} style={{ padding: 7, borderRadius: 7, background: "var(--surface)", fontSize: 11 }}>
                  <div style={{ color: "var(--text-sec)" }}>{t.fileName}</div>
                  <div style={{ color: "var(--success)", fontWeight: 500 }}>→ {buildProposedFileName(t, renameTemplate)}</div>
                </div>
              ))}
            </div>
            <div style={{ display: "flex", justifyContent: "flex-end", gap: 8 }}>
              <button className="btn" onClick={() => setShowRenameModal(false)}>Cancel</button>
              <button className="btn btn-primary" onClick={applyRenameFiles}>Rename</button>
            </div>
          </div>
        </div>
      )}

      {/* Custom Search Query Modal */}
      {customQueryModal && (
        <div className="modal-backdrop" onClick={() => setCustomQueryModal(null)}>
          <div className="modal-card" style={{ width: 420, padding: 18, gap: 12 }} onClick={(e) => e.stopPropagation()}>
            <div style={{ fontSize: 14.5, fontWeight: 600 }}>Refine Search Query</div>
            <input
              className="field-input"
              autoFocus
              value={customQueryModal.query}
              onChange={(e) => setCustomQueryModal({ ...customQueryModal, query: e.target.value })}
              onKeyDown={(e) => {
                if (e.key === "Enter") {
                  const m = customQueryModal;
                  setCustomQueryModal(null);
                  lookupSingle(m.id, m.query);
                }
              }}
            />
            <div style={{ display: "flex", justifyContent: "flex-end", gap: 8 }}>
              <button className="btn" onClick={() => setCustomQueryModal(null)}>Cancel</button>
              <button
                className="btn btn-primary"
                onClick={() => {
                  const m = customQueryModal;
                  setCustomQueryModal(null);
                  lookupSingle(m.id, m.query);
                }}
              >
                Search
              </button>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}

function FieldInput({
  label,
  value,
  modified,
  onChange,
}: {
  label: string;
  value: string;
  modified: boolean;
  onChange: (val: string) => void;
}) {
  return (
    <div className="field-group">
      <div className={`field-label ${modified ? "modified" : ""}`}>
        <span>{label}</span>
        {modified && <span style={{ width: 5, height: 5, borderRadius: 99, background: "var(--accent)" }} />}
      </div>
      <input className={`field-input ${modified ? "modified" : ""}`} value={value} onChange={(e) => onChange(e.target.value)} />
    </div>
  );
}

function BatchField({
  label,
  field,
  tracks,
  onChange,
}: {
  label: string;
  field: EditableField;
  tracks: TrackState[];
  onChange: (field: EditableField, val: string) => void;
}) {
  const unique = new Set(tracks.map((t) => t.draft[field]));
  const mixed = unique.size > 1;
  const val = mixed ? "" : [...unique][0] ?? "";
  return (
    <div className="field-group">
      <div className="field-label">{label}</div>
      <input
        className="field-input"
        placeholder={mixed ? "Mixed values" : ""}
        value={val}
        onChange={(e) => onChange(field, e.target.value)}
      />
    </div>
  );
}
