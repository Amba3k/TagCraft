import AVFoundation
import Foundation

public enum AudioTagError: LocalizedError {
    case unsupportedFormat(String)
    case invalidFileFormat(String)
    case corruptedFile(String)
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let ext): return "Format .\(ext) is not supported"
        case .invalidFileFormat(let msg): return msg
        case .corruptedFile(let msg): return msg
        case .writeFailed(let msg): return "Save failed: \(msg)"
        }
    }
}

public enum AtomicFileWriter {
    public static func write(_ data: Data, to destinationURL: URL) throws {
        let fm = FileManager.default
        let dir = destinationURL.deletingLastPathComponent()
        let tempName = ".\(destinationURL.lastPathComponent).tagcraft-\(UUID().uuidString.prefix(8)).tmp"
        let tempURL = dir.appendingPathComponent(tempName)

        do {
            try data.write(to: tempURL, options: .withoutOverwriting)
            _ = try fm.replaceItemAt(destinationURL, withItemAt: tempURL)
        } catch {
            try? fm.removeItem(at: tempURL)
            throw AudioTagError.writeFailed(error.localizedDescription)
        }
    }
}

public enum AudioTagEngine {
    public static func loadTrack(from url: URL) async throws -> AudioTrack {
        guard let format = AudioFormat.from(url: url) else {
            throw AudioTagError.unsupportedFormat(url.pathExtension)
        }

        var metadata: AudioMetadata
        var props = AudioProperties()

        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? NSNumber {
            props.fileSizeBytes = size.int64Value
        }

        switch format {
        case .mp3:
            metadata = try ID3Codec.read(from: url)
        case .flac:
            let (m, flacProps) = try FLACCodec.read(from: url)
            metadata = m
            if let flacProps { props = flacProps }
        case .m4a:
            metadata = try MP4Codec.read(from: url)
        case .wav:
            metadata = try RIFFCodec.readWAV(from: url)
        case .aiff:
            metadata = try RIFFCodec.readAIFF(from: url)
        case .ogg, .opus:
            metadata = try OggCodec.read(from: url)
        }

        // Enrich duration, sample rate, bitrate via AVURLAsset when available
        if props.duration <= 0 || props.bitrateKbps <= 0 {
            let avProps = await readAudioProperties(url: url, fileSize: props.fileSizeBytes)
            if props.duration <= 0 { props.duration = avProps.duration }
            if props.bitrateKbps <= 0 { props.bitrateKbps = avProps.bitrateKbps }
            if props.sampleRateHz <= 0 { props.sampleRateHz = avProps.sampleRateHz }
            if props.channels <= 0 { props.channels = avProps.channels }
        }

        return AudioTrack(url: url, format: format, properties: props, metadata: metadata)
    }

    public static func saveTrack(metadata: AudioMetadata, format: AudioFormat, to url: URL) throws {
        switch format {
        case .mp3:
            try ID3Codec.writeMP3(metadata: metadata, to: url)
        case .flac:
            try FLACCodec.write(metadata: metadata, to: url)
        case .m4a:
            try MP4Codec.write(metadata: metadata, to: url)
        case .wav:
            try RIFFCodec.writeWAV(metadata: metadata, to: url)
        case .aiff:
            try RIFFCodec.writeAIFF(metadata: metadata, to: url)
        case .ogg, .opus:
            try OggCodec.write(metadata: metadata, to: url)
        }
    }

    private static func readAudioProperties(url: URL, fileSize: Int64) async -> AudioProperties {
        var props = AudioProperties()
        props.fileSizeBytes = fileSize

        let asset = AVURLAsset(url: url)
        if let durationCM = try? await asset.load(.duration) {
            let secs = CMTimeGetSeconds(durationCM)
            if secs.isFinite && secs > 0 {
                props.duration = secs
            }
        }

        if let tracks = try? await asset.loadTracks(withMediaType: .audio),
           let audioTrack = tracks.first {
            if let rate = try? await audioTrack.load(.estimatedDataRate), rate > 0 {
                props.bitrateKbps = Int((rate / 1000.0).rounded())
            }
            if let descs = try? await audioTrack.load(.formatDescriptions),
               let firstDesc = descs.first {
                let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(firstDesc)?.pointee
                if let asbd {
                    props.sampleRateHz = Int(asbd.mSampleRate)
                    props.channels = Int(asbd.mChannelsPerFrame)
                }
            }
        }

        if props.bitrateKbps <= 0 && props.duration > 0 && fileSize > 0 {
            props.bitrateKbps = Int((Double(fileSize) * 8.0 / props.duration) / 1000.0)
        }

        return props
    }
}
