import Foundation

public enum MetadataSource: String, CaseIterable, Identifiable, Sendable {
    case itunes = "iTunes"
    case deezer = "Deezer"
    case musicBrainz = "MusicBrainz"

    public var id: String { rawValue }

    public var badgeColorName: String {
        switch self {
        case .itunes: return "pink"
        case .deezer: return "purple"
        case .musicBrainz: return "orange"
        }
    }
}

public struct SearchCandidate: Identifiable, Equatable, Sendable {
    public let id: String
    public let source: MetadataSource
    public let metadata: AudioMetadata
    public let artworkURL: URL?
    public let thumbnailURL: URL?
    public let duration: TimeInterval?
    public let score: Double // 0.0 ... 1.0
    public let releaseID: String?
    public let isCompilation: Bool

    public init(
        id: String = UUID().uuidString,
        source: MetadataSource,
        metadata: AudioMetadata,
        artworkURL: URL? = nil,
        thumbnailURL: URL? = nil,
        duration: TimeInterval? = nil,
        score: Double = 0,
        releaseID: String? = nil,
        isCompilation: Bool = false
    ) {
        self.id = id
        self.source = source
        self.metadata = metadata
        self.artworkURL = artworkURL
        self.thumbnailURL = thumbnailURL
        self.duration = duration
        self.score = score
        self.releaseID = releaseID
        self.isCompilation = isCompilation
    }

    public var confidencePercent: Int {
        Int((min(max(score, 0), 1) * 100).rounded())
    }
}

public struct CoverArtOption: Identifiable, Equatable, Sendable {
    public let id: String
    public let source: MetadataSource
    public let title: String
    public let subtitle: String
    public let thumbnailURL: URL
    public let fullResURL: URL

    public init(
        id: String = UUID().uuidString,
        source: MetadataSource,
        title: String,
        subtitle: String,
        thumbnailURL: URL,
        fullResURL: URL
    ) {
        self.id = id
        self.source = source
        self.title = title
        self.subtitle = subtitle
        self.thumbnailURL = thumbnailURL
        self.fullResURL = fullResURL
    }
}
