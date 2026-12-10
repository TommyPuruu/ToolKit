import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// ImageIO-based raster conversion (hardware-accelerated JPEG/HEIC/AVIF codecs on Apple silicon).
/// Readable and writable types are queried from the running system, so new macOS codecs appear automatically.
struct NativeImageConverter: ConverterEngineProtocol {
    let id = "native.image"
    let displayName = "ImageIO (nativo)"

    static let readableTypes = Set((CGImageSourceCopyTypeIdentifiers() as? [String]) ?? [])
    static let writableTypes = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])

    /// Catalog ids whose UTType ImageIO can write.
    static let writableFormatIDs: [String] = FormatCatalog.formats(in: .image).compactMap { format in
        guard !["livp", "livephoto", "motionphoto", "insp", "exe", "raw", "apng"].contains(format.id),
              let type = UTType(filenameExtension: format.preferredExtension) else { return nil }
        return writableTypes.contains(type.identifier) ? format.id : nil
    }

    static func canRead(_ format: FileFormat) -> Bool {
        if ["insp", "motionphoto", "raw"].contains(format.id) { return true }
        return format.extensions.contains { ext in
            guard let type = UTType(filenameExtension: ext) else { return false }
            return readableTypes.contains(type.identifier)
        }
    }

    func outputs(for input: FileFormat) -> [String] {
        guard input.category == .image || input.id == "svg-embed", Self.canRead(input), input.id != "livp", input.id != "exe" else { return [] }
        return Self.writableFormatIDs + ["apng", "pdf", "svg-embed"]
    }

    func convert(_ job: ConversionJob) async throws -> [URL] {
        let destination = job.outputURL()
        switch job.output.id {
        case "pdf":
            try Self.writePDF(from: [job.input], to: destination, options: job.options)
        case "svg-embed":
            try Self.writeEmbeddedSVG(job.input, to: destination, options: job.options)
        default:
            try Self.convertRaster(job.input, to: destination, format: job.output, options: job.options)
        }
        return [destination]
    }

    // MARK: Raster

    static func frames(of url: URL, options: ConversionOptions) throws -> [(CGImage, [CFString: Any])] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw ConversionError.failed("Immagine non leggibile: \(url.lastPathComponent)")
        }
        let count = max(1, CGImageSourceGetCount(source))
        var frames: [(CGImage, [CFString: Any])] = []
        for index in 0..<count {
            let properties = (CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]) ?? [:]
            let width = properties[kCGImagePropertyPixelWidth] as? Int ?? 0
            let height = properties[kCGImagePropertyPixelHeight] as? Int ?? 0
            let longest = max(width, height, 1)
            let target = min(options.maxPixelSize ?? longest, longest)
            // The thumbnail API applies EXIF orientation and decodes RAW at full size when asked to.
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: target,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard var image = CGImageSourceCreateThumbnailAtIndex(source, index, thumbOptions as CFDictionary)
                    ?? CGImageSourceCreateImageAtIndex(source, index, nil) else { continue }
            if options.grayscale { image = try grayscale(image) }
            frames.append((image, properties))
        }
        guard !frames.isEmpty else { throw ConversionError.failed("Nessun fotogramma decodificabile") }
        return frames
    }

    static func grayscale(_ image: CGImage) throws -> CGImage {
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            throw ConversionError.failed("Conversione in scala di grigi non riuscita")
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let gray = ctx.makeImage() else { throw ConversionError.failed("Conversione in scala di grigi non riuscita") }
        return gray
    }

    static func resized(_ image: CGImage, side: Int) -> CGImage? {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.interpolationQuality = .high
        let scale = Double(side) / Double(max(image.width, image.height))
        let w = Double(image.width) * scale, h = Double(image.height) * scale
        ctx?.draw(image, in: CGRect(x: (Double(side) - w) / 2, y: (Double(side) - h) / 2, width: w, height: h))
        return ctx?.makeImage()
    }

    static func convertRaster(_ input: URL, to output: URL, format: FileFormat, options: ConversionOptions) throws {
        let isAPNG = format.id == "apng"
        let typeID = isAPNG ? UTType.png.identifier : (UTType(filenameExtension: format.preferredExtension)?.identifier ?? "")
        guard writableTypes.contains(typeID) else { throw ConversionError.unsupported(format.name) }
        var frames = try frames(of: input, options: options)
        let multiFrame = ["gif", "tiff", "apng"].contains(format.id)
        if !multiFrame { frames = Array(frames.prefix(1)) }

        // Icon containers need square, standard sizes.
        if format.id == "icns" || format.id == "ico" || format.id == "cur" {
            let sizes = format.id == "icns" ? [16, 32, 64, 128, 256, 512, 1024] : [16, 32, 48, 256]
            let base = frames[0].0
            frames = sizes.compactMap { side in resized(base, side: side).map { ($0, [:]) } }
        }

        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, typeID as CFString, frames.count, nil) else {
            throw ConversionError.failed("Impossibile creare \(output.lastPathComponent)")
        }
        if multiFrame && frames.count > 1 {
            let loop: [CFString: Any] = format.id == "gif"
                ? [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]]
                : [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGLoopCount: 0]]
            CGImageDestinationSetProperties(destination, loop as CFDictionary)
        }
        for (image, sourceProperties) in frames {
            var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: options.quality]
            if multiFrame {
                let delay = frameDelay(sourceProperties)
                properties[kCGImagePropertyGIFDictionary] = [kCGImagePropertyGIFDelayTime: delay]
                properties[kCGImagePropertyPNGDictionary] = [kCGImagePropertyAPNGDelayTime: delay]
            }
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination) else { throw ConversionError.failed("Scrittura \(format.name) non riuscita") }
    }

    static func frameDelay(_ properties: [CFString: Any]) -> Double {
        if let gif = properties[kCGImagePropertyGIFDictionary] as? [CFString: Any] {
            return gif[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? gif[kCGImagePropertyGIFDelayTime] as? Double ?? 0.1
        }
        if let png = properties[kCGImagePropertyPNGDictionary] as? [CFString: Any] {
            return png[kCGImagePropertyAPNGUnclampedDelayTime] as? Double ?? png[kCGImagePropertyAPNGDelayTime] as? Double ?? 0.1
        }
        return 0.1
    }

    /// Writes images (one per page, at their pixel size in points) into a vector-container PDF.
    static func writePDF(from inputs: [URL], to output: URL, options: ConversionOptions) throws {
        guard let consumer = CGDataConsumer(url: output as CFURL), let ctx = CGContext(consumer: consumer, mediaBox: nil, nil) else {
            throw ConversionError.failed("PDF non scrivibile")
        }
        for input in inputs {
            for (image, _) in try frames(of: input, options: options) {
                var box = CGRect(x: 0, y: 0, width: image.width, height: image.height)
                ctx.beginPage(mediaBox: &box)
                ctx.draw(image, in: box)
                ctx.endPage()
            }
        }
        ctx.closePDF()
    }

    static func writeEmbeddedSVG(_ input: URL, to output: URL, options: ConversionOptions) throws {
        guard let (image, _) = try frames(of: input, options: options).first else { return }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="\(image.width)" height="\(image.height)" viewBox="0 0 \(image.width) \(image.height)">
        <image width="\(image.width)" height="\(image.height)" xlink:href="data:image/png;base64,\((data as Data).base64EncodedString())"/>
        </svg>
        """
        try svg.write(to: output, atomically: true, encoding: .utf8)
    }
}

// MARK: - Live Photo / Motion Photo

enum MotionPhoto {
    /// Cheap check of the XMP packet for Google/Samsung motion photo markers.
    static func containsVideo(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url), let head = try? handle.read(upToCount: 196_608) else { return false }
        try? handle.close()
        let text = String(decoding: head, as: UTF8.self)
        return text.contains("MotionPhoto") || text.contains("MicroVideo")
    }

    /// Byte range of the embedded MP4: first plausible `ftyp` box after the still image.
    static func videoRange(in data: Data) -> Range<Int>? {
        var search = 1024
        let ftyp: [UInt8] = Array("ftyp".utf8)
        while let index = data.range(of: ftyp, from: search) {
            let start = index - 4
            let size = Int(data.uint32BE(at: start))
            if start > 0, (8...64).contains(size) { return start..<data.count }
            search = index + 4
        }
        return nil
    }
}

struct LivePhotoConverter: ConverterEngineProtocol {
    let id = "native.livephoto"
    let displayName = "Live Photo (nativo)"

    func outputs(for input: FileFormat) -> [String] {
        switch input.id {
        case "livp": return ["mov", "mp4", "heic", "jpg", "png"]
        case "motionphoto": return ["mp4", "jpg", "heic", "png"]
        case "mov", "mp4": return ["livephoto", "motionphoto"]
        default: return []
        }
    }

    func convert(_ job: ConversionJob) async throws -> [URL] {
        switch job.inputFormat.id {
        case "livp": return try await fromLIVP(job)
        case "motionphoto": return try fromMotionPhoto(job)
        default:
            return job.output.id == "livephoto" ? try await Self.makeLivePhoto(job) : try await Self.makeMotionPhoto(job)
        }
    }

    private func fromLIVP(_ job: ConversionJob) async throws -> [URL] {
        let zip = try ZipReader(url: job.input)
        let isVideo = ["mov", "mp4"].contains(job.output.id)
        guard let entry = zip.entries.first(where: { entry in
            let ext = (entry.name as NSString).pathExtension.lowercased()
            return isVideo ? ext == "mov" : ["heic", "jpg", "jpeg"].contains(ext)
        }) else { throw ConversionError.failed("Il file LIVP non contiene \(isVideo ? "il video" : "la foto")") }
        let scratch = try FileSystemPaths.makeScratchDirectory("livp")
        defer { FileSystemPaths.cleanupScratch(scratch) }
        let extracted = scratch.appending(path: (entry.name as NSString).lastPathComponent)
        try zip.extract(entry).write(to: extracted)
        return try await rewrap(extracted, job: job)
    }

    private func fromMotionPhoto(_ job: ConversionJob) throws -> [URL] {
        let data = try Data(contentsOf: job.input)
        if job.output.id == "mp4" {
            guard let range = MotionPhoto.videoRange(in: data) else { throw ConversionError.failed("Nessun video incorporato trovato") }
            let url = job.outputURL()
            try data.subdata(in: range).write(to: url)
            return [url]
        }
        let url = job.outputURL()
        try NativeImageConverter.convertRaster(job.input, to: url, format: job.output, options: job.options)
        return [url]
    }

    private func rewrap(_ file: URL, job: ConversionJob) async throws -> [URL] {
        let destination = job.outputURL()
        let ext = file.pathExtension.lowercased()
        if ext == job.output.preferredExtension || (ext == "jpeg" && job.output.id == "jpg") {
            try FileManager.default.copyItem(at: file, to: destination)
        } else if job.output.category == .video {
            try await NativeAVConverter.export(file, to: destination, fileType: .mp4, preset: AVAssetExportPresetPassthrough)
        } else {
            try NativeImageConverter.convertRaster(file, to: destination, format: job.output, options: job.options)
        }
        return [destination]
    }

    /// Creates a HEIC + MOV pair sharing a content identifier, which Photos imports as one Live Photo.
    static func makeLivePhoto(_ job: ConversionJob) async throws -> [URL] {
        let asset = AVURLAsset(url: job.input)
        let duration = try await asset.load(.duration)
        let stillTime = CMTime(seconds: duration.seconds / 2, preferredTimescale: 600)
        let identifier = UUID().uuidString

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let (image, _) = try await generator.image(at: stillTime)

        let photoURL = job.outputURL(extension: "heic")
        guard let destination = CGImageDestinationCreateWithURL(photoURL as CFURL, UTType.heic.identifier as CFString, 1, nil) else {
            throw ConversionError.failed("HEIC non scrivibile")
        }
        let makerApple: [CFString: Any] = [kCGImagePropertyMakerAppleDictionary: ["17": identifier]]
        CGImageDestinationAddImage(destination, image, makerApple as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ConversionError.failed("HEIC non scrivibile") }

        let movieURL = job.destinationFolder.appending(path: photoURL.deletingPathExtension().lastPathComponent + ".mov")
        try await LivePhotoMovieWriter.write(asset: asset, to: movieURL, identifier: identifier, stillTime: stillTime)
        return [photoURL, movieURL]
    }

    /// Google Motion Photo v1: JPEG + XMP container directory + appended MP4.
    static func makeMotionPhoto(_ job: ConversionJob) async throws -> [URL] {
        let asset = AVURLAsset(url: job.input)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let (image, _) = try await generator.image(at: .zero)
        let scratch = try FileSystemPaths.makeScratchDirectory("motion")
        defer { FileSystemPaths.cleanupScratch(scratch) }
        let mp4 = scratch.appending(path: "video.mp4")
        try await NativeAVConverter.export(job.input, to: mp4, fileType: .mp4, preset: AVAssetExportPresetPassthrough)
        let video = try Data(contentsOf: mp4)

        let jpegData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(jpegData, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw ConversionError.failed("JPEG non scrivibile")
        }
        let xmp = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
        <rdf:Description rdf:about="" xmlns:GCamera="http://ns.google.com/photos/1.0/camera/" xmlns:Container="http://ns.google.com/photos/1.0/container/" xmlns:Item="http://ns.google.com/photos/1.0/container/item/" \
        GCamera:MotionPhoto="1" GCamera:MotionPhotoVersion="1" GCamera:MotionPhotoPresentationTimestampUs="0" GCamera:MicroVideo="1" GCamera:MicroVideoVersion="1" GCamera:MicroVideoOffset="\(video.count)">\
        <Container:Directory><rdf:Seq><rdf:li rdf:parseType="Resource"><Container:Item Item:Mime="image/jpeg" Item:Semantic="Primary"/></rdf:li>\
        <rdf:li rdf:parseType="Resource"><Container:Item Item:Mime="video/mp4" Item:Semantic="MotionPhoto" Item:Length="\(video.count)"/></rdf:li></rdf:Seq></Container:Directory>\
        </rdf:Description></rdf:RDF></x:xmpmeta>
        """
        if let metadata = CGImageMetadataCreateFromXMPData(Data(xmp.utf8) as CFData) {
            CGImageDestinationAddImageAndMetadata(destination, image, metadata, [kCGImageDestinationLossyCompressionQuality: job.options.quality] as CFDictionary)
        } else {
            CGImageDestinationAddImage(destination, image, nil)
        }
        guard CGImageDestinationFinalize(destination) else { throw ConversionError.failed("JPEG non scrivibile") }
        var output = jpegData as Data
        output.append(video)
        let url = job.outputURL(suffix: ".MP", extension: "jpg")
        try output.write(to: url)
        return [url]
    }
}

/// Passthrough remux that adds the QuickTime metadata Photos needs to pair a Live Photo.
enum LivePhotoMovieWriter {
    private final class Pump: @unchecked Sendable {
        let output: AVAssetReaderTrackOutput
        let input: AVAssetWriterInput
        init(output: AVAssetReaderTrackOutput, input: AVAssetWriterInput) { self.output = output; self.input = input }

        func run() async {
            let queue = DispatchQueue(label: "toolkit.livephoto.pump")
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                input.requestMediaDataWhenReady(on: queue) {
                    while self.input.isReadyForMoreMediaData {
                        if let sample = self.output.copyNextSampleBuffer() {
                            self.input.append(sample)
                        } else {
                            self.input.markAsFinished()
                            continuation.resume()
                            return
                        }
                    }
                }
            }
        }
    }

    static func write(asset: AVURLAsset, to url: URL, identifier: String, stillTime: CMTime) async throws {
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let idItem = AVMutableMetadataItem()
        idItem.keySpace = .quickTimeMetadata
        idItem.key = "com.apple.quicktime.content.identifier" as NSString
        idItem.value = identifier as NSString
        idItem.dataType = kCMMetadataBaseDataType_UTF8 as String
        writer.metadata = [idItem]

        var pumps: [Pump] = []
        for track in try await asset.load(.tracks) where track.mediaType == .video || track.mediaType == .audio {
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            guard reader.canAdd(output) else { continue }
            reader.add(output)
            let hint = try await track.load(.formatDescriptions).first
            let input = AVAssetWriterInput(mediaType: track.mediaType, outputSettings: nil, sourceFormatHint: hint)
            input.expectsMediaDataInRealTime = false
            if track.mediaType == .video { input.transform = try await track.load(.preferredTransform) }
            guard writer.canAdd(input) else { continue }
            writer.add(input)
            pumps.append(Pump(output: output, input: input))
        }

        let spec: [String: Any] = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: "mdta/com.apple.quicktime.still-image-time",
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: "com.apple.metadata.datatype.int8",
        ]
        var description: CMFormatDescription?
        CMMetadataFormatDescriptionCreateWithMetadataSpecifications(allocator: kCFAllocatorDefault, metadataType: kCMMetadataFormatType_Boxed,
                                                                    metadataSpecifications: [spec] as CFArray, formatDescriptionOut: &description)
        let metadataInput = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: description)
        let adaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: metadataInput)
        writer.add(metadataInput)

        guard reader.startReading(), writer.startWriting() else {
            throw ConversionError.failed(writer.error?.localizedDescription ?? reader.error?.localizedDescription ?? "Scrittura MOV non riuscita")
        }
        writer.startSession(atSourceTime: .zero)

        let still = AVMutableMetadataItem()
        still.key = "com.apple.quicktime.still-image-time" as NSString
        still.keySpace = AVMetadataKeySpace(rawValue: "mdta")
        still.value = 0 as NSNumber
        still.dataType = "com.apple.metadata.datatype.int8"
        adaptor.append(AVTimedMetadataGroup(items: [still], timeRange: CMTimeRange(start: stillTime, duration: CMTime(value: 1, timescale: 100))))
        metadataInput.markAsFinished()

        await withTaskGroup(of: Void.self) { group in
            for pump in pumps { group.addTask { await pump.run() } }
        }
        await writer.finishWriting()
        if writer.status != .completed {
            throw ConversionError.failed(writer.error?.localizedDescription ?? "Scrittura MOV non riuscita")
        }
    }
}
