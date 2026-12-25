import Foundation

public enum AudioFormat: String, CaseIterable, Sendable {
    case mp3 = "MP3"
    case flac = "FLAC"
    case m4a = "M4A"
    case wav = "WAV"
    case aiff = "AIFF"
    case ogg = "OGG"
    case opus = "OPUS"

    public static func from(url: URL) -> AudioFormat? {
        switch url.pathExtension.lowercased() {
        case "mp3": return .mp3
        case "flac": return .flac
        case "m4a", "mp4", "m4b", "alac", "aac": return .m4a
        case "wav", "wave": return .wav
        case "aif", "aiff", "aifc": return .aiff
        case "ogg", "oga": return .ogg
        case "opus": return .opus
        default: return nil
        }
    }

    public static let supportedExtensions: Set<String> = [
        "mp3", "flac", "m4a", "mp4", "m4b", "alac", "wav", "wave", "aif", "aiff", "aifc", "ogg", "oga", "opus"
    ]
}

public enum TrackLookupStatus: Equatable, Sendable {
    case idle
    case searching
    case matched(confidence: Double, source: MetadataSource)
    case notFound
    case error(String)

    public var isSearching: Bool {
        if case .searching = self { return true }
        return false
    }

    public var isMatched: Bool {
        if case .matched = self { return true }
        return false
    }

    public var isNotFound: Bool {
        if case .notFound = self { return true }
        return false
    }
}

public struct AudioProperties: Equatable, Sendable {
    public var duration: TimeInterval = 0
    public var bitrateKbps: Int = 0
    public var sampleRateHz: Int = 0
    public var channels: Int = 0
    public var fileSizeBytes: Int64 = 0

    public var formattedDuration: String {
        guard duration.isFinite && duration > 0 else { return "—:—" }
        let totalSeconds = Int(duration.rounded())
        let mins = totalSeconds / 60
        let secs = totalSeconds % 60
        return String(format: "%d:%02d", mins, secs)
    }

    public var technicalSummary: String {
        var parts: [String] = []
        if bitrateKbps > 0 { parts.append("\(bitrateKbps) kbps") }
        if sampleRateHz > 0 {
            let khz = Double(sampleRateHz) / 1000.0
            if khz.truncatingRemainder(dividingBy: 1) == 0 {
                parts.append("\(Int(khz)) kHz")
            } else {
                parts.append(String(format: "%.1f kHz", khz))
            }
        }
        if fileSizeBytes > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }
}

public struct AudioTrack: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var url: URL
    public let format: AudioFormat
    public var properties: AudioProperties

    /// Tags currently persisted on disk
    public var original: AudioMetadata
    /// Current editable / staged tags in memory
    public var draft: AudioMetadata

    public var status: TrackLookupStatus = .idle
    public var candidates: [SearchCandidate] = []
    public var selectedCandidateID: String? = nil
    public var lastSavedDate: Date? = nil
    public var saveError: String? = nil

    public init(
        id: UUID = UUID(),
        url: URL,
        format: AudioFormat,
        properties: AudioProperties,
        metadata: AudioMetadata
    ) {
        self.id = id
        self.url = url
        self.format = format
        self.properties = properties
        self.original = metadata
        self.draft = metadata
    }

    public var fileName: String {
        url.lastPathComponent
    }

    public var fileBaseName: String {
        url.deletingPathExtension().lastPathComponent
    }

    public var parentFolderName: String {
        url.deletingLastPathComponent().lastPathComponent
    }

    public var modifiedFields: Set<TagField> {
        draft.modifiedFields(comparedTo: original)
    }

    public var hasChanges: Bool {
        !modifiedFields.isEmpty
    }

    public var displayTitle: String {
        let t = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? fileBaseName : t
    }

    public var displayArtist: String {
        let a = draft.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        return a.isEmpty ? "Unknown Artist" : a
    }
}
