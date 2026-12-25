import Foundation

public struct AutoTagOptions: Equatable, Sendable {
    public var overwriteExistingTags: Bool = true
    public var fetchArtwork: Bool = true
    public var useITunes: Bool = true
    public var useDeezer: Bool = true
    public var useMusicBrainzFallback: Bool = true
    public var minimumConfidence: Double = 0.48
    public var maxConcurrency: Int = 10

    public init() {}
}

public struct TrackLookupResult: Sendable {
    public let trackID: UUID
    public let bestCandidate: SearchCandidate?
    public let allCandidates: [SearchCandidate]
    public let enrichedMetadata: AudioMetadata?
    public let errorMessage: String?
}

public enum BatchAutoTagger {
    /// Looks up a single track across configured providers, downloads HD cover art, and enriches metadata
    public static func lookupSingle(
        track: AudioTrack,
        options: AutoTagOptions,
        customQuery: String? = nil
    ) async -> TrackLookupResult {
        var query = FilenameParser.extractQuery(for: track)
        if let custom = customQuery?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            if let split = FilenameParser.splitArtistTitle(custom) {
                query.artist = split.artist
                query.title = split.title
            } else {
                query.artist = ""
                query.title = custom
            }
        }

        guard !query.searchQuery.isEmpty else {
            return TrackLookupResult(
                trackID: track.id,
                bestCandidate: nil,
                allCandidates: [],
                enrichedMetadata: nil,
                errorMessage: "Not enough data to search"
            )
        }

        let finalQuery = query

        // Fast parallel query: iTunes + Deezer simultaneously
        async let itunesResults: [SearchCandidate] = options.useITunes
            ? OnlineProviders.searchITunes(query: finalQuery, trackDuration: track.properties.duration, limit: 10)
            : []
        async let deezerResults: [SearchCandidate] = options.useDeezer
            ? OnlineProviders.searchDeezer(query: finalQuery, trackDuration: track.properties.duration, limit: 10)
            : []

        var all = await (itunesResults + deezerResults)

        // Sort by score descending
        all.sort { $0.score > $1.score }

        // MusicBrainz fallback if no high-confidence hit yet
        let topScore = all.first?.score ?? 0
        if options.useMusicBrainzFallback && topScore < 0.72 && !Task.isCancelled {
            let mbResults = await OnlineProviders.searchMusicBrainz(query: finalQuery, trackDuration: track.properties.duration, limit: 6)
            all.append(contentsOf: mbResults)
            all.sort { $0.score > $1.score }
        }

        // Deduplicate very similar candidates (same normalized title + artist + album)
        let deduped = deduplicateCandidates(all)
        let topCandidates = Array(deduped.prefix(8))

        guard let best = topCandidates.first, best.score >= options.minimumConfidence else {
            return TrackLookupResult(
                trackID: track.id,
                bestCandidate: nil,
                allCandidates: topCandidates,
                enrichedMetadata: nil,
                errorMessage: nil
            )
        }

        let enriched = await buildEnrichedMetadata(for: best, allCandidates: topCandidates, fetchArtwork: options.fetchArtwork)

        return TrackLookupResult(
            trackID: track.id,
            bestCandidate: best,
            allCandidates: topCandidates,
            enrichedMetadata: enriched,
            errorMessage: nil
        )
    }

    /// Enriches a selected candidate with full artwork & cross-provider fields (e.g. BPM/Year/Genre)
    public static func buildEnrichedMetadata(
        for candidate: SearchCandidate,
        allCandidates: [SearchCandidate],
        fetchArtwork: Bool
    ) async -> AudioMetadata {
        var meta = candidate.metadata

        // Cross-enrich missing fields from other high-scoring candidates of the same song
        for alt in allCandidates where alt.id != candidate.id && alt.score >= candidate.score - 0.12 {
            if meta.year.isEmpty && !alt.metadata.year.isEmpty { meta.year = alt.metadata.year }
            if meta.genre.isEmpty && !alt.metadata.genre.isEmpty { meta.genre = alt.metadata.genre }
            if meta.bpm.isEmpty && !alt.metadata.bpm.isEmpty { meta.bpm = alt.metadata.bpm }
            if meta.isrc.isEmpty && !alt.metadata.isrc.isEmpty { meta.isrc = alt.metadata.isrc }
            if meta.trackNumber.isEmpty && !alt.metadata.trackNumber.isEmpty { meta.trackNumber = alt.metadata.trackNumber }
            if meta.trackTotal.isEmpty && !alt.metadata.trackTotal.isEmpty { meta.trackTotal = alt.metadata.trackTotal }
            if meta.albumArtist.isEmpty && !alt.metadata.albumArtist.isEmpty { meta.albumArtist = alt.metadata.albumArtist }
        }

        // If winner is Deezer and still missing year/genre/bpm, fetch Deezer detail
        if candidate.source == .deezer && (meta.year.isEmpty || meta.genre.isEmpty || meta.bpm.isEmpty) {
            let detail = await OnlineProviders.enrichDeezerTrack(trackID: candidate.id, albumID: candidate.releaseID)
            if meta.year.isEmpty, let y = detail.year { meta.year = y }
            if meta.genre.isEmpty, let g = detail.genre { meta.genre = g }
            if meta.trackTotal.isEmpty, let t = detail.trackTotal { meta.trackTotal = t }
            if meta.bpm.isEmpty, let b = detail.bpm { meta.bpm = b }
            if meta.trackNumber.isEmpty, let p = detail.trackPos { meta.trackNumber = p }
        }

        if fetchArtwork {
            let artworkURLs = ([candidate.artworkURL] + allCandidates.map(\.artworkURL)).compactMap { $0 }
            for artURL in artworkURLs {
                if let art = await ArtworkImageCache.shared.fetchArtwork(from: artURL) {
                    meta.artwork = art
                    break
                }
            }
        }

        return meta
    }

    /// Runs high-speed parallel auto-tagging across 100+ tracks with bounded concurrency
    public static func lookupBatch(
        tracks: [AudioTrack],
        options: AutoTagOptions,
        onTrackStart: @escaping @Sendable (UUID) async -> Void,
        onTrackComplete: @escaping @Sendable (TrackLookupResult) async -> Void
    ) async {
        guard !tracks.isEmpty else { return }
        let concurrency = max(1, min(options.maxConcurrency, 16))

        await withTaskGroup(of: Void.self) { group in
            var nextIndex = 0

            func enqueueNext() {
                guard nextIndex < tracks.count, !Task.isCancelled else { return }
                let track = tracks[nextIndex]
                nextIndex += 1
                group.addTask {
                    guard !Task.isCancelled else { return }
                    await onTrackStart(track.id)
                    let result = await lookupSingle(track: track, options: options)
                    guard !Task.isCancelled else { return }
                    await onTrackComplete(result)
                }
            }

            for _ in 0..<min(concurrency, tracks.count) {
                enqueueNext()
            }

            while await group.next() != nil {
                enqueueNext()
            }
        }
    }

    private static func deduplicateCandidates(_ sorted: [SearchCandidate]) -> [SearchCandidate] {
        var seen = Set<String>()
        var result: [SearchCandidate] = []
        for cand in sorted {
            let key = "\(MetadataMatcher.normalize(cand.metadata.artist))|\(MetadataMatcher.normalize(cand.metadata.title))|\(MetadataMatcher.normalize(cand.metadata.album))|\(cand.source.rawValue)"
            if seen.insert(key).inserted {
                result.append(cand)
            }
        }
        return result
    }
}
