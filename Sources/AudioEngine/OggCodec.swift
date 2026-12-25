import Foundation

public enum OggCodec {
    private static let managedKeys: Set<String> = [
        "TITLE", "ARTIST", "ALBUM", "ALBUMARTIST", "ALBUM ARTIST",
        "DATE", "YEAR", "GENRE",
        "TRACKNUMBER", "TRACKTOTAL", "TOTALTRACKS",
        "DISCNUMBER", "DISCTOTAL", "TOTALDISCS",
        "BPM", "COMMENT", "DESCRIPTION", "COMPOSER", "ISRC",
        "METADATA_BLOCK_PICTURE"
    ]

    private struct OggPage {
        let headerType: UInt8
        let granule: Data // 8 bytes
        let serial: Data // 4 bytes
        let sequence: UInt32
        let segmentTable: [UInt8]
        let payload: Data
        let totalRange: Range<Int>
    }

    private static let crcTable: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var r = UInt32(i) << 24
            for _ in 0..<8 {
                if (r & 0x80000000) != 0 {
                    r = (r << 1) ^ 0x04C11DB7
                } else {
                    r <<= 1
                }
            }
            table[i] = r
        }
        return table
    }()

    public static func read(from url: URL) throws -> AudioMetadata {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let pages = parsePages(from: data, maxPages: 32)
        guard pages.count >= 2 else { return AudioMetadata() }

        let (commentPacket, _, _, _) = extractSecondPacket(from: pages)
        guard let packet = commentPacket else { return AudioMetadata() }

        var meta = AudioMetadata()
        if packet.count > 7,
           packet[0] == 0x03,
           String(data: packet.subdata(in: 1..<7), encoding: .ascii) == "vorbis" {
            let pairs = FLACCodec.parseVorbisComment(packet.subdata(in: 7..<packet.count))
            FLACCodec.applyVorbisComments(pairs, to: &meta)
        } else if packet.count > 8,
                  String(data: packet.subdata(in: 0..<8), encoding: .ascii) == "OpusTags" {
            let pairs = FLACCodec.parseVorbisComment(packet.subdata(in: 8..<packet.count))
            FLACCodec.applyVorbisComments(pairs, to: &meta)
        }
        return meta
    }

    public static func write(metadata: AudioMetadata, to url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let allPages = parsePages(from: data, maxPages: Int.max)
        guard allPages.count >= 2 else {
            throw AudioTagError.invalidFileFormat("Invalid OGG/Opus file structure")
        }

        let (packetOpt, firstPageIdx, lastPageIdx, trailingPackets) = extractSecondPacket(from: allPages)
        guard let oldPacket = packetOpt else {
            throw AudioTagError.invalidFileFormat("OGG/Opus tag header not found")
        }

        let isVorbis = oldPacket.count > 7 &&
            oldPacket[0] == 0x03 &&
            String(data: oldPacket.subdata(in: 1..<7), encoding: .ascii) == "vorbis"
        let isOpus = oldPacket.count > 8 &&
            String(data: oldPacket.subdata(in: 0..<8), encoding: .ascii) == "OpusTags"

        guard isVorbis || isOpus else {
            throw AudioTagError.invalidFileFormat("Unsupported codec inside OGG container")
        }

        let headerPrefixLen = isVorbis ? 7 : 8
        let existingPairs = FLACCodec.parseVorbisComment(oldPacket.subdata(in: headerPrefixLen..<oldPacket.count))
        let preserved = existingPairs.filter { !managedKeys.contains($0.0.uppercased()) }

        var newPacket = Data()
        if isVorbis {
            newPacket.append(0x03)
            newPacket.append(Data("vorbis".utf8))
            newPacket.append(FLACCodec.buildVorbisCommentBlock(metadata: metadata, extraComments: preserved, embedBase64Picture: true))
            newPacket.append(0x01) // framing bit for Vorbis
        } else {
            newPacket.append(Data("OpusTags".utf8))
            newPacket.append(FLACCodec.buildVorbisCommentBlock(metadata: metadata, extraComments: preserved, embedBase64Picture: true))
        }

        let serial = allPages[0].serial
        var output = Data(capacity: data.count + newPacket.count)

        // Write pages before the comment packet (e.g. identification header page 0)
        for i in 0..<firstPageIdx {
            output.append(data.subdata(in: allPages[i].totalRange))
        }

        // Write new comment packet across as many Ogg pages as needed
        var seq: UInt32 = UInt32(firstPageIdx)
        let commentPages = buildPagesForPacket(newPacket, serial: serial, startingSequence: &seq)
        output.append(commentPages)

        // If Vorbis setup header shared the last comment page, emit it on its own page(s)
        if !trailingPackets.isEmpty {
            for pkt in trailingPackets {
                output.append(buildPagesForPacket(pkt, serial: serial, startingSequence: &seq))
            }
        }

        // Re-sequence all remaining audio pages and recompute CRC
        for i in (lastPageIdx + 1)..<allPages.count {
            let page = allPages[i]
            output.append(
                encodeOggPage(
                    headerType: page.headerType,
                    granule: page.granule,
                    serial: page.serial,
                    sequence: seq,
                    segmentTable: page.segmentTable,
                    payload: page.payload
                )
            )
            seq += 1
        }

        try AtomicFileWriter.write(output, to: url)
    }

    // MARK: - Ogg Framing Helpers

    private static func parsePages(from data: Data, maxPages: Int) -> [OggPage] {
        var pages: [OggPage] = []
        var offset = 0
        while offset + 27 <= data.count && pages.count < maxPages {
            guard data[offset] == 0x4F, data[offset + 1] == 0x67,
                  data[offset + 2] == 0x67, data[offset + 3] == 0x53 // "OggS"
            else { break }

            let headerType = data[offset + 5]
            let granule = data.subdata(in: (offset + 6)..<(offset + 14))
            let serial = data.subdata(in: (offset + 14)..<(offset + 18))
            let sequence = UInt32(FLACCodec.readLE32(data, at: offset + 18))
            let segCount = Int(data[offset + 26])
            let segStart = offset + 27
            guard segStart + segCount <= data.count else { break }

            let segTable = [UInt8](data.subdata(in: segStart..<(segStart + segCount)))
            let payloadLen = segTable.reduce(0) { $0 + Int($1) }
            let payloadStart = segStart + segCount
            let pageEnd = payloadStart + payloadLen
            guard pageEnd <= data.count else { break }

            let payload = data.subdata(in: payloadStart..<pageEnd)
            pages.append(OggPage(
                headerType: headerType,
                granule: granule,
                serial: serial,
                sequence: sequence,
                segmentTable: segTable,
                payload: payload,
                totalRange: offset..<pageEnd
            ))
            offset = pageEnd
        }
        return pages
    }

    private static func extractSecondPacket(from pages: [OggPage]) -> (Data?, Int, Int, [Data]) {
        guard pages.count >= 2 else { return (nil, 0, 0, []) }
        var packetData = Data()
        let firstIdx = 1
        var lastIdx = 1
        var trailingPackets: [Data] = []
        var currentExtra = Data()
        var packetDone = false

        for i in 1..<pages.count {
            let page = pages[i]
            var pos = 0

            for seg in page.segmentTable {
                let len = Int(seg)
                let slice = page.payload.subdata(in: pos..<(pos + len))
                pos += len

                if !packetDone {
                    packetData.append(slice)
                    if seg < 255 {
                        packetDone = true
                        lastIdx = i
                    }
                } else {
                    currentExtra.append(slice)
                    if seg < 255 {
                        trailingPackets.append(currentExtra)
                        currentExtra = Data()
                        lastIdx = i
                    }
                }
            }
            if packetDone {
                lastIdx = i
                if currentExtra.isEmpty {
                    break
                }
            } else {
                lastIdx = i
            }
        }
        if !currentExtra.isEmpty {
            trailingPackets.append(currentExtra)
        }

        return (packetDone ? packetData : nil, firstIdx, lastIdx, trailingPackets)
    }

    private static func buildPagesForPacket(_ packet: Data, serial: Data, startingSequence: inout UInt32) -> Data {
        var result = Data()
        let maxPagePayload = 255 * 255 // 255 segments of 255 bytes
        var offset = 0
        var isContinuation = false

        while true {
            let remaining = packet.count - offset
            let isFinalPage = remaining < maxPagePayload
            let chunkLen = isFinalPage ? remaining : maxPagePayload
            let chunk = packet.subdata(in: offset..<(offset + chunkLen))
            offset += chunkLen

            var segs: [UInt8] = []
            var left = chunkLen
            while left >= 255 {
                segs.append(255)
                left -= 255
            }
            if isFinalPage {
                segs.append(UInt8(left))
            }

            let headerType: UInt8 = isContinuation ? 0x01 : 0x00
            let zeroGranule = Data(repeating: 0, count: 8)
            result.append(
                encodeOggPage(
                    headerType: headerType,
                    granule: zeroGranule,
                    serial: serial,
                    sequence: startingSequence,
                    segmentTable: segs,
                    payload: chunk
                )
            )
            startingSequence += 1
            isContinuation = true
            if isFinalPage { break }
        }
        return result
    }

    private static func encodeOggPage(
        headerType: UInt8,
        granule: Data,
        serial: Data,
        sequence: UInt32,
        segmentTable: [UInt8],
        payload: Data
    ) -> Data {
        var page = Data(capacity: 27 + segmentTable.count + payload.count)
        page.append(Data("OggS".utf8))
        page.append(0x00) // version
        page.append(headerType)
        page.append(granule)
        page.append(serial)
        page.append(contentsOf: FLACCodec.encodeLE32(Int(sequence)))
        page.append(contentsOf: [0, 0, 0, 0]) // CRC placeholder at bytes 22..25
        page.append(UInt8(segmentTable.count))
        page.append(contentsOf: segmentTable)
        page.append(payload)

        let crc = computeCRC32(page)
        page[22] = UInt8(crc & 0xFF)
        page[23] = UInt8((crc >> 8) & 0xFF)
        page[24] = UInt8((crc >> 16) & 0xFF)
        page[25] = UInt8((crc >> 24) & 0xFF)
        return page
    }

    private static func computeCRC32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0
        for byte in data {
            let idx = Int(((crc >> 24) ^ UInt32(byte)) & 0xFF)
            crc = (crc << 8) ^ crcTable[idx]
        }
        return crc
    }
}
