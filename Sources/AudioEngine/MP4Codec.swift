import Foundation

public enum MP4Codec {
    private static let managedIlstTypes: Set<[UInt8]> = [
        [0xA9, 0x6E, 0x61, 0x6D], // ©nam
        [0xA9, 0x41, 0x52, 0x54], // ©ART
        [0xA9, 0x61, 0x6C, 0x62], // ©alb
        [0x61, 0x41, 0x52, 0x54], // aART
        [0xA9, 0x64, 0x61, 0x79], // ©day
        [0xA9, 0x67, 0x65, 0x6E], // ©gen
        [0x67, 0x6E, 0x72, 0x65], // gnre
        [0x74, 0x72, 0x6B, 0x6E], // trkn
        [0x64, 0x69, 0x73, 0x6B], // disk
        [0x74, 0x6D, 0x70, 0x6F], // tmpo
        [0xA9, 0x63, 0x6D, 0x74], // ©cmt
        [0xA9, 0x77, 0x72, 0x74], // ©wrt
        [0x63, 0x6F, 0x76, 0x72]  // covr
    ]

    private struct Atom {
        let type: [UInt8]
        let offset: Int
        let size: Int
        let headerSize: Int

        var payloadStart: Int { offset + headerSize }
        var end: Int { offset + size }
        var typeString: String { String(bytes: type, encoding: .isoLatin1) ?? "" }
    }

    public static func read(from url: URL) throws -> AudioMetadata {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        var meta = AudioMetadata()

        let topAtoms = parseAtoms(in: data, range: 0..<data.count)
        guard let moov = topAtoms.first(where: { $0.typeString == "moov" }) else {
            return meta
        }
        let moovChildren = parseAtoms(in: data, range: moov.payloadStart..<moov.end)
        guard let udta = moovChildren.first(where: { $0.typeString == "udta" }) else {
            return meta
        }
        let udtaChildren = parseAtoms(in: data, range: udta.payloadStart..<udta.end)
        guard let metaAtom = udtaChildren.first(where: { $0.typeString == "meta" }) else {
            return meta
        }
        // meta is a FullBox: 4 bytes version/flags before children
        guard metaAtom.payloadStart + 4 <= metaAtom.end else { return meta }
        let metaChildren = parseAtoms(in: data, range: (metaAtom.payloadStart + 4)..<metaAtom.end)
        guard let ilst = metaChildren.first(where: { $0.typeString == "ilst" }) else {
            return meta
        }

        let items = parseAtoms(in: data, range: ilst.payloadStart..<ilst.end)
        for item in items {
            let children = parseAtoms(in: data, range: item.payloadStart..<item.end)
            guard let dataAtom = children.first(where: { $0.typeString == "data" }),
                  dataAtom.payloadStart + 8 <= dataAtom.end
            else { continue }

            let typeIndicator = ID3Codec.decodeBigEndian32(
                data[dataAtom.payloadStart],
                data[dataAtom.payloadStart + 1],
                data[dataAtom.payloadStart + 2],
                data[dataAtom.payloadStart + 3]
            )
            let valueData = data.subdata(in: (dataAtom.payloadStart + 8)..<dataAtom.end)

            switch item.type {
            case [0xA9, 0x6E, 0x61, 0x6D]: // ©nam
                meta.title = decodeUTF8(valueData)
            case [0xA9, 0x41, 0x52, 0x54]: // ©ART
                meta.artist = decodeUTF8(valueData)
            case [0xA9, 0x61, 0x6C, 0x62]: // ©alb
                meta.album = decodeUTF8(valueData)
            case [0x61, 0x41, 0x52, 0x54]: // aART
                meta.albumArtist = decodeUTF8(valueData)
            case [0xA9, 0x64, 0x61, 0x79]: // ©day
                meta.year = ID3Codec.extractYear(decodeUTF8(valueData))
            case [0xA9, 0x67, 0x65, 0x6E]: // ©gen
                meta.genre = decodeUTF8(valueData)
            case [0x67, 0x6E, 0x72, 0x65]: // gnre
                if meta.genre.isEmpty && valueData.count >= 2 {
                    let idx = ((Int(valueData[0]) << 8) | Int(valueData[1])) - 1
                    if idx >= 0 && idx < ID3Codec.id3v1Genres.count {
                        meta.genre = ID3Codec.id3v1Genres[idx]
                    }
                }
            case [0x74, 0x72, 0x6B, 0x6E]: // trkn
                if valueData.count >= 4 {
                    let num = (Int(valueData[2]) << 8) | Int(valueData[3])
                    if num > 0 { meta.trackNumber = "\(num)" }
                    if valueData.count >= 6 {
                        let tot = (Int(valueData[4]) << 8) | Int(valueData[5])
                        if tot > 0 { meta.trackTotal = "\(tot)" }
                    }
                }
            case [0x64, 0x69, 0x73, 0x6B]: // disk
                if valueData.count >= 4 {
                    let num = (Int(valueData[2]) << 8) | Int(valueData[3])
                    if num > 0 { meta.discNumber = "\(num)" }
                    if valueData.count >= 6 {
                        let tot = (Int(valueData[4]) << 8) | Int(valueData[5])
                        if tot > 0 { meta.discTotal = "\(tot)" }
                    }
                }
            case [0x74, 0x6D, 0x70, 0x6F]: // tmpo
                if valueData.count >= 2 {
                    let bpm = (Int(valueData[0]) << 8) | Int(valueData[1])
                    if bpm > 0 { meta.bpm = "\(bpm)" }
                }
            case [0xA9, 0x63, 0x6D, 0x74]: // ©cmt
                meta.comment = decodeUTF8(valueData)
            case [0xA9, 0x77, 0x72, 0x74]: // ©wrt
                meta.composer = decodeUTF8(valueData)
            case [0x63, 0x6F, 0x76, 0x72]: // covr
                if valueData.count > 32 {
                    let mime = (typeIndicator == 14) ? "image/png" : ArtworkData.detectMimeType(valueData)
                    meta.artwork = ArtworkData(data: valueData, mimeType: mime)
                }
            default:
                break
            }
        }

        return meta
    }

    public static func write(metadata: AudioMetadata, to url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let topAtoms = parseAtoms(in: data, range: 0..<data.count)
        guard let moov = topAtoms.first(where: { $0.typeString == "moov" }) else {
            throw AudioTagError.invalidFileFormat("Missing moov atom in MP4/M4A file")
        }

        // Preserve unmanaged ilst items and other atoms inside meta/udta/moov
        var preservedIlstRaw = Data()
        var preservedMetaOthers = Data()
        var hasExistingHdlr = false
        var preservedUdtaOthers = Data()
        var preservedMoovOthers = Data()

        let moovChildren = parseAtoms(in: data, range: moov.payloadStart..<moov.end)
        for child in moovChildren {
            if child.typeString == "udta" {
                let udtaChildren = parseAtoms(in: data, range: child.payloadStart..<child.end)
                for uChild in udtaChildren {
                    if uChild.typeString == "meta" && uChild.payloadStart + 4 <= uChild.end {
                        let metaChildren = parseAtoms(in: data, range: (uChild.payloadStart + 4)..<uChild.end)
                        for mChild in metaChildren {
                            if mChild.typeString == "ilst" {
                                let items = parseAtoms(in: data, range: mChild.payloadStart..<mChild.end)
                                for item in items where !managedIlstTypes.contains(item.type) {
                                    preservedIlstRaw.append(data.subdata(in: item.offset..<item.end))
                                }
                            } else {
                                if mChild.typeString == "hdlr" {
                                    hasExistingHdlr = true
                                }
                                preservedMetaOthers.append(data.subdata(in: mChild.offset..<mChild.end))
                            }
                        }
                    } else {
                        preservedUdtaOthers.append(data.subdata(in: uChild.offset..<uChild.end))
                    }
                }
            } else {
                preservedMoovOthers.append(data.subdata(in: child.offset..<child.end))
            }
        }

        let newIlst = buildIlstAtom(metadata: metadata, preservedRawItems: preservedIlstRaw)
        var metaPayload = Data([0x00, 0x00, 0x00, 0x00]) // FullBox version+flags
        if !hasExistingHdlr {
            metaPayload.append(buildMdirHdlrAtom())
        }
        metaPayload.append(preservedMetaOthers)
        metaPayload.append(newIlst)
        let newMeta = wrapAtom(type: Array("meta".utf8), payload: metaPayload)

        var udtaPayload = preservedUdtaOthers
        udtaPayload.append(newMeta)
        let newUdta = wrapAtom(type: Array("udta".utf8), payload: udtaPayload)

        var newMoovPayload = preservedMoovOthers
        newMoovPayload.append(newUdta)
        var newMoov = wrapAtom(type: Array("moov".utf8), payload: newMoovPayload)

        let delta = newMoov.count - moov.size

        // If any mdat occurs AFTER moov, shift chunk offsets inside newMoov by delta
        let hasMdatAfterMoov = topAtoms.contains { $0.typeString == "mdat" && $0.offset > moov.offset }
        if hasMdatAfterMoov && delta != 0 {
            try shiftChunkOffsets(in: &newMoov, range: 8..<newMoov.count, delta: Int64(delta), thresholdOffset: Int64(moov.end))
        }

        var output = Data(capacity: data.count + max(delta, 0))
        output.append(data.subdata(in: 0..<moov.offset))
        output.append(newMoov)
        if moov.end < data.count {
            output.append(data.subdata(in: moov.end..<data.count))
        }

        try AtomicFileWriter.write(output, to: url)
    }

    // MARK: - Atom Builders

    private static func buildMdirHdlrAtom() -> Data {
        var payload = Data()
        payload.append(contentsOf: [0x00, 0x00, 0x00, 0x00]) // version/flags
        payload.append(contentsOf: [0x00, 0x00, 0x00, 0x00]) // pre_defined
        payload.append(contentsOf: "mdir".utf8)
        payload.append(contentsOf: "appl".utf8)
        payload.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 0, 0]) // reserved + empty name
        return wrapAtom(type: Array("hdlr".utf8), payload: payload)
    }

    private static func buildIlstAtom(metadata: AudioMetadata, preservedRawItems: Data) -> Data {
        var payload = preservedRawItems

        func addText(_ type: [UInt8], _ value: String) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let dataAtom = buildDataAtom(typeIndicator: 1, value: Data(trimmed.utf8))
            payload.append(wrapAtom(type: type, payload: dataAtom))
        }

        addText([0xA9, 0x6E, 0x61, 0x6D], metadata.title)
        addText([0xA9, 0x41, 0x52, 0x54], metadata.artist)
        addText([0xA9, 0x61, 0x6C, 0x62], metadata.album)
        addText([0x61, 0x41, 0x52, 0x54], metadata.albumArtist)
        addText([0xA9, 0x64, 0x61, 0x79], ID3Codec.extractYear(metadata.year))
        addText([0xA9, 0x67, 0x65, 0x6E], metadata.genre)
        addText([0xA9, 0x63, 0x6D, 0x74], metadata.comment)
        addText([0xA9, 0x77, 0x72, 0x74], metadata.composer)

        if let trk = Int(metadata.trackNumber), trk > 0 {
            let tot = Int(metadata.trackTotal) ?? 0
            let bytes: [UInt8] = [
                0, 0,
                UInt8((trk >> 8) & 0xFF), UInt8(trk & 0xFF),
                UInt8((tot >> 8) & 0xFF), UInt8(tot & 0xFF),
                0, 0
            ]
            payload.append(wrapAtom(type: [0x74, 0x72, 0x6B, 0x6E], payload: buildDataAtom(typeIndicator: 0, value: Data(bytes))))
        }

        if let dsk = Int(metadata.discNumber), dsk > 0 {
            let tot = Int(metadata.discTotal) ?? 0
            let bytes: [UInt8] = [
                0, 0,
                UInt8((dsk >> 8) & 0xFF), UInt8(dsk & 0xFF),
                UInt8((tot >> 8) & 0xFF), UInt8(tot & 0xFF)
            ]
            payload.append(wrapAtom(type: [0x64, 0x69, 0x73, 0x6B], payload: buildDataAtom(typeIndicator: 0, value: Data(bytes))))
        }

        if let bpm = Int(metadata.bpm), bpm > 0 {
            let bytes: [UInt8] = [UInt8((bpm >> 8) & 0xFF), UInt8(bpm & 0xFF)]
            payload.append(wrapAtom(type: [0x74, 0x6D, 0x70, 0x6F], payload: buildDataAtom(typeIndicator: 21, value: Data(bytes))))
        }

        if let art = metadata.artwork?.normalizedForEmbedding() {
            let typeCode = art.isPNG ? 14 : 13
            payload.append(wrapAtom(type: [0x63, 0x6F, 0x76, 0x72], payload: buildDataAtom(typeIndicator: typeCode, value: art.data)))
        }

        return wrapAtom(type: Array("ilst".utf8), payload: payload)
    }

    private static func buildDataAtom(typeIndicator: Int, value: Data) -> Data {
        var payload = Data(capacity: 8 + value.count)
        payload.append(contentsOf: ID3Codec.encodeBigEndian32(typeIndicator))
        payload.append(contentsOf: [0, 0, 0, 0])
        payload.append(value)
        return wrapAtom(type: Array("data".utf8), payload: payload)
    }

    private static func wrapAtom(type: [UInt8], payload: Data) -> Data {
        let totalSize = 8 + payload.count
        var atom = Data(capacity: totalSize)
        atom.append(contentsOf: ID3Codec.encodeBigEndian32(totalSize))
        atom.append(contentsOf: type.prefix(4))
        atom.append(payload)
        return atom
    }

    // MARK: - Atom Parser & Chunk Offset Shifter

    private static func parseAtoms(in data: Data, range: Range<Int>) -> [Atom] {
        var result: [Atom] = []
        var cursor = range.lowerBound
        while cursor + 8 <= range.upperBound {
            let size32 = UInt32(data[cursor]) << 24 |
                         UInt32(data[cursor + 1]) << 16 |
                         UInt32(data[cursor + 2]) << 8 |
                         UInt32(data[cursor + 3])
            let type = [data[cursor + 4], data[cursor + 5], data[cursor + 6], data[cursor + 7]]
            let size: Int
            let headerSize: Int
            if size32 == 1 {
                guard cursor + 16 <= range.upperBound else { break }
                var size64: UInt64 = 0
                for i in 0..<8 {
                    size64 = (size64 << 8) | UInt64(data[cursor + 8 + i])
                }
                size = Int(min(size64, UInt64(range.upperBound - cursor)))
                headerSize = 16
            } else if size32 == 0 {
                size = range.upperBound - cursor
                headerSize = 8
            } else {
                size = Int(size32)
                headerSize = 8
            }
            guard size >= headerSize, cursor + size <= range.upperBound else { break }
            result.append(Atom(type: type, offset: cursor, size: size, headerSize: headerSize))
            cursor += size
        }
        return result
    }

    private static let containerAtoms: Set<String> = [
        "moov", "trak", "mdia", "minf", "stbl", "edts", "dinf"
    ]

    private static func shiftChunkOffsets(in data: inout Data, range: Range<Int>, delta: Int64, thresholdOffset: Int64) throws {
        let atoms = parseAtoms(in: data, range: range)
        let thresholdU64 = UInt64(max(0, thresholdOffset))

        for atom in atoms {
            let name = atom.typeString
            if containerAtoms.contains(name) {
                try shiftChunkOffsets(in: &data, range: atom.payloadStart..<atom.end, delta: delta, thresholdOffset: thresholdOffset)
            } else if name == "stco" {
                // FullBox: 4 bytes version/flags, 4 bytes entry count, then N * UInt32
                let start = atom.payloadStart
                guard start + 8 <= atom.end else { continue }
                let count = ID3Codec.decodeBigEndian32(data[start + 4], data[start + 5], data[start + 6], data[start + 7])
                var pos = start + 8
                for _ in 0..<count {
                    guard pos + 4 <= atom.end else { break }
                    let val = UInt32(data[pos]) << 24 | UInt32(data[pos + 1]) << 16 | UInt32(data[pos + 2]) << 8 | UInt32(data[pos + 3])
                    let signed = Int64(val)
                    if signed >= thresholdOffset {
                        let shifted = signed + delta
                        guard shifted >= 0, shifted <= Int64(UInt32.max) else {
                            throw AudioTagError.writeFailed("Смещение stco превышает 4 ГБ при изменении размера moov")
                        }
                        let updated = UInt32(shifted)
                        data[pos] = UInt8((updated >> 24) & 0xFF)
                        data[pos + 1] = UInt8((updated >> 16) & 0xFF)
                        data[pos + 2] = UInt8((updated >> 8) & 0xFF)
                        data[pos + 3] = UInt8(updated & 0xFF)
                    }
                    pos += 4
                }
            } else if name == "co64" {
                let start = atom.payloadStart
                guard start + 8 <= atom.end else { continue }
                let count = ID3Codec.decodeBigEndian32(data[start + 4], data[start + 5], data[start + 6], data[start + 7])
                var pos = start + 8
                for _ in 0..<count {
                    guard pos + 8 <= atom.end else { break }
                    var val: UInt64 = 0
                    for i in 0..<8 {
                        val = (val << 8) | UInt64(data[pos + i])
                    }
                    if val >= thresholdU64 {
                        let updated: UInt64
                        if delta >= 0 {
                            let (sum, overflow) = val.addingReportingOverflow(UInt64(delta))
                            guard !overflow else {
                                throw AudioTagError.writeFailed("Переполнение смещения co64 при изменении размера moov")
                            }
                            updated = sum
                        } else {
                            let mag = UInt64(delta.magnitude)
                            updated = val >= mag ? (val - mag) : 0
                        }
                        for i in 0..<8 {
                            data[pos + i] = UInt8((updated >> ((7 - i) * 8)) & 0xFF)
                        }
                    }
                    pos += 8
                }
            }
        }
    }

    private static func decodeUTF8(_ data: Data) -> String {
        (String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines))
    }
}
