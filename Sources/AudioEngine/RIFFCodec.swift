import Foundation

public enum RIFFCodec {
    // MARK: - WAV (RIFF / WAVE — ID3 chunk + LIST/INFO fallback)

    public static func readWAV(from url: URL) throws -> AudioMetadata {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 12,
              String(data: data.subdata(in: 0..<4), encoding: .ascii) == "RIFF",
              String(data: data.subdata(in: 8..<12), encoding: .ascii) == "WAVE"
        else {
            throw AudioTagError.invalidFileFormat("File is not a valid WAV")
        }

        var id3Meta: AudioMetadata?
        var infoMeta = AudioMetadata()
        var cursor = 12

        while cursor + 8 <= data.count {
            let chunkID = String(data: data.subdata(in: cursor..<(cursor + 4)), encoding: .ascii) ?? ""
            let chunkSize = FLACCodec.readLE32(data, at: cursor + 4)
            let payloadStart = cursor + 8
            guard chunkSize >= 0, payloadStart + chunkSize <= data.count else { break }
            let payload = data.subdata(in: payloadStart..<(payloadStart + chunkSize))

            if chunkID.lowercased() == "id3 " {
                id3Meta = ID3Codec.parseID3v2(from: payload)
            } else if chunkID == "LIST", payload.count >= 4,
                      String(data: payload.subdata(in: 0..<4), encoding: .ascii) == "INFO" {
                parseWAVInfoList(payload.subdata(in: 4..<payload.count), into: &infoMeta)
            }

            cursor = payloadStart + chunkSize + (chunkSize % 2)
        }

        if let id3Meta {
            return id3Meta.merged(with: infoMeta, overwriteExisting: false, includeArtwork: false)
        }
        return infoMeta
    }

    public static func writeWAV(metadata: AudioMetadata, to url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 12,
              String(data: data.subdata(in: 0..<4), encoding: .ascii) == "RIFF",
              String(data: data.subdata(in: 8..<12), encoding: .ascii) == "WAVE"
        else {
            throw AudioTagError.invalidFileFormat("File is not a valid WAV")
        }

        var preservedChunks = Data()
        var existingID3: Data?
        var cursor = 12

        while cursor + 8 <= data.count {
            let chunkID = String(data: data.subdata(in: cursor..<(cursor + 4)), encoding: .ascii) ?? ""
            let chunkSize = FLACCodec.readLE32(data, at: cursor + 4)
            let payloadStart = cursor + 8
            guard chunkSize >= 0, payloadStart + chunkSize <= data.count else { break }
            let paddedEnd = min(data.count, payloadStart + chunkSize + (chunkSize % 2))

            if chunkID.lowercased() == "id3 " {
                existingID3 = data.subdata(in: payloadStart..<(payloadStart + chunkSize))
            } else if chunkID == "LIST", chunkSize >= 4,
                      String(data: data.subdata(in: payloadStart..<(payloadStart + 4)), encoding: .ascii) == "INFO" {
                // will rebuild cleanly
            } else {
                preservedChunks.append(data.subdata(in: cursor..<paddedEnd))
            }
            cursor = paddedEnd
        }

        // Append clean LIST/INFO chunk
        let infoChunk = buildWAVInfoChunk(metadata: metadata)
        preservedChunks.append(infoChunk)

        // Append id3  chunk (standard for WAV tags + cover art in Apple Music / Tag Editor / DJ tools)
        let id3Tag = ID3Codec.buildID3v23Tag(metadata: metadata, existingTagData: existingID3)
        preservedChunks.append(Data("id3 ".utf8))
        preservedChunks.append(contentsOf: FLACCodec.encodeLE32(id3Tag.count))
        preservedChunks.append(id3Tag)
        if id3Tag.count % 2 != 0 {
            preservedChunks.append(0x00)
        }

        let riffSize = 4 + preservedChunks.count
        guard riffSize <= Int(UInt32.max) else {
            throw AudioTagError.writeFailed("Размер WAV-файла превышает лимит формата RIFF (4 ГБ)")
        }

        var output = Data(capacity: 12 + preservedChunks.count)
        output.append(Data("RIFF".utf8))
        output.append(contentsOf: FLACCodec.encodeLE32(riffSize))
        output.append(Data("WAVE".utf8))
        output.append(preservedChunks)

        try AtomicFileWriter.write(output, to: url)
    }

    // MARK: - AIFF (FORM / AIFF or AIFC — ID3  chunk)

    public static func readAIFF(from url: URL) throws -> AudioMetadata {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 12,
              String(data: data.subdata(in: 0..<4), encoding: .ascii) == "FORM"
        else {
            throw AudioTagError.invalidFileFormat("File is not a valid AIFF")
        }

        var cursor = 12
        while cursor + 8 <= data.count {
            let chunkID = String(data: data.subdata(in: cursor..<(cursor + 4)), encoding: .ascii) ?? ""
            let chunkSize = ID3Codec.decodeBigEndian32(data[cursor + 4], data[cursor + 5], data[cursor + 6], data[cursor + 7])
            let payloadStart = cursor + 8
            guard chunkSize >= 0, payloadStart + chunkSize <= data.count else { break }

            if chunkID.lowercased() == "id3 " {
                let payload = data.subdata(in: payloadStart..<(payloadStart + chunkSize))
                if let meta = ID3Codec.parseID3v2(from: payload) {
                    return meta
                }
            }
            cursor = payloadStart + chunkSize + (chunkSize % 2)
        }
        return AudioMetadata()
    }

    public static func writeAIFF(metadata: AudioMetadata, to url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 12,
              String(data: data.subdata(in: 0..<4), encoding: .ascii) == "FORM"
        else {
            throw AudioTagError.invalidFileFormat("File is not a valid AIFF")
        }

        let formType = data.subdata(in: 8..<12)
        var preservedChunks = Data()
        var existingID3: Data?
        var cursor = 12

        while cursor + 8 <= data.count {
            let chunkID = String(data: data.subdata(in: cursor..<(cursor + 4)), encoding: .ascii) ?? ""
            let chunkSize = ID3Codec.decodeBigEndian32(data[cursor + 4], data[cursor + 5], data[cursor + 6], data[cursor + 7])
            let payloadStart = cursor + 8
            guard chunkSize >= 0, payloadStart + chunkSize <= data.count else { break }
            let paddedEnd = min(data.count, payloadStart + chunkSize + (chunkSize % 2))

            if chunkID.lowercased() == "id3 " {
                existingID3 = data.subdata(in: payloadStart..<(payloadStart + chunkSize))
            } else {
                preservedChunks.append(data.subdata(in: cursor..<paddedEnd))
            }
            cursor = paddedEnd
        }

        let id3Tag = ID3Codec.buildID3v23Tag(metadata: metadata, existingTagData: existingID3)
        preservedChunks.append(Data("ID3 ".utf8))
        preservedChunks.append(contentsOf: ID3Codec.encodeBigEndian32(id3Tag.count))
        preservedChunks.append(id3Tag)
        if id3Tag.count % 2 != 0 {
            preservedChunks.append(0x00)
        }

        let formSize = 4 + preservedChunks.count
        var output = Data(capacity: 12 + preservedChunks.count)
        output.append(Data("FORM".utf8))
        output.append(contentsOf: ID3Codec.encodeBigEndian32(formSize))
        output.append(formType)
        output.append(preservedChunks)

        try AtomicFileWriter.write(output, to: url)
    }

    // MARK: - Helpers

    private static func parseWAVInfoList(_ data: Data, into meta: inout AudioMetadata) {
        var cursor = 0
        while cursor + 8 <= data.count {
            let id = String(data: data.subdata(in: cursor..<(cursor + 4)), encoding: .ascii) ?? ""
            let size = FLACCodec.readLE32(data, at: cursor + 4)
            let start = cursor + 8
            guard size >= 0, start + size <= data.count else { break }
            let valData = data.subdata(in: start..<(start + size))
            let val = (String(data: valData, encoding: .utf8) ?? String(data: valData, encoding: .isoLatin1) ?? "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines))
            switch id {
            case "INAM": meta.title = val
            case "IART": meta.artist = val
            case "IPRD": meta.album = val
            case "ICRD": meta.year = ID3Codec.extractYear(val)
            case "IGNR": meta.genre = val
            case "ICMT": meta.comment = val
            case "IPRT", "ITRK": meta.trackNumber = val
            default: break
            }
            cursor = start + size + (size % 2)
        }
    }

    private static func buildWAVInfoChunk(metadata: AudioMetadata) -> Data {
        var subchunks = Data()
        func add(_ id: String, _ val: String) {
            let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            var bytes = Data(trimmed.utf8)
            bytes.append(0x00)
            subchunks.append(Data(id.utf8))
            subchunks.append(contentsOf: FLACCodec.encodeLE32(bytes.count))
            subchunks.append(bytes)
            if bytes.count % 2 != 0 { subchunks.append(0x00) }
        }
        add("INAM", metadata.title)
        add("IART", metadata.artist)
        add("IPRD", metadata.album)
        add("ICRD", ID3Codec.extractYear(metadata.year))
        add("IGNR", metadata.genre)
        add("ICMT", metadata.comment)
        add("ITRK", metadata.trackNumber)

        guard !subchunks.isEmpty else { return Data() }
        var chunk = Data()
        chunk.append(Data("LIST".utf8))
        chunk.append(contentsOf: FLACCodec.encodeLE32(4 + subchunks.count))
        chunk.append(Data("INFO".utf8))
        chunk.append(subchunks)
        return chunk
    }
}
