import Foundation

public struct ParsedTrackQuery: Sendable {
    public var artist: String
    public var title: String
    public var albumHint: String
    public var yearHint: String
    public var trackNumberHint: String

    public var searchQuery: String {
        let parts = [artist, title]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.joined(separator: " ")
    }

    public var containsCyrillic: Bool {
        let combined = artist + " " + title + " " + albumHint
        return combined.unicodeScalars.contains { scalar in
            (0x0400...0x04FF).contains(scalar.value)
        }
    }
}

public enum FilenameParser {
    private static let junkPatterns: [String] = [
        #"\[\s*\d{2,4}\s*k(?:bps)?\s*\]"#,
        #"\(\s*\d{2,4}\s*k(?:bps)?\s*\)"#,
        #"\[\s*(?:flac|mp3|wav|alac|aac|ogg|hq|hd|lossless|web|cd|vinyl|24bit|16bit)[^\]]*\]"#,
        #"\(\s*(?:official\s*(?:music\s*)?video|official\s*audio|lyric\s*video|lyrics|hq|hd|audio|video|visualizer|full\s*version|original\s*mix\s*hd)\s*\)"#,
        #"\[\s*(?:official\s*(?:music\s*)?video|official\s*audio|lyric\s*video|lyrics|hq|hd)\s*\]"#,
        #"(?:https?://)?(?:www\.)?[a-z0-9\-]+\.(?:net|com|ru|org|me|cc|fm|mp3|club|info)\b"#,
        #"\b(?:zaycev|mp3party|muzofond|drivemusic|hitmo|kissvk|mp3uk|sefon|lightaudio|pesni)\b"#,
        #"\(\s*\)"#,
        #"\[\s*\]"#
    ]

    private static let genericFolderNames: Set<String> = [
        "music", "downloads", "desktop", "documents", "songs", "tracks", "audio",
        "mp3", "flac", "new folder", "новая папка", "музыка", "загрузки", "рабочий стол",
        "треки", "песни", "альбомы", "сборник", "разное", "various", "unknown", "inbox", "tmp", "temp"
    ]

    public static func cleanString(_ input: String) -> String {
        var text = input.replacingOccurrences(of: "_", with: " ")
        for pattern in junkPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: " ")
            }
        }
        // Collapse whitespace and trim stray separators
        text = text.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        text = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—_.")))
        return text
    }

    /// Builds the best search query from existing tags + filename + parent folder context
    public static func extractQuery(for track: AudioTrack) -> ParsedTrackQuery {
        let tagArtist = cleanString(track.draft.artist)
        let tagTitle = cleanString(track.draft.title)
        let tagAlbum = cleanString(track.draft.album)
        let tagYear = ID3Codec.extractYear(track.draft.year)

        let fromFile = parseFilename(track.fileBaseName)
        let fromFolder = parseParentFolders(url: track.url)

        var artist = !tagArtist.isEmpty ? tagArtist : fromFile.artist
        var title = !tagTitle.isEmpty ? tagTitle : fromFile.title
        let album = !tagAlbum.isEmpty ? tagAlbum : fromFolder.album
        let year = !tagYear.isEmpty ? tagYear : fromFolder.year

        // If title still contains "Artist - Title" and artist is empty, split it!
        if artist.isEmpty, let split = splitArtistTitle(title) {
            artist = split.artist
            title = split.title
        }

        // If artist is still empty, check parent/grandparent folder
        if artist.isEmpty && !fromFolder.artist.isEmpty {
            artist = fromFolder.artist
        }

        // Fallback to cleaned basename if title is still empty
        if title.isEmpty {
            title = cleanString(track.fileBaseName)
        }

        return ParsedTrackQuery(
            artist: artist,
            title: title,
            albumHint: album,
            yearHint: year,
            trackNumberHint: !track.draft.trackNumber.isEmpty ? track.draft.trackNumber : fromFile.trackNumber
        )
    }

    public static func parseFilename(_ rawName: String) -> (trackNumber: String, artist: String, title: String) {
        var name = cleanString(rawName)
        var trackNum = ""

        // Match leading track number like "01 - ", "01. ", "1-04 ", "03 "
        if let regex = try? NSRegularExpression(pattern: #"^(?:(?:\d{1,2}-)?(\d{1,3}))(?:\s*[\.\-\)_]\s*|\s+)(.+)$"#) {
            let range = NSRange(name.startIndex..<name.endIndex, in: name)
            if let match = regex.firstMatch(in: name, options: [], range: range),
               let r1 = Range(match.range(at: 1), in: name),
               let r2 = Range(match.range(at: 2), in: name) {
                let numCandidate = String(name[r1])
                let remainder = String(name[r2]).trimmingCharacters(in: .whitespaces)
                // Avoid stripping years like "1984 - Title" or "2020"
                if let n = Int(numCandidate), n >= 1 && n <= 199 && !remainder.isEmpty {
                    trackNum = "\(n)"
                    name = remainder
                }
            }
        }

        if let split = splitArtistTitle(name) {
            return (trackNum, split.artist, split.title)
        }

        return (trackNum, "", name)
    }

    public static func splitArtistTitle(_ text: String) -> (artist: String, title: String)? {
        let separators = [" - ", " – ", " — ", " _ "]
        for sep in separators {
            if let range = text.range(of: sep) {
                let left = text[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                let right = text[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                if !left.isEmpty && !right.isEmpty {
                    // If left is just a number, keep searching
                    if Int(left) == nil {
                        return (left, right)
                    }
                }
            }
        }
        return nil
    }

    public static func parseParentFolders(url: URL) -> (artist: String, album: String, year: String) {
        let parent = url.deletingLastPathComponent().lastPathComponent
        let grandParent = url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent

        let cleanParent = cleanString(parent)
        let cleanGrand = cleanString(grandParent)

        guard !cleanParent.isEmpty, !genericFolderNames.contains(cleanParent.lowercased()) else {
            return ("", "", "")
        }

        var year = ""
        var folderText = cleanParent
        // Extract (2020) or [2020] or leading "2020 - "
        if let regex = try? NSRegularExpression(pattern: #"(?:\(|\[|^)\s*((?:19|20)\d{2})\s*(?:\)|\]|\s*[\-\.]\s*)"#) {
            let range = NSRange(folderText.startIndex..<folderText.endIndex, in: folderText)
            if let match = regex.firstMatch(in: folderText, options: [], range: range),
               let yrRange = Range(match.range(at: 1), in: folderText) {
                year = String(folderText[yrRange])
                folderText = regex.stringByReplacingMatches(in: folderText, options: [], range: range, withTemplate: " ")
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—.")))
            }
        }

        if let split = splitArtistTitle(folderText) {
            return (split.artist, split.title, year)
        }

        let artistFromGrand = (!cleanGrand.isEmpty && !genericFolderNames.contains(cleanGrand.lowercased())) ? cleanGrand : ""
        return (artistFromGrand, folderText, year)
    }

    // MARK: - Pattern-based Filename → Tags

    public enum FilenamePattern: String, CaseIterable, Identifiable {
        case auto = "Auto (smart parse)"
        case artistTitle = "{artist} - {title}"
        case trackArtistTitle = "{track} - {artist} - {title}"
        case trackDotArtistTitle = "{track}. {artist} - {title}"
        case trackTitle = "{track} - {title}"
        case titleArtist = "{title} - {artist}"

        public var id: String { rawValue }
    }

    public static func applyPattern(_ pattern: FilenamePattern, to track: AudioTrack, overwrite: Bool) -> AudioMetadata {
        let base = cleanString(track.fileBaseName)
        var parsed = AudioMetadata()

        switch pattern {
        case .auto:
            let p = parseFilename(track.fileBaseName)
            parsed.trackNumber = p.trackNumber
            parsed.artist = p.artist
            parsed.title = p.title
        case .artistTitle:
            if let s = splitArtistTitle(base) {
                parsed.artist = s.artist
                parsed.title = s.title
            } else {
                parsed.title = base
            }
        case .trackArtistTitle:
            let parts = base.components(separatedBy: " - ").map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count >= 3 {
                parsed.trackNumber = stripZeros(parts[0])
                parsed.artist = parts[1]
                parsed.title = parts.dropFirst(2).joined(separator: " - ")
            } else {
                let p = parseFilename(base)
                parsed.trackNumber = p.trackNumber
                parsed.artist = p.artist
                parsed.title = p.title
            }
        case .trackDotArtistTitle:
            let p = parseFilename(base)
            parsed.trackNumber = p.trackNumber
            parsed.artist = p.artist
            parsed.title = p.title
        case .trackTitle:
            let p = parseFilename(base)
            parsed.trackNumber = p.trackNumber
            parsed.title = p.artist.isEmpty ? p.title : "\(p.artist) - \(p.title)"
        case .titleArtist:
            if let s = splitArtistTitle(base) {
                parsed.title = s.artist
                parsed.artist = s.title
            } else {
                parsed.title = base
            }
        }

        return track.draft.merged(with: parsed, overwriteExisting: overwrite, includeArtwork: false)
    }

    // MARK: - Tags → Filename Generator

    public enum RenameTemplate: String, CaseIterable, Identifiable {
        case trackArtistTitle = "{track} - {artist} - {title}"
        case artistTitle = "{artist} - {title}"
        case trackTitle = "{track}. {title}"
        case artistAlbumTrackTitle = "{artist} - {album} - {track} - {title}"

        public var id: String { rawValue }
    }

    public static func proposedFileName(for track: AudioTrack, template: String) -> String {
        let meta = track.draft
        let paddedTrack: String = {
            if let n = Int(meta.trackNumber), n > 0 {
                return String(format: "%02d", n)
            }
            return ""
        }()

        var result = template
        result = result.replacingOccurrences(of: "{track}", with: paddedTrack)
        result = result.replacingOccurrences(of: "{artist}", with: meta.artist.isEmpty ? "Unknown Artist" : meta.artist)
        result = result.replacingOccurrences(of: "{title}", with: meta.title.isEmpty ? track.fileBaseName : meta.title)
        result = result.replacingOccurrences(of: "{album}", with: meta.album)
        result = result.replacingOccurrences(of: "{year}", with: meta.year)

        // Clean empty leading/trailing separators if track or album was empty
        result = result.replacingOccurrences(of: #"^\s*[\.\-\s]+"#, with: "", options: .regularExpression)
        result = result.replacingOccurrences(of: #"\s*-\s*-\s*"#, with: " - ", options: .regularExpression)
        result = result.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        result = sanitizeFilenameComponent(result)

        if result.isEmpty {
            result = track.fileBaseName
        }

        let ext = track.url.pathExtension
        return ext.isEmpty ? result : "\(result).\(ext)"
    }

    public static func sanitizeFilenameComponent(_ name: String) -> String {
        let illegal = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let parts = name.components(separatedBy: illegal)
        return parts.joined(separator: " ")
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func cleanMetadata(_ meta: AudioMetadata) -> AudioMetadata {
        var cleaned = meta
        cleaned.title = cleanString(meta.title)
        cleaned.artist = cleanString(meta.artist)
        cleaned.album = cleanString(meta.album)
        cleaned.albumArtist = cleanString(meta.albumArtist)
        cleaned.genre = meta.genre.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.year = ID3Codec.extractYear(meta.year)
        // Strip URLs from comment
        let cleanedComment = cleanString(meta.comment)
        cleaned.comment = cleanedComment
        return cleaned
    }

    private static func stripZeros(_ s: String) -> String {
        if let n = Int(s), n > 0 { return "\(n)" }
        return s
    }
}
