import Foundation

public enum ID3Codec {
    private static let managedFrameIDs: Set<String> = [
        "TIT2", "TPE1", "TALB", "TPE2", "TYER", "TDRC", "TCON",
        "TRCK", "TPOS", "TBPM", "TCOM", "TSRC", "COMM", "APIC"
    ]

    public static let id3v1Genres: [String] = [
        "Blues", "Classic Rock", "Country", "Dance", "Disco", "Funk", "Grunge", "Hip-Hop",
        "Jazz", "Metal", "New Age", "Oldies", "Other", "Pop", "R&B", "Rap", "Reggae", "Rock",
        "Techno", "Industrial", "Alternative", "Ska", "Death Metal", "Pranks", "Soundtrack",
        "Euro-Techno", "Ambient", "Trip-Hop", "Vocal", "Jazz+Funk", "Fusion", "Trance",
        "Classical", "Instrumental", "Acid", "House", "Game", "Sound Clip", "Gospel", "Noise",
        "AlternRock", "Bass", "Soul", "Punk", "Space", "Meditative", "Instrumental Pop",
        "Instrumental Rock", "Ethnic", "Gothic", "Darkwave", "Techno-Industrial", "Electronic",
        "Pop-Folk", "Eurodance", "Dream", "Southern Rock", "Comedy", "Cult", "Gangsta", "Top 40",
        "Christian Rap", "Pop/Funk", "Jungle", "Native American", "Cabaret", "New Wave",
        "Psychedelic", "Rave", "Showtunes", "Trailer", "Lo-Fi", "Tribal", "Acid Punk",
        "Acid Jazz", "Polka", "Retro", "Musical", "Rock & Roll", "Hard Rock", "Folk",
        "Folk-Rock", "National Folk", "Swing", "Fast Fusion", "Bebop", "Latin", "Revival",
        "Celtic", "Bluegrass", "Avantgarde", "Gothic Rock", "Progressive Rock", "Psychedelic Rock",
        "Symphonic Rock", "Slow Rock", "Big Band", "Chorus", "Easy Listening", "Acoustic",
        "Humour", "Speech", "Chanson", "Opera", "Chamber Music", "Sonata", "Symphony",
        "Booty Bass", "Primus", "Porn Groove", "Satire", "Slow Jam", "Club", "Tango", "Samba",
        "Folklore", "Ballad", "Power Ballad", "Rhythmic Soul", "Freestyle", "Duet", "Punk Rock",
        "Drum Solo", "A capella", "Euro-House", "Dance Hall", "Goa", "Drum & Bass", "Club-House",
        "Hardcore", "Terror", "Indie", "BritPop", "Negerpunk", "Polsk Punk", "Beat",
        "Christian Gangsta Rap", "Heavy Metal", "Black Metal", "Crossover", "Contemporary Christian",
        "Christian Rock", "Merengue", "Salsa", "Thrash Metal", "Anime", "JPop", "Synthpop"
    ]

    public static func read(from url: URL) throws -> AudioMetadata {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        var meta = parseID3v2(from: data) ?? AudioMetadata()
        if meta.title.isEmpty && meta.artist.isEmpty && meta.album.isEmpty {
            if let v1 = parseID3v1(from: data) {
                meta = meta.merged(with: v1, overwriteExisting: false, includeArtwork: false)
            }
        }
        return meta
    }

    public static func parseID3v2(from data: Data) -> AudioMetadata? {
        guard data.count >= 10 else { return nil }
        let bytes = [UInt8](data.prefix(10))
        guard bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 else { return nil } // "ID3"

        let majorVersion = bytes[3]
        guard majorVersion == 2 || majorVersion == 3 || majorVersion == 4 else { return nil }
        let flags = bytes[5]
        let tagSize = decodeSyncsafe(bytes[6], bytes[7], bytes[8], bytes[9])
        let totalTagEnd = min(10 + tagSize, data.count)
        guard totalTagEnd > 10 else { return AudioMetadata() }

        var payload = data.subdata(in: 10..<totalTagEnd)
        let globalUnsync = (flags & 0x80) != 0
        if globalUnsync && majorVersion < 4 {
            payload = removeUnsync(payload)
        }

        var cursor = 0
        let hasExtHeader = (flags & 0x40) != 0
        if hasExtHeader && payload.count >= 4 {
            let extBytes = [UInt8](payload.prefix(4))
            if majorVersion == 3 {
                let extSize = decodeBigEndian32(extBytes[0], extBytes[1], extBytes[2], extBytes[3])
                cursor = min(payload.count, 4 + extSize)
            } else if majorVersion == 4 {
                let extSize = decodeSyncsafe(extBytes[0], extBytes[1], extBytes[2], extBytes[3])
                cursor = min(payload.count, extSize)
            }
        }

        var meta = AudioMetadata()
        var bestArtworkPriority = -1

        while cursor < payload.count {
            if payload[cursor] == 0x00 { break } // padding

            let frameID: String
            let frameSize: Int
            let frameFlags2: UInt8

            if majorVersion == 2 {
                guard cursor + 6 <= payload.count else { break }
                let idBytes = payload.subdata(in: cursor..<(cursor + 3))
                frameID = String(data: idBytes, encoding: .ascii) ?? ""
                frameSize = (Int(payload[cursor + 3]) << 16) | (Int(payload[cursor + 4]) << 8) | Int(payload[cursor + 5])
                frameFlags2 = 0
                cursor += 6
            } else {
                guard cursor + 10 <= payload.count else { break }
                let idBytes = payload.subdata(in: cursor..<(cursor + 4))
                frameID = String(data: idBytes, encoding: .ascii) ?? ""
                if majorVersion == 4 {
                    frameSize = decodeSyncsafe(
                        payload[cursor + 4], payload[cursor + 5],
                        payload[cursor + 6], payload[cursor + 7]
                    )
                } else {
                    frameSize = decodeBigEndian32(
                        payload[cursor + 4], payload[cursor + 5],
                        payload[cursor + 6], payload[cursor + 7]
                    )
                }
                frameFlags2 = payload[cursor + 9]
                cursor += 10
            }

            guard frameSize > 0, cursor + frameSize <= payload.count else { break }
            var frameBody = payload.subdata(in: cursor..<(cursor + frameSize))
            cursor += frameSize

            if majorVersion == 4 {
                let hasDataLengthIndicator = (frameFlags2 & 0x01) != 0
                let isFrameUnsync = (frameFlags2 & 0x02) != 0 || globalUnsync
                if hasDataLengthIndicator && frameBody.count >= 4 {
                    frameBody = frameBody.subdata(in: 4..<frameBody.count)
                }
                if isFrameUnsync {
                    frameBody = removeUnsync(frameBody)
                }
            }

            switch frameID {
            case "TIT2", "TT2":
                meta.title = decodeTextFrame(frameBody)
            case "TPE1", "TP1":
                meta.artist = decodeTextFrame(frameBody)
            case "TALB", "TAL":
                meta.album = decodeTextFrame(frameBody)
            case "TPE2", "TP2":
                meta.albumArtist = decodeTextFrame(frameBody)
            case "TDRC", "TYER", "TYE":
                let raw = decodeTextFrame(frameBody)
                if meta.year.isEmpty || frameID == "TDRC" {
                    meta.year = extractYear(raw)
                }
            case "TCON", "TCO":
                meta.genre = decodeGenre(decodeTextFrame(frameBody))
            case "TRCK", "TRK":
                let (num, tot) = splitSlashPair(decodeTextFrame(frameBody))
                meta.trackNumber = num
                meta.trackTotal = tot
            case "TPOS", "TPA":
                let (num, tot) = splitSlashPair(decodeTextFrame(frameBody))
                meta.discNumber = num
                meta.discTotal = tot
            case "TBPM", "TBP":
                meta.bpm = decodeTextFrame(frameBody)
            case "TCOM", "TCM":
                meta.composer = decodeTextFrame(frameBody)
            case "TSRC":
                meta.isrc = decodeTextFrame(frameBody)
            case "COMM", "COM":
                if meta.comment.isEmpty {
                    meta.comment = decodeCommentFrame(frameBody)
                }
            case "APIC":
                if let (picType, artwork) = decodeAPICFrame(frameBody) {
                    let priority = (picType == 3) ? 10 : (picType == 0 ? 5 : 1)
                    if priority > bestArtworkPriority {
                        bestArtworkPriority = priority
                        meta.artwork = artwork
                    }
                }
            case "PIC":
                if let (picType, artwork) = decodePICFrame(frameBody) {
                    let priority = (picType == 3) ? 10 : 1
                    if priority > bestArtworkPriority {
                        bestArtworkPriority = priority
                        meta.artwork = artwork
                    }
                }
            default:
                break
            }
        }

        return meta
    }

    public static func buildID3v23Tag(metadata: AudioMetadata, existingTagData: Data? = nil) -> Data {
        var frames = Data()

        // Preserve non-managed frames if existing tag is v2.3
        if let existing = existingTagData {
            for (id, body) in extractUnmanagedV23Frames(from: existing) {
                frames.append(encodeV23Frame(id: id, body: body))
            }
        }

        func addText(_ id: String, _ value: String) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            frames.append(encodeV23Frame(id: id, body: encodeTextPayload(trimmed)))
        }

        addText("TIT2", metadata.title)
        addText("TPE1", metadata.artist)
        addText("TALB", metadata.album)
        addText("TPE2", metadata.albumArtist)
        addText("TYER", extractYear(metadata.year))
        addText("TCON", metadata.genre)
        addText("TRCK", joinSlashPair(metadata.trackNumber, metadata.trackTotal))
        addText("TPOS", joinSlashPair(metadata.discNumber, metadata.discTotal))
        addText("TBPM", metadata.bpm)
        addText("TCOM", metadata.composer)
        addText("TSRC", metadata.isrc)

        let trimmedComment = metadata.comment.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedComment.isEmpty {
            frames.append(encodeV23Frame(id: "COMM", body: encodeCommentPayload(trimmedComment)))
        }

        if let art = metadata.artwork?.normalizedForEmbedding() {
            frames.append(encodeV23Frame(id: "APIC", body: encodeAPICPayload(art)))
        }

        let padding = Data(repeating: 0, count: 1024)
        let bodySize = frames.count + padding.count

        var tag = Data(capacity: 10 + bodySize)
        tag.append(contentsOf: [0x49, 0x44, 0x33]) // "ID3"
        tag.append(contentsOf: [0x03, 0x00, 0x00]) // v2.3.0, flags = 0
        tag.append(contentsOf: encodeSyncsafe(bodySize))
        tag.append(frames)
        tag.append(padding)
        return tag
    }

    public static func writeMP3(metadata: AudioMetadata, to url: URL) throws {
        let originalData = try Data(contentsOf: url, options: .mappedIfSafe)
        let audioStartOffset: Int
        let existingTag: Data?

        if originalData.count >= 10,
           originalData[0] == 0x49, originalData[1] == 0x44, originalData[2] == 0x33 {
            let tagSize = decodeSyncsafe(originalData[6], originalData[7], originalData[8], originalData[9])
            let hasFooter = (originalData[5] & 0x10) != 0
            audioStartOffset = min(originalData.count, 10 + tagSize + (hasFooter ? 10 : 0))
            existingTag = originalData.subdata(in: 0..<audioStartOffset)
        } else {
            audioStartOffset = 0
            existingTag = nil
        }

        let newTag = buildID3v23Tag(metadata: metadata, existingTagData: existingTag)
        let audioPayload = originalData.subdata(in: audioStartOffset..<originalData.count)

        var output = Data(capacity: newTag.count + audioPayload.count)
        output.append(newTag)
        output.append(audioPayload)
        try AtomicFileWriter.write(output, to: url)
    }

    // MARK: - Helpers

    private static func extractUnmanagedV23Frames(from data: Data) -> [(String, Data)] {
        guard data.count >= 10,
              data[0] == 0x49, data[1] == 0x44, data[2] == 0x33,
              data[3] == 3 || data[3] == 4
        else { return [] }

        let major = data[3]
        let flags = data[5]
        if (flags & 0x80) != 0 { return [] } // skip global unsync preservation
        let tagSize = decodeSyncsafe(data[6], data[7], data[8], data[9])
        let end = min(10 + tagSize, data.count)
        var cursor = 10

        if (flags & 0x40) != 0 && cursor + 4 <= end {
            if major == 3 {
                let ext = decodeBigEndian32(data[cursor], data[cursor + 1], data[cursor + 2], data[cursor + 3])
                cursor += 4 + ext
            } else {
                let ext = decodeSyncsafe(data[cursor], data[cursor + 1], data[cursor + 2], data[cursor + 3])
                cursor += ext
            }
        }

        var result: [(String, Data)] = []
        while cursor + 10 <= end {
            if data[cursor] == 0 { break }
            let idData = data.subdata(in: cursor..<(cursor + 4))
            guard let id = String(data: idData, encoding: .ascii),
                  id.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) })
            else { break }

            let size: Int = (major == 4)
                ? decodeSyncsafe(data[cursor + 4], data[cursor + 5], data[cursor + 6], data[cursor + 7])
                : decodeBigEndian32(data[cursor + 4], data[cursor + 5], data[cursor + 6], data[cursor + 7])
            let f2 = data[cursor + 9]
            cursor += 10
            guard size > 0, cursor + size <= end else { break }

            let body = data.subdata(in: cursor..<(cursor + size))
            cursor += size

            if !managedFrameIDs.contains(id) && f2 == 0 {
                // Skip v2.4 UTF-8 frames if converting to v2.3 unless safe binary frame
                if major == 4 && id.hasPrefix("T") && body.first == 0x03 {
                    continue
                }
                result.append((id, body))
            }
        }
        return result
    }

    private static func encodeV23Frame(id: String, body: Data) -> Data {
        var frame = Data(capacity: 10 + body.count)
        frame.append(contentsOf: id.utf8.prefix(4))
        frame.append(contentsOf: encodeBigEndian32(body.count))
        frame.append(contentsOf: [0x00, 0x00])
        frame.append(body)
        return frame
    }

    private static func encodeTextPayload(_ text: String) -> Data {
        var payload = Data()
        if text.allSatisfy({ $0.isASCII }) {
            payload.append(0x00) // ISO-8859-1
            payload.append(Data(text.utf8))
        } else {
            payload.append(0x01) // UTF-16 with BOM
            payload.append(contentsOf: [0xFF, 0xFE]) // LE BOM
            if let utf16 = text.data(using: .utf16LittleEndian) {
                payload.append(utf16)
            }
        }
        return payload
    }

    private static func encodeCommentPayload(_ comment: String) -> Data {
        var payload = Data()
        if comment.allSatisfy({ $0.isASCII }) {
            payload.append(0x00)
            payload.append(contentsOf: "eng".utf8)
            payload.append(0x00) // empty short description
            payload.append(Data(comment.utf8))
        } else {
            payload.append(0x01)
            payload.append(contentsOf: "eng".utf8)
            payload.append(contentsOf: [0xFF, 0xFE, 0x00, 0x00]) // empty UTF-16 description
            payload.append(contentsOf: [0xFF, 0xFE])
            if let utf16 = comment.data(using: .utf16LittleEndian) {
                payload.append(utf16)
            }
        }
        return payload
    }

    private static func encodeAPICPayload(_ artwork: ArtworkData) -> Data {
        var payload = Data(capacity: artwork.data.count + 32)
        payload.append(0x00) // ISO-8859-1 description
        payload.append(Data(artwork.mimeType.utf8))
        payload.append(0x00)
        payload.append(0x03) // Front Cover
        payload.append(0x00) // empty description
        payload.append(artwork.data)
        return payload
    }

    private static func decodeTextFrame(_ body: Data) -> String {
        guard body.count >= 2 else { return "" }
        let encoding = body[body.startIndex]
        let content = body.subdata(in: (body.startIndex + 1)..<body.endIndex)
        return decodeString(content, encodingByte: encoding)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines))
    }

    private static func decodeCommentFrame(_ body: Data) -> String {
        guard body.count > 4 else { return "" }
        let encoding = body[0]
        // bytes 1..3 = language
        let rest = body.subdata(in: 4..<body.count)
        let splitIdx = findNullTerminator(in: rest, isUTF16: encoding == 1 || encoding == 2)
        let textData: Data
        if let splitIdx {
            let termLen = (encoding == 1 || encoding == 2) ? 2 : 1
            let start = min(rest.count, splitIdx + termLen)
            textData = rest.subdata(in: start..<rest.count)
        } else {
            textData = rest
        }
        return decodeString(textData, encodingByte: encoding)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines))
    }

    private static func decodeAPICFrame(_ body: Data) -> (UInt8, ArtworkData)? {
        guard body.count > 10 else { return nil }
        let encoding = body[0]
        guard let mimeEnd = body[1...].firstIndex(of: 0x00) else { return nil }
        let mimeData = body.subdata(in: 1..<mimeEnd)
        let mime = String(data: mimeData, encoding: .ascii) ?? "image/jpeg"
        let picTypeIndex = mimeEnd + 1
        guard picTypeIndex + 1 < body.count else { return nil }
        let picType = body[picTypeIndex]
        let descStart = picTypeIndex + 1
        let remaining = body.subdata(in: descStart..<body.count)
        let isUTF16 = (encoding == 1 || encoding == 2)
        guard let descEnd = findNullTerminator(in: remaining, isUTF16: isUTF16) else { return nil }
        let termLen = isUTF16 ? 2 : 1
        let imageStart = descEnd + termLen
        guard imageStart < remaining.count else { return nil }
        let imageData = remaining.subdata(in: imageStart..<remaining.count)
        guard imageData.count > 32 else { return nil }
        let normalizedMime = mime.contains("/") ? mime : ArtworkData.detectMimeType(imageData)
        return (picType, ArtworkData(data: imageData, mimeType: normalizedMime))
    }

    private static func decodePICFrame(_ body: Data) -> (UInt8, ArtworkData)? {
        guard body.count > 10 else { return nil }
        let encoding = body[0]
        let fmt = String(data: body.subdata(in: 1..<4), encoding: .ascii)?.uppercased() ?? "JPG"
        let picType = body[4]
        let remaining = body.subdata(in: 5..<body.count)
        let isUTF16 = (encoding == 1 || encoding == 2)
        guard let descEnd = findNullTerminator(in: remaining, isUTF16: isUTF16) else { return nil }
        let imageStart = descEnd + (isUTF16 ? 2 : 1)
        guard imageStart < remaining.count else { return nil }
        let imageData = remaining.subdata(in: imageStart..<remaining.count)
        guard imageData.count > 32 else { return nil }
        let mime = fmt == "PNG" ? "image/png" : "image/jpeg"
        return (picType, ArtworkData(data: imageData, mimeType: mime))
    }

    private static func decodeString(_ data: Data, encodingByte: UInt8) -> String {
        guard !data.isEmpty else { return "" }
        let cleaned = stripTrailingNulls(data, isUTF16: encodingByte == 1 || encodingByte == 2)
        switch encodingByte {
        case 0:
            // Try UTF-8 first if valid multibyte, else ISO-8859-1
            if let s = String(data: cleaned, encoding: .utf8), !s.contains("\u{FFFD}") {
                return s
            }
            return String(data: cleaned, encoding: .isoLatin1) ?? ""
        case 1:
            if cleaned.count >= 2 {
                if cleaned[0] == 0xFF && cleaned[1] == 0xFE {
                    return String(data: cleaned.subdata(in: 2..<cleaned.count), encoding: .utf16LittleEndian) ?? ""
                }
                if cleaned[0] == 0xFE && cleaned[1] == 0xFF {
                    return String(data: cleaned.subdata(in: 2..<cleaned.count), encoding: .utf16BigEndian) ?? ""
                }
            }
            return String(data: cleaned, encoding: .utf16) ?? String(data: cleaned, encoding: .utf16LittleEndian) ?? ""
        case 2:
            return String(data: cleaned, encoding: .utf16BigEndian) ?? ""
        case 3:
            return String(data: cleaned, encoding: .utf8) ?? ""
        default:
            return String(data: cleaned, encoding: .utf8) ?? String(data: cleaned, encoding: .isoLatin1) ?? ""
        }
    }

    private static func findNullTerminator(in data: Data, isUTF16: Bool) -> Int? {
        if !isUTF16 {
            return data.firstIndex(of: 0x00)
        }
        var i = 0
        while i + 1 < data.count {
            if data[i] == 0x00 && data[i + 1] == 0x00 {
                return i
            }
            i += 2
        }
        return nil
    }

    private static func stripTrailingNulls(_ data: Data, isUTF16: Bool) -> Data {
        var end = data.count
        if isUTF16 {
            while end >= 2 && data[end - 1] == 0 && data[end - 2] == 0 {
                end -= 2
            }
        } else {
            while end >= 1 && data[end - 1] == 0 {
                end -= 1
            }
        }
        return data.subdata(in: 0..<end)
    }

    private static func parseID3v1(from data: Data) -> AudioMetadata? {
        guard data.count >= 128 else { return nil }
        let tail = data.subdata(in: (data.count - 128)..<data.count)
        guard tail[0] == 0x54, tail[1] == 0x41, tail[2] == 0x47 else { return nil } // "TAG"

        func field(_ range: Range<Int>) -> String {
            let sub = tail.subdata(in: range)
            let s = String(data: sub, encoding: .utf8) ?? String(data: sub, encoding: .isoLatin1) ?? ""
            return s.trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines))
        }

        var meta = AudioMetadata()
        meta.title = field(3..<33)
        meta.artist = field(33..<63)
        meta.album = field(63..<93)
        meta.year = extractYear(field(93..<97))
        if tail[125] == 0 && tail[126] > 0 {
            meta.comment = field(97..<125)
            meta.trackNumber = "\(tail[126])"
        } else {
            meta.comment = field(97..<127)
        }
        let genreIdx = Int(tail[127])
        if genreIdx < id3v1Genres.count {
            meta.genre = id3v1Genres[genreIdx]
        }
        return meta
    }

    private static func removeUnsync(_ data: Data) -> Data {
        var result = Data(capacity: data.count)
        var i = 0
        let bytes = [UInt8](data)
        while i < bytes.count {
            result.append(bytes[i])
            if bytes[i] == 0xFF && i + 1 < bytes.count && bytes[i + 1] == 0x00 {
                i += 2
            } else {
                i += 1
            }
        }
        return result
    }

    public static func decodeSyncsafe(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8) -> Int {
        (Int(b0 & 0x7F) << 21) | (Int(b1 & 0x7F) << 14) | (Int(b2 & 0x7F) << 7) | Int(b3 & 0x7F)
    }

    public static func encodeSyncsafe(_ value: Int) -> [UInt8] {
        [
            UInt8((value >> 21) & 0x7F),
            UInt8((value >> 14) & 0x7F),
            UInt8((value >> 7) & 0x7F),
            UInt8(value & 0x7F)
        ]
    }

    public static func decodeBigEndian32(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8) -> Int {
        (Int(b0) << 24) | (Int(b1) << 16) | (Int(b2) << 8) | Int(b3)
    }

    public static func encodeBigEndian32(_ value: Int) -> [UInt8] {
        [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF)
        ]
    }

    public static func decodeGenre(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("("), let closeIdx = trimmed.firstIndex(of: ")") {
            let numStr = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeIdx])
            let remainder = String(trimmed[trimmed.index(after: closeIdx)...]).trimmingCharacters(in: .whitespaces)
            if !remainder.isEmpty { return remainder }
            if let num = Int(numStr), num >= 0 && num < id3v1Genres.count {
                return id3v1Genres[num]
            }
        }
        if let num = Int(trimmed), num >= 0 && num < id3v1Genres.count {
            return id3v1Genres[num]
        }
        return trimmed
    }

    public static func extractYear(_ raw: String) -> String {
        let digits = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if digits.count >= 4 {
            let prefix = String(digits.prefix(4))
            if Int(prefix) != nil { return prefix }
        }
        return digits
    }

    public static func splitSlashPair(_ raw: String) -> (String, String) {
        let parts = raw.split(separator: "/", maxSplits: 1).map {
            String($0).trimmingCharacters(in: .whitespaces)
        }
        if parts.count == 2 {
            return (stripLeadingZeros(parts[0]), stripLeadingZeros(parts[1]))
        }
        return (stripLeadingZeros(parts.first ?? ""), "")
    }

    public static func joinSlashPair(_ first: String, _ second: String) -> String {
        let a = first.trimmingCharacters(in: .whitespaces)
        let b = second.trimmingCharacters(in: .whitespaces)
        if a.isEmpty { return "" }
        return b.isEmpty ? a : "\(a)/\(b)"
    }

    private static func stripLeadingZeros(_ s: String) -> String {
        guard let n = Int(s), n > 0 else { return s }
        return "\(n)"
    }
}
