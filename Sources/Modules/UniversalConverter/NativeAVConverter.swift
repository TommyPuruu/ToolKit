import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// AVFoundation/VideoToolbox conversion: hardware H.264/HEVC encode, AAC/ALAC/FLAC/PCM audio,
/// animated GIF/APNG from video, splitting and resolution presets.
struct NativeAVConverter: ConverterEngineProtocol {
    let id = "native.av"
    let displayName = "AVFoundation + VideoToolbox (nativo)"

    static let playableTypes = Set(AVURLAsset.audiovisualTypes().map(\.rawValue))

    static func canRead(_ format: FileFormat) -> Bool {
        format.extensions.contains { ext in
            guard let type = UTType(filenameExtension: ext) else { return false }
            return playableTypes.contains(type.identifier)
        }
    }

    private static let audioOutputs = ["m4a", "alac", "m4r", "wav", "aiff", "caf", "flac", "aac"]

    func outputs(for input: FileFormat) -> [String] {
        guard Self.canRead(input) else { return [] }
        if input.category == .video {
            return ["mp4", "mp4-hevc", "mov", "gif-anim", "apng-anim"] + Self.audioOutputs
        }
        if input.category == .audio { return Self.audioOutputs }
        return []
    }

    func convert(_ job: ConversionJob) async throws -> [URL] {
        switch job.output.id {
        case "mp4", "mp4-hevc", "mov":
            return try await exportVideo(job)
        case "gif-anim", "apng-anim":
            let url = job.outputURL()
            try await Self.animatedImage(from: job.input, to: url, png: job.output.id == "apng-anim", options: job.options)
            return [url]
        default:
            let url = job.outputURL()
            try await Self.transcodeAudio(job.input, to: url, format: job.output.id)
            return [url]
        }
    }

    // MARK: Video

    private func preset(for job: ConversionJob) -> String {
        let hevc = job.output.id == "mp4-hevc"
        switch job.options.resolution {
        case .original: return hevc ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetHighestQuality
        case .p2160: return hevc ? AVAssetExportPresetHEVC3840x2160 : AVAssetExportPreset3840x2160
        case .p1080: return hevc ? AVAssetExportPresetHEVC1920x1080 : AVAssetExportPreset1920x1080
        case .p720: return AVAssetExportPreset1280x720
        case .p480: return AVAssetExportPreset640x480
        }
    }

    private func exportVideo(_ job: ConversionJob) async throws -> [URL] {
        let asset = AVURLAsset(url: job.input)
        let duration = try await asset.load(.duration)
        let parts = max(1, job.options.splitParts)
        let fileType: AVFileType = job.output.id == "mov" ? .mov : .mp4
        var outputs: [URL] = []
        for part in 0..<parts {
            let url = parts == 1 ? job.outputURL() : job.outputURL(suffix: String(format: " – parte %02d", part + 1))
            guard let session = AVAssetExportSession(asset: asset, presetName: preset(for: job)) else {
                throw ConversionError.failed("Preset di esportazione non disponibile")
            }
            if parts > 1 {
                let length = CMTimeMultiplyByRatio(duration, multiplier: 1, divisor: Int32(parts))
                session.timeRange = CMTimeRange(start: CMTimeMultiply(length, multiplier: Int32(part)), duration: length)
            }
            session.shouldOptimizeForNetworkUse = true
            try await session.export(to: url, as: fileType)
            outputs.append(url)
        }
        return outputs
    }

    static func export(_ input: URL, to output: URL, fileType: AVFileType, preset: String) async throws {
        guard let session = AVAssetExportSession(asset: AVURLAsset(url: input), presetName: preset) else {
            throw ConversionError.failed("Esportazione non disponibile")
        }
        try await session.export(to: output, as: fileType)
    }

    // MARK: Animated images

    static func animatedImage(from input: URL, to output: URL, png: Bool, options: ConversionOptions) async throws {
        let asset = AVURLAsset(url: input)
        let duration = try await asset.load(.duration).seconds
        let fps = Double(max(1, min(options.animationFPS, 30)))
        let count = max(1, min(Int(duration * fps), 600))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let side = options.maxPixelSize ?? 480
        generator.maximumSize = CGSize(width: side, height: side)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 60)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 60)
        let times = (0..<count).map { CMTime(seconds: Double($0) / fps, preferredTimescale: 600) }

        let type = png ? UTType.png.identifier : UTType.gif.identifier
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, type as CFString, count, nil) else {
            throw ConversionError.failed("Immagine animata non scrivibile")
        }
        let loop: [CFString: Any] = png ? [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGLoopCount: 0]]
                                        : [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]]
        CGImageDestinationSetProperties(destination, loop as CFDictionary)
        let delay = 1 / fps
        let frameProperties: [CFString: Any] = png ? [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: delay]]
                                                   : [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]]
        for await result in generator.images(for: times) {
            if Task.isCancelled { throw CancellationError() }
            if let image = try? result.image {
                let frame = options.grayscale ? (try? NativeImageConverter.grayscale(image)) ?? image : image
                CGImageDestinationAddImage(destination, frame, frameProperties as CFDictionary)
            }
        }
        guard CGImageDestinationFinalize(destination) else { throw ConversionError.failed("Scrittura animazione non riuscita") }
    }

    // MARK: Audio

    private static func settings(for format: String, sampleRate: Double, channels: Int) -> [String: Any] {
        var settings: [String: Any] = [AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels]
        switch format {
        case "m4a", "m4r", "aac":
            settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
            settings[AVEncoderBitRateKey] = channels > 1 ? 256_000 : 128_000
        case "alac":
            settings[AVFormatIDKey] = kAudioFormatAppleLossless
            settings[AVEncoderBitDepthHintKey] = 24
        case "flac":
            settings[AVFormatIDKey] = kAudioFormatFLAC
            settings[AVEncoderBitDepthHintKey] = 24
        default:
            settings[AVFormatIDKey] = kAudioFormatLinearPCM
            settings[AVLinearPCMBitDepthKey] = 24
            settings[AVLinearPCMIsFloatKey] = false
            settings[AVLinearPCMIsBigEndianKey] = format == "aiff"
            settings[AVLinearPCMIsNonInterleaved] = false
        }
        return settings
    }

    /// Decodes the first audio track to float PCM and re-encodes it with AVAudioFile.
    static func transcodeAudio(_ input: URL, to output: URL, format: String) async throws {
        let asset = AVURLAsset(url: input)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw ConversionError.failed("Il file non contiene audio")
        }
        let descriptions = try await track.load(.formatDescriptions)
        let asbd = descriptions.first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
        let sampleRate = asbd?.mSampleRate ?? 44_100
        let channels = Int(min(max(asbd?.mChannelsPerFrame ?? 2, 1), 2))
        let pcmSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: true, AVLinearPCMIsBigEndianKey: false,
            AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels,
        ]
        guard let pcmFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                                            channels: AVAudioChannelCount(channels), interleaved: false) else {
            throw ConversionError.failed("Formato audio non supportato")
        }
        let reader = try AVAssetReader(asset: asset)
        if format == "m4r" {   // iPhone ringtones are limited to 40 seconds.
            reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: 40, preferredTimescale: 600))
        }
        let trackOutput = AVAssetReaderTrackOutput(track: track, outputSettings: pcmSettings)
        reader.add(trackOutput)

        // m4r is an m4a with another extension: write .m4a then rename.
        let writeURL = format == "m4r" ? output.deletingPathExtension().appendingPathExtension("m4a") : output
        let file = try AVAudioFile(forWriting: writeURL, settings: settings(for: format, sampleRate: sampleRate, channels: channels),
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        guard reader.startReading() else { throw ConversionError.failed(reader.error?.localizedDescription ?? "Lettura audio non riuscita") }
        while let sample = trackOutput.copyNextSampleBuffer() {
            if Task.isCancelled { reader.cancelReading(); throw CancellationError() }
            let frames = CMSampleBufferGetNumSamples(sample)
            guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: AVAudioFrameCount(frames)) else { continue }
            buffer.frameLength = AVAudioFrameCount(frames)
            let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList)
            guard status == noErr else { continue }
            try file.write(from: buffer)
        }
        file.close()
        guard reader.status == .completed else { throw ConversionError.failed(reader.error?.localizedDescription ?? "Decodifica interrotta") }
        if format == "m4r" { try FileManager.default.moveItem(at: writeURL, to: output) }
    }
}
