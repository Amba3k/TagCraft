import Foundation

public enum FLACCodec {
    private static let managedKeys: Set<String> = [
        "TITLE", "ARTIST", "ALBUM", "ALBUMARTIST", "ALBUM ARTIST",
        "DATE", "YEAR", "GENRE",
        "TRACKNUMBER", "TRACKTOTAL", "TOTALTRACKS",
        "DISCNUMBER", "DISCTOTAL", "TOTALDISCS",
        "BPM", "COMMENT", "DESCRIPTION", "COMPOSER", "ISRC"
    ]

    public static func read(from url: URL) throws -> (AudioMetadata, AudioProperties?) {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 4,
              data[0] == 0x66, data[1] == 0x4C, data[2] == 0x61, data[3] == 0x43 // "fLaC"
        else {
            throw AudioTagError.invalidFileFormat("File is not a valid FLAC")
        }

        var meta = AudioMetadata()
        var props: AudioProperties?
        var bestArtPriority = -1
        var cursor = 4
        var isLast = false

        while !isLast && cursor + 4 <= data.count {
            let headerByte = data[cursor]
            isLast = (headerByte & 0x80) != 0
            let blockType = headerByte & 0x7F
            let blockSize = (Int(data[cursor + 1]) << 16) | (Int(data[cursor + 2]) << 8) | Int(data[cursor + 3])
            cursor += 4
            guard cursor + blockSize <= data.count else { break }
            let blockData = data.subdata(in: cursor..<(cursor + blockSize))
            cursor += blockSize

            switch blockType {
            case 0: // STREAMINFO
                if blockData.count >= 18 {
                    let sr = (Int(blockData[10]) << 12) | (Int(blockData[11]) << 4) | (Int(blockData[12] & 0xF0) >> 4)
                    let channels = Int((blockData[12] >> 1) & 0x07) + 1
                    let totalSamples: UInt64 =
                        (UInt64(blockData[13] & 0x0F) << 32) |
                        (UInt64(blockData[14]) << 24) |
                        (UInt64(blockData[15]) << 16) |
                        (UInt64(blockData[16]) << 8) |
                        UInt64(blockData[17])
                    var p = AudioProperties()
                    p.sampleRateHz = sr
                    p.channels = channels
                    p.fileSizeBytes = Int64(data.count)
                    if sr > 0 && totalSamples > 0 {
                        p.duration = Double(totalSamples) / Double(sr)
                        p.bitrateKbps = Int((Double(data.count) * 8.0 / p.duration) / 1000.0)
                    }
                    props = p
                }
            case 4: // VORBIS_COMMENT
                let pairs = parseVorbisComment(blockData)
                applyVorbisComments(pairs, to: &meta)
            case 6: // PICTURE
                if let (picType, art) = parseFLACPicture(blockData) {
                    let priority = (picType == 3) ? 10 : (picType == 0 ? 5 : 1)
                    if priority > bestArtPriority {
                        bestArtPriority = priority
                        meta.artwork = art
                    }
                }
            default:
                break
            }
        }

        return (meta, props)
    }

    public static func write(metadata: AudioMetadata, to url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 4,
              data[0] == 0x66, data[1] == 0x4C, data[2] == 0x61, data[3] == 0x43
        else {
            throw AudioTagError.invalidFileFormat("File is not a valid FLAC")
        }

        var preservedBlocks: [(UInt8, Data)] = []
        var preservedComments: [(String, String)] = []
        var cursor = 4
        var isLast = false

        while !isLast && cursor + 4 <= data.count {
            let headerByte = data[cursor]
            isLast = (headerByte & 0x80) != 0
            let blockType = headerByte & 0x7F
            let blockSize = (Int(data[cursor + 1]) << 16) | (Int(data[cursor + 2]) << 8) | Int(data[cursor + 3])
            cursor += 4
            guard cursor + blockSize <= data.count else {
                throw AudioTagError.corruptedFile("Corrupted FLAC metadata block")
            }
            let blockData = data.subdata(in: cursor..<(cursor + blockSize))
            cursor += blockSize

            switch blockType {
            case 4: // VORBIS_COMMENT -> preserve unmanaged tags
                let existing = parseVorbisComment(blockData)
                preservedComments = existing.filter { !managedKeys.contains($0.0.uppercased()) }
            case 1, 6: // PADDING & PICTURE -> will rebuild
                break
            default:
                preservedBlocks.append((blockType, blockData))
            }
        }

        let audioFrames = data.subdata(in: cursor..<data.count)

        var newBlocks: [(UInt8, Data)] = preservedBlocks
        let commentBlock = buildVorbisCommentBlock(metadata: metadata, extraComments: preservedComments)
        newBlocks.append((4, commentBlock))

        if let art = metadata.artwork?.normalizedForEmbedding() {
            let picBlock = buildFLACPictureBlock(art)
            newBlocks.append((6, picBlock))
        }

        // Add padding block
        newBlocks.append((1, Data(repeating: 0, count: 1024)))

        var output = Data(capacity: data.count + 65536)
        output.append(contentsOf: [0x66, 0x4C, 0x61, 0x43]) // "fLaC"

        for (index, (blockType, blockData)) in newBlocks.enumerated() {
            let lastFlag: UInt8 = (index == newBlocks.count - 1) ? 0x80 : 0x00
            let size = blockData.count
            output.append(lastFlag | (blockType & 0x7F))
            output.append(UInt8((size >> 16) & 0xFF))
            output.append(UInt8((size >> 8) & 0xFF))
            output.append(UInt8(size & 0xFF))
            output.append(blockData)
        }

        output.append(audioFrames)
        try AtomicFileWriter.write(output, to: url)
    }

    // MARK: - Vorbis Comment Shared Helpers

    public static func parseVorbisComment(_ data: Data) -> [(String, String)] {
        guard data.count >= 8 else { return [] }
        var offset = 0
        let vendorLen = readLE32(data, at: offset)
        offset += 4
        guard offset + vendorLen + 4 <= data.count else { return [] }
        offset += vendorLen

        let count = readLE32(data, at: offset)
        offset += 4
        var result: [(String, String)] = []

        for _ in 0..<count {
            guard offset + 4 <= data.count else { break }
            let len = readLE32(data, at: offset)
            offset += 4
            guard len >= 0, offset + len <= data.count else { break }
            let entryData = data.subdata(in: offset..<(offset + len))
            offset += len
            if let str = String(data: entryData, encoding: .utf8),
               let eq = str.firstIndex(of: "=") {
                let key = String(str[..<eq])
                let val = String(str[str.index(after: eq)...])
                result.append((key, val))
            }
        }
        return result
    }

    public static func applyVorbisComments(_ pairs: [(String, String)], to meta: inout AudioMetadata) {
        for (rawKey, value) in pairs {
            let key = rawKey.uppercased()
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            switch key {
            case "TITLE": meta.title = trimmed
            case "ARTIST": meta.artist = trimmed
            case "ALBUM": meta.album = trimmed
            case "ALBUMARTIST", "ALBUM ARTIST": meta.albumArtist = trimmed
            case "DATE", "YEAR":
                if meta.year.isEmpty || key == "DATE" {
                    meta.year = ID3Codec.extractYear(trimmed)
                }
            case "GENRE": meta.genre = trimmed
            case "TRACKNUMBER":
                let (num, tot) = ID3Codec.splitSlashPair(trimmed)
                meta.trackNumber = num
                if !tot.isEmpty { meta.trackTotal = tot }
            case "TRACKTOTAL", "TOTALTRACKS": meta.trackTotal = trimmed
            case "DISCNUMBER":
                let (num, tot) = ID3Codec.splitSlashPair(trimmed)
                meta.discNumber = num
                if !tot.isEmpty { meta.discTotal = tot }
            case "DISCTOTAL", "TOTALDISCS": meta.discTotal = trimmed
            case "BPM": meta.bpm = trimmed
            case "COMMENT", "DESCRIPTION":
                if meta.comment.isEmpty { meta.comment = trimmed }
            case "COMPOSER": meta.composer = trimmed
            case "ISRC": meta.isrc = trimmed
            case "METADATA_BLOCK_PICTURE":
                if meta.artwork == nil,
                   let decoded = Data(base64Encoded: trimmed),
                   let (_, art) = parseFLACPicture(decoded) {
                    meta.artwork = art
                }
            default:
                break
            }
        }
    }

    public static func buildVorbisCommentBlock(
        metadata: AudioMetadata,
        extraComments: [(String, String)],
        embedBase64Picture: Bool = false
    ) -> Data {
        var entries: [(String, String)] = extraComments
        func add(_ k: String, _ v: String) {
            let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { entries.append((k, t)) }
        }

        add("TITLE", metadata.title)
        add("ARTIST", metadata.artist)
        add("ALBUM", metadata.album)
        add("ALBUMARTIST", metadata.albumArtist)
        add("DATE", ID3Codec.extractYear(metadata.year))
        add("GENRE", metadata.genre)
        add("TRACKNUMBER", metadata.trackNumber)
        add("TRACKTOTAL", metadata.trackTotal)
        add("DISCNUMBER", metadata.discNumber)
        add("DISCTOTAL", metadata.discTotal)
        add("BPM", metadata.bpm)
        add("COMMENT", metadata.comment)
        add("COMPOSER", metadata.composer)
        add("ISRC", metadata.isrc)

        if embedBase64Picture, let art = metadata.artwork?.normalizedForEmbedding() {
            let picData = buildFLACPictureBlock(art)
            entries.append(("METADATA_BLOCK_PICTURE", picData.base64EncodedString()))
        }

        let vendor = Data("TagCraft 1.0".utf8)
        var block = Data()
        block.append(contentsOf: encodeLE32(vendor.count))
        block.append(vendor)
        block.append(contentsOf: encodeLE32(entries.count))

        for (k, v) in entries {
            let line = Data("\(k)=\(v)".utf8)
            block.append(contentsOf: encodeLE32(line.count))
            block.append(line)
        }
        return block
    }

    public static func parseFLACPicture(_ data: Data) -> (UInt32, ArtworkData)? {
        guard data.count >= 32 else { return nil }
        var offset = 0
        let picType = UInt32(ID3Codec.decodeBigEndian32(data[0], data[1], data[2], data[3]))
        offset += 4
        let mimeLen = ID3Codec.decodeBigEndian32(data[offset], data[offset + 1], data[offset + 2], data[offset + 3])
        offset += 4
        guard mimeLen >= 0, offset + mimeLen + 4 <= data.count else { return nil }
        let mime = String(data: data.subdata(in: offset..<(offset + mimeLen)), encoding: .ascii) ?? "image/jpeg"
        offset += mimeLen

        let descLen = ID3Codec.decodeBigEndian32(data[offset], data[offset + 1], data[offset + 2], data[offset + 3])
        offset += 4
        guard descLen >= 0, offset + descLen + 20 <= data.count else { return nil }
        offset += descLen
        offset += 16 // width, height, depth, colors

        let imgLen = ID3Codec.decodeBigEndian32(data[offset], data[offset + 1], data[offset + 2], data[offset + 3])
        offset += 4
        guard imgLen > 32, offset + imgLen <= data.count else { return nil }
        let imgData = data.subdata(in: offset..<(offset + imgLen))
        return (picType, ArtworkData(data: imgData, mimeType: mime))
    }

    public static func buildFLACPictureBlock(_ artwork: ArtworkData) -> Data {
        let mimeData = Data(artwork.mimeType.utf8)
        var block = Data(capacity: 32 + mimeData.count + artwork.data.count)
        block.append(contentsOf: ID3Codec.encodeBigEndian32(3)) // Front Cover
        block.append(contentsOf: ID3Codec.encodeBigEndian32(mimeData.count))
        block.append(mimeData)
        block.append(contentsOf: ID3Codec.encodeBigEndian32(0)) // empty description
        block.append(contentsOf: ID3Codec.encodeBigEndian32(artwork.width))
        block.append(contentsOf: ID3Codec.encodeBigEndian32(artwork.height))
        block.append(contentsOf: ID3Codec.encodeBigEndian32(24)) // color depth
        block.append(contentsOf: ID3Codec.encodeBigEndian32(0)) // indexed colors
        block.append(contentsOf: ID3Codec.encodeBigEndian32(artwork.data.count))
        block.append(artwork.data)
        return block
    }

    public static func readLE32(_ data: Data, at offset: Int) -> Int {
        Int(data[offset]) |
        (Int(data[offset + 1]) << 8) |
        (Int(data[offset + 2]) << 16) |
        (Int(data[offset + 3]) << 24)
    }

    public static func encodeLE32(_ value: Int) -> [UInt8] {
        [
            UInt8(value & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 24) & 0xFF)
        ]
    }
}
