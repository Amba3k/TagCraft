import AppKit
import CryptoKit
import Foundation
import ImageIO

public enum TagField: String, CaseIterable, Hashable, Sendable {
    case title
    case artist
    case album
    case albumArtist
    case year
    case genre
    case trackNumber
    case trackTotal
    case discNumber
    case discTotal
    case bpm
    case comment
    case composer
    case isrc
    case artwork

    public var label: String {
        switch self {
        case .title: return "Title"
        case .artist: return "Artist"
        case .album: return "Album"
        case .albumArtist: return "Album Artist"
        case .year: return "Year"
        case .genre: return "Genre"
        case .trackNumber: return "Track"
        case .trackTotal: return "Total Tracks"
        case .discNumber: return "Disc"
        case .discTotal: return "Total Discs"
        case .bpm: return "BPM"
        case .comment: return "Comment"
        case .composer: return "Composer"
        case .isrc: return "ISRC"
        case .artwork: return "Artwork"
        }
    }
}

public struct ArtworkData: Equatable, Hashable, Sendable {
    public let data: Data
    public let mimeType: String
    public let width: Int
    public let height: Int
    public let contentHash: String

    public init(data: Data, mimeType: String? = nil) {
        self.data = data
        self.mimeType = mimeType ?? Self.detectMimeType(data)
        let dims = Self.detectDimensions(data)
        self.width = dims.width
        self.height = dims.height
        let digest = SHA256.hash(data: data)
        self.contentHash = digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    public static func == (lhs: ArtworkData, rhs: ArtworkData) -> Bool {
        lhs.contentHash == rhs.contentHash && lhs.data.count == rhs.data.count
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(contentHash)
        hasher.combine(data.count)
    }

    public var resolutionText: String {
        if width > 0 && height > 0 {
            return "\(width)×\(height)"
        }
        return ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
    }

    public var sizeText: String {
        ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
    }

    public var isPNG: Bool {
        mimeType.lowercased().contains("png")
    }

    public static func detectMimeType(_ data: Data) -> String {
        if data.count >= 8 {
            let bytes = [UInt8](data.prefix(8))
            if bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 {
                return "image/png"
            }
            if bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF {
                return "image/jpeg"
            }
            if bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 {
                return "image/webp"
            }
        }
        return "image/jpeg"
    }

    public static func detectDimensions(_ data: Data) -> (width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int
        else {
            return (0, 0)
        }
        return (w, h)
    }

    /// Ensures cover art is JPEG or PNG (converts WebP/HEIC/TIFF to high-quality JPEG for maximum player compatibility)
    public func normalizedForEmbedding(maxDimension: Int = 1200) -> ArtworkData {
        let needsConversion = (mimeType != "image/jpeg" && mimeType != "image/png")
        let needsResize = max(width, height) > maxDimension && maxDimension > 0

        guard needsConversion || needsResize else { return self }
        guard let image = NSImage(data: data),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return self }

        let targetSize: CGSize
        if needsResize {
            let ratio = Double(maxDimension) / Double(max(cgImage.width, cgImage.height))
            targetSize = CGSize(
                width: max(1, Int(Double(cgImage.width) * ratio)),
                height: max(1, Int(Double(cgImage.height) * ratio))
            )
        } else {
            targetSize = CGSize(width: cgImage.width, height: cgImage.height)
        }

        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(targetSize.width),
            pixelsHigh: Int(targetSize.height),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        guard let rep else { return self }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        NSImage(cgImage: cgImage, size: targetSize).draw(in: NSRect(origin: .zero, size: targetSize))
        NSGraphicsContext.restoreGraphicsState()

        if let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.90]) {
            return ArtworkData(data: jpeg, mimeType: "image/jpeg")
        }
        return self
    }
}

public struct AudioMetadata: Equatable, Sendable {
    public var title: String = ""
    public var artist: String = ""
    public var album: String = ""
    public var albumArtist: String = ""
    public var year: String = ""
    public var genre: String = ""
    public var trackNumber: String = ""
    public var trackTotal: String = ""
    public var discNumber: String = ""
    public var discTotal: String = ""
    public var bpm: String = ""
    public var comment: String = ""
    public var composer: String = ""
    public var isrc: String = ""
    public var artwork: ArtworkData? = nil

    public init() {}

    public var isEmpty: Bool {
        title.isEmpty && artist.isEmpty && album.isEmpty && year.isEmpty && genre.isEmpty && artwork == nil
    }

    public var trackDisplay: String {
        if !trackNumber.isEmpty && !trackTotal.isEmpty {
            return "\(trackNumber)/\(trackTotal)"
        }
        return trackNumber
    }

    public func modifiedFields(comparedTo baseline: AudioMetadata) -> Set<TagField> {
        var diff = Set<TagField>()
        if title != baseline.title { diff.insert(.title) }
        if artist != baseline.artist { diff.insert(.artist) }
        if album != baseline.album { diff.insert(.album) }
        if albumArtist != baseline.albumArtist { diff.insert(.albumArtist) }
        if year != baseline.year { diff.insert(.year) }
        if genre != baseline.genre { diff.insert(.genre) }
        if trackNumber != baseline.trackNumber { diff.insert(.trackNumber) }
        if trackTotal != baseline.trackTotal { diff.insert(.trackTotal) }
        if discNumber != baseline.discNumber { diff.insert(.discNumber) }
        if discTotal != baseline.discTotal { diff.insert(.discTotal) }
        if bpm != baseline.bpm { diff.insert(.bpm) }
        if comment != baseline.comment { diff.insert(.comment) }
        if composer != baseline.composer { diff.insert(.composer) }
        if isrc != baseline.isrc { diff.insert(.isrc) }
        if artwork != baseline.artwork { diff.insert(.artwork) }
        return diff
    }

    public func value(for field: TagField) -> String {
        switch field {
        case .title: return title
        case .artist: return artist
        case .album: return album
        case .albumArtist: return albumArtist
        case .year: return year
        case .genre: return genre
        case .trackNumber: return trackNumber
        case .trackTotal: return trackTotal
        case .discNumber: return discNumber
        case .discTotal: return discTotal
        case .bpm: return bpm
        case .comment: return comment
        case .composer: return composer
        case .isrc: return isrc
        case .artwork: return artwork?.resolutionText ?? ""
        }
    }

    public mutating func setValue(_ value: String, for field: TagField) {
        switch field {
        case .title: title = value
        case .artist: artist = value
        case .album: album = value
        case .albumArtist: albumArtist = value
        case .year: year = value
        case .genre: genre = value
        case .trackNumber: trackNumber = value
        case .trackTotal: trackTotal = value
        case .discNumber: discNumber = value
        case .discTotal: discTotal = value
        case .bpm: bpm = value
        case .comment: comment = value
        case .composer: composer = value
        case .isrc: isrc = value
        case .artwork: break
        }
    }

    /// Merges found metadata respecting overwrite/fill-missing mode
    public func merged(with incoming: AudioMetadata, overwriteExisting: Bool, includeArtwork: Bool) -> AudioMetadata {
        var result = self
        func apply(_ current: String, _ candidate: String) -> String {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return current }
            if overwriteExisting || current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return trimmed
            }
            return current
        }

        result.title = apply(result.title, incoming.title)
        result.artist = apply(result.artist, incoming.artist)
        result.album = apply(result.album, incoming.album)
        result.albumArtist = apply(result.albumArtist, incoming.albumArtist)
        result.year = apply(result.year, incoming.year)
        result.genre = apply(result.genre, incoming.genre)
        result.trackNumber = apply(result.trackNumber, incoming.trackNumber)
        result.trackTotal = apply(result.trackTotal, incoming.trackTotal)
        result.discNumber = apply(result.discNumber, incoming.discNumber)
        result.discTotal = apply(result.discTotal, incoming.discTotal)
        result.bpm = apply(result.bpm, incoming.bpm)
        result.composer = apply(result.composer, incoming.composer)
        result.isrc = apply(result.isrc, incoming.isrc)

        if includeArtwork, let newArt = incoming.artwork {
            if overwriteExisting || result.artwork == nil {
                result.artwork = newArt
            }
        }
        return result
    }
}
