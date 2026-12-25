import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

public enum TrackFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case modified = "Modified"
    case missingArtwork = "No Cover"
    case notFound = "Not Found"

    public var id: String { rawValue }
}

public struct ToastMessage: Equatable, Identifiable {
    public let id = UUID()
    public let text: String
    public let isError: Bool
}

@MainActor
@Observable
public final class AppStore {
    public var tracks: [AudioTrack] = []
    public var selectedIDs: Set<UUID> = []
    public var lastClickedID: UUID? = nil

    public var searchQuery: String = ""
    public var activeFilter: TrackFilter = .all
    public var autoTagOptions = AutoTagOptions()

    // Batch auto-tag progress
    public var isAutoTagging: Bool = false
    public var autoTagCompleted: Int = 0
    public var autoTagTotal: Int = 0
    public var autoTagFound: Int = 0
    private var autoTagTask: Task<Void, Never>? = nil

    // Import / Save state
    public var isImporting: Bool = false
    public var isSaving: Bool = false
    public var toast: ToastMessage? = nil
    private var toastDismissTask: Task<Void, Never>? = nil

    // Sheet toggles
    public var showInspector: Bool = true
    public var showCoverGallery: Bool = false
    public var showFilenameToTagsSheet: Bool = false
    public var showRenameFilesSheet: Bool = false
    public var showSearchOptionsPopover: Bool = false

    public let player = AudioPlayerService()

    public init() {}

    // MARK: - Computed Views & Counters

    public var filteredTracks: [AudioTrack] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return tracks.filter { track in
            switch activeFilter {
            case .all: break
            case .modified: if !track.hasChanges { return false }
            case .missingArtwork: if track.draft.artwork != nil { return false }
            case .notFound: if !track.status.isNotFound { return false }
            }

            if q.isEmpty { return true }
            return track.draft.title.lowercased().contains(q)
                || track.draft.artist.lowercased().contains(q)
                || track.draft.album.lowercased().contains(q)
                || track.draft.genre.lowercased().contains(q)
                || track.fileName.lowercased().contains(q)
        }
    }

    public var selectedTracks: [AudioTrack] {
        tracks.filter { selectedIDs.contains($0.id) }
    }

    public var singleSelectedTrack: AudioTrack? {
        guard selectedIDs.count == 1, let id = selectedIDs.first else { return nil }
        return tracks.first { $0.id == id }
    }

    public var modifiedCount: Int {
        tracks.reduce(0) { $0 + ($1.hasChanges ? 1 : 0) }
    }

    public var missingArtworkCount: Int {
        tracks.reduce(0) { $0 + ($1.draft.artwork == nil ? 1 : 0) }
    }

    public var notFoundCount: Int {
        tracks.reduce(0) { $0 + ($1.status.isNotFound ? 1 : 0) }
    }

    public var playingTrack: AudioTrack? {
        guard let id = player.currentTrackID else { return nil }
        return tracks.first { $0.id == id }
    }

    // MARK: - Toast Notification

    public func showToast(_ text: String, isError: Bool = false) {
        toastDismissTask?.cancel()
        toast = ToastMessage(text: text, isError: isError)
        toastDismissTask = Task {
            try? await Task.sleep(nanoseconds: 3_600_000_000)
            if !Task.isCancelled {
                toast = nil
            }
        }
    }

    // MARK: - File Import (Files & Recursive Folders)

    public func presentOpenPanel(foldersOnly: Bool = false) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = !foldersOnly
        panel.message = foldersOnly
            ? "Select folders with audio files"
            : "Select audio files or music folders"
        panel.prompt = "Add"
        if !foldersOnly {
            panel.allowedContentTypes = [
                .audio,
                UTType(filenameExtension: "flac") ?? .audio,
                UTType(filenameExtension: "ogg") ?? .audio,
                UTType(filenameExtension: "opus") ?? .audio
            ]
        }

        if panel.runModal() == .OK {
            Task {
                await importURLs(panel.urls)
            }
        }
    }

    public func importURLs(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        isImporting = true
        defer { isImporting = false }

        let existingPaths = Set(tracks.map { $0.url.standardizedFileURL.path })
        let discovered: [URL] = await Task.detached(priority: .userInitiated) {
            Self.collectAudioFiles(from: urls)
        }.value

        let newURLs = discovered.filter { !existingPaths.contains($0.standardizedFileURL.path) }
        guard !newURLs.isEmpty else {
            if !discovered.isEmpty {
                showToast("These files are already in the list")
            } else {
                showToast("No supported audio files found", isError: true)
            }
            return
        }

        // Load tags concurrently in batches for instant 100+ track loading
        let loaded: [AudioTrack] = await withTaskGroup(of: (Int, AudioTrack?).self) { group in
            for (idx, url) in newURLs.enumerated() {
                group.addTask {
                    let track = try? await AudioTagEngine.loadTrack(from: url)
                    return (idx, track)
                }
            }
            var indexed: [(Int, AudioTrack)] = []
            for await (idx, track) in group {
                if let track { indexed.append((idx, track)) }
            }
            return indexed.sorted { $0.0 < $1.0 }.map(\.1)
        }

        tracks.append(contentsOf: loaded)
        if selectedIDs.isEmpty, let first = loaded.first {
            selectedIDs = [first.id]
            lastClickedID = first.id
        }

        showToast("Added tracks: \(loaded.count)")
    }

    private nonisolated static func collectAudioFiles(from urls: [URL]) -> [URL] {
        let fm = FileManager.default
        var result: [URL] = []

        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if let enumerator = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                ) {
                    var folderFiles: [URL] = []
                    for case let fileURL as URL in enumerator {
                        if AudioFormat.supportedExtensions.contains(fileURL.pathExtension.lowercased()) {
                            folderFiles.append(fileURL)
                        }
                    }
                    folderFiles.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                    result.append(contentsOf: folderFiles)
                }
            } else if AudioFormat.supportedExtensions.contains(url.pathExtension.lowercased()) {
                result.append(url)
            }
        }
        return result
    }

    // MARK: - Selection Helpers

    public func handleRowClick(trackID: UUID, isCommandPressed: Bool, isShiftPressed: Bool) {
        let visible = filteredTracks
        if isShiftPressed, let anchorID = lastClickedID,
           let startIdx = visible.firstIndex(where: { $0.id == anchorID }),
           let endIdx = visible.firstIndex(where: { $0.id == trackID }) {
            let low = min(startIdx, endIdx)
            let high = max(startIdx, endIdx)
            let rangeIDs = visible[low...high].map(\.id)
            if isCommandPressed {
                selectedIDs.formUnion(rangeIDs)
            } else {
                selectedIDs = Set(rangeIDs)
            }
        } else if isCommandPressed {
            if selectedIDs.contains(trackID) {
                selectedIDs.remove(trackID)
            } else {
                selectedIDs.insert(trackID)
            }
            lastClickedID = trackID
        } else {
            selectedIDs = [trackID]
            lastClickedID = trackID
        }
    }

    public func selectAll() {
        selectedIDs = Set(filteredTracks.map(\.id))
    }

    public func selectAdjacent(delta: Int) {
        let visible = filteredTracks
        guard !visible.isEmpty else { return }
        if let currentID = lastClickedID ?? selectedIDs.first,
           let idx = visible.firstIndex(where: { $0.id == currentID }) {
            let nextIdx = max(0, min(visible.count - 1, idx + delta))
            let nextID = visible[nextIdx].id
            selectedIDs = [nextID]
            lastClickedID = nextID
        } else {
            let first = visible[0].id
            selectedIDs = [first]
            lastClickedID = first
        }
    }

    public func removeSelectedFromList() {
        guard !selectedIDs.isEmpty else { return }
        if let playing = player.currentTrackID, selectedIDs.contains(playing) {
            player.stop()
        }
        tracks.removeAll { selectedIDs.contains($0.id) }
        selectedIDs.removeAll()
    }

    public func clearAllTracks() {
        cancelAutoTagging()
        player.stop()
        tracks.removeAll()
        selectedIDs.removeAll()
        lastClickedID = nil
    }

    // MARK: - Auto-Tagging (Batch & Single)

    public func startAutoTagging(onlySelected: Bool = false) {
        cancelAutoTagging()

        let targets: [AudioTrack]
        if onlySelected && !selectedIDs.isEmpty {
            targets = selectedTracks
        } else {
            targets = tracks
        }
        guard !targets.isEmpty else { return }

        isAutoTagging = true
        autoTagCompleted = 0
        autoTagTotal = targets.count
        autoTagFound = 0

        let options = autoTagOptions
        let startTime = Date()

        autoTagTask = Task {
            await BatchAutoTagger.lookupBatch(
                tracks: targets,
                options: options,
                onTrackStart: { [weak self] id in
                    await MainActor.run {
                        guard let self, let idx = self.tracks.firstIndex(where: { $0.id == id }) else { return }
                        self.tracks[idx].status = .searching
                    }
                },
                onTrackComplete: { [weak self] result in
                    await MainActor.run {
                        self?.applyLookupResult(result, options: options)
                    }
                }
            )

            await MainActor.run {
                let elapsed = Date().timeIntervalSince(startTime)
                let wasCancelled = Task.isCancelled
                self.isAutoTagging = false
                self.autoTagTask = nil
                if !wasCancelled {
                    self.showToast(
                        String(format: "Found %d of %d tracks in %.1f s", self.autoTagFound, self.autoTagTotal, elapsed)
                    )
                }
            }
        }
    }

    public func cancelAutoTagging() {
        autoTagTask?.cancel()
        autoTagTask = nil
        if isAutoTagging {
            isAutoTagging = false
            for idx in tracks.indices where tracks[idx].status.isSearching {
                tracks[idx].status = .idle
            }
            showToast("Search stopped")
        }
    }

    public func lookupSingleTrack(id: UUID, customQuery: String? = nil) {
        guard let idx = tracks.firstIndex(where: { $0.id == id }) else { return }
        let track = tracks[idx]
        let options = autoTagOptions
        tracks[idx].status = .searching

        Task {
            let result = await BatchAutoTagger.lookupSingle(track: track, options: options, customQuery: customQuery)
            await MainActor.run {
                self.applyLookupResult(result, options: options, incrementCounters: false)
                if result.bestCandidate != nil {
                    self.showToast("Tags and cover art updated")
                } else {
                    self.showToast("No matches found — try refining the query", isError: true)
                }
            }
        }
    }

    private func applyLookupResult(_ result: TrackLookupResult, options: AutoTagOptions, incrementCounters: Bool = true) {
        guard let idx = tracks.firstIndex(where: { $0.id == result.trackID }) else { return }
        if incrementCounters {
            autoTagCompleted += 1
        }
        tracks[idx].candidates = result.allCandidates

        if let best = result.bestCandidate, let enriched = result.enrichedMetadata {
            tracks[idx].draft = tracks[idx].draft.merged(
                with: enriched,
                overwriteExisting: options.overwriteExistingTags,
                includeArtwork: options.fetchArtwork
            )
            tracks[idx].selectedCandidateID = best.id
            tracks[idx].status = .matched(confidence: best.score, source: best.source)
            if incrementCounters {
                autoTagFound += 1
            }
        } else if let err = result.errorMessage {
            tracks[idx].status = .error(err)
        } else {
            tracks[idx].status = .notFound
        }
    }

    /// Switches a track to one of its alternative search candidates in 1 click
    public func selectCandidate(_ candidate: SearchCandidate, for trackID: UUID) {
        guard let idx = tracks.firstIndex(where: { $0.id == trackID }) else { return }
        let allCandidates = tracks[idx].candidates
        tracks[idx].selectedCandidateID = candidate.id
        tracks[idx].status = .matched(confidence: candidate.score, source: candidate.source)

        Task {
            let enriched = await BatchAutoTagger.buildEnrichedMetadata(
                for: candidate,
                allCandidates: allCandidates,
                fetchArtwork: true
            )
            await MainActor.run {
                guard let currentIdx = self.tracks.firstIndex(where: { $0.id == trackID }) else { return }
                self.tracks[currentIdx].draft = self.tracks[currentIdx].draft.merged(
                    with: enriched,
                    overwriteExisting: true,
                    includeArtwork: true
                )
            }
        }
    }

    // MARK: - Manual & Batch Editing

    public func updateField(_ field: TagField, value: String, for trackID: UUID) {
        guard let idx = tracks.firstIndex(where: { $0.id == trackID }) else { return }
        tracks[idx].draft.setValue(value, for: field)
    }

    public func updateFieldForSelected(_ field: TagField, value: String) {
        for idx in tracks.indices where selectedIDs.contains(tracks[idx].id) {
            tracks[idx].draft.setValue(value, for: field)
        }
    }

    public func setArtwork(_ artwork: ArtworkData?, for trackIDs: Set<UUID>) {
        let normalized = artwork?.normalizedForEmbedding(maxDimension: 1200)
        for idx in tracks.indices where trackIDs.contains(tracks[idx].id) {
            tracks[idx].draft.artwork = normalized
        }
    }

    public func setArtworkFromURL(_ url: URL, for trackIDs: Set<UUID>) {
        if url.isFileURL {
            if let data = try? Data(contentsOf: url), data.count > 32 {
                setArtwork(ArtworkData(data: data), for: trackIDs)
                showToast("Cover art applied")
            }
        } else {
            Task {
                if let art = await ArtworkImageCache.shared.fetchArtwork(from: url) {
                    await MainActor.run {
                        self.setArtwork(art, for: trackIDs)
                        self.showToast("HD cover art applied (\(art.resolutionText))")
                    }
                }
            }
        }
    }

    public func revertTracks(ids: Set<UUID>? = nil) {
        let targetIDs = ids ?? Set(tracks.map(\.id))
        var count = 0
        for idx in tracks.indices where targetIDs.contains(tracks[idx].id) {
            if tracks[idx].hasChanges {
                tracks[idx].draft = tracks[idx].original
                tracks[idx].status = .idle
                tracks[idx].selectedCandidateID = nil
                count += 1
            }
        }
        if count > 0 {
            showToast("Reverted changes for \(count) track(s)")
        }
    }

    public func numberSelectedTracks() {
        let targetIndices = tracks.indices.filter { selectedIDs.isEmpty || selectedIDs.contains(tracks[$0].id) }
        let total = targetIndices.count
        guard total > 0 else { return }
        for (order, idx) in targetIndices.enumerated() {
            tracks[idx].draft.trackNumber = "\(order + 1)"
            tracks[idx].draft.trackTotal = "\(total)"
        }
        showToast("Numbered tracks: \(total)")
    }

    public func cleanJunkFromTracks(onlySelected: Bool) {
        let targets = tracks.indices.filter { !onlySelected || selectedIDs.contains(tracks[$0].id) }
        for idx in targets {
            tracks[idx].draft = FilenameParser.cleanMetadata(tracks[idx].draft)
        }
        showToast("Cleaned junk characters and URLs (\(targets.count))")
    }

    public func applyFilenamePattern(_ pattern: FilenameParser.FilenamePattern, overwrite: Bool, onlySelected: Bool) {
        let targets = tracks.indices.filter { !onlySelected || selectedIDs.contains(tracks[$0].id) }
        for idx in targets {
            tracks[idx].draft = FilenameParser.applyPattern(pattern, to: tracks[idx], overwrite: overwrite)
        }
        showToast("Extracted tags from filenames (\(targets.count))")
    }

    public func renameFiles(template: String, onlySelected: Bool) {
        let targets = tracks.indices.filter { !onlySelected || selectedIDs.contains(tracks[$0].id) }
        let fm = FileManager.default
        var renamed = 0
        var failed = 0

        for idx in targets {
            let oldURL = tracks[idx].url
            let newName = FilenameParser.proposedFileName(for: tracks[idx], template: template)
            guard newName != oldURL.lastPathComponent else { continue }
            var destURL = oldURL.deletingLastPathComponent().appendingPathComponent(newName)

            // Handle collision cleanly
            if fm.fileExists(atPath: destURL.path) && destURL.standardizedFileURL != oldURL.standardizedFileURL {
                let base = destURL.deletingPathExtension().lastPathComponent
                let ext = destURL.pathExtension
                var suffix = 2
                while fm.fileExists(atPath: destURL.path) {
                    destURL = oldURL.deletingLastPathComponent().appendingPathComponent("\(base) (\(suffix)).\(ext)")
                    suffix += 1
                }
            }

            do {
                try fm.moveItem(at: oldURL, to: destURL)
                tracks[idx].url = destURL
                renamed += 1
            } catch {
                failed += 1
            }
        }

        if failed > 0 {
            showToast("Renamed: \(renamed), failed: \(failed)", isError: true)
        } else if renamed > 0 {
            showToast("Renamed files: \(renamed)")
        } else {
            showToast("Filenames already match the pattern")
        }
    }

    // MARK: - Save All Modified Tracks

    public func saveAllModified() {
        let dirtyTracks = tracks.filter(\.hasChanges)
        guard !dirtyTracks.isEmpty else {
            showToast("No unsaved changes")
            return
        }

        isSaving = true
        let startTime = Date()

        // Pause playback if playing a file we're about to overwrite
        let wasPlayingID = player.currentTrackID
        if let playingID = wasPlayingID, dirtyTracks.contains(where: { $0.id == playingID }) {
            player.stop()
        }

        Task {
            let results: [(UUID, Error?)] = await withTaskGroup(of: (UUID, Error?).self) { group in
                for track in dirtyTracks {
                    group.addTask {
                        do {
                            try AudioTagEngine.saveTrack(metadata: track.draft, format: track.format, to: track.url)
                            return (track.id, nil)
                        } catch {
                            return (track.id, error)
                        }
                    }
                }
                var collected: [(UUID, Error?)] = []
                for await item in group {
                    collected.append(item)
                }
                return collected
            }

            await MainActor.run {
                var savedCount = 0
                var errorCount = 0
                let now = Date()

                for (id, error) in results {
                    guard let idx = self.tracks.firstIndex(where: { $0.id == id }) else { continue }
                    if let error {
                        self.tracks[idx].saveError = error.localizedDescription
                        errorCount += 1
                    } else {
                        self.tracks[idx].original = self.tracks[idx].draft
                        self.tracks[idx].saveError = nil
                        self.tracks[idx].lastSavedDate = now
                        savedCount += 1
                    }
                }

                self.isSaving = false
                let elapsed = Date().timeIntervalSince(startTime)
                if errorCount > 0 {
                    self.showToast("Saved: \(savedCount), errors: \(errorCount)", isError: true)
                } else {
                    self.showToast(String(format: "Saved %d track(s) in %.2f s", savedCount, elapsed))
                }
            }
        }
    }
}
