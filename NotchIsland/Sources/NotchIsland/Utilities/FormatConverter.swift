import AVFoundation
import AppKit
import CoreMedia
import ImageIO
import PDFKit
import UniformTypeIdentifiers

// MARK: - Destinazioni di conversione

enum ImageFormat: String, CaseIterable, Sendable {
    case png
    case jpeg
    case heic
    case tiff
    case webp

    var type: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .heic: .heic
        case .tiff: .tiff
        case .webp: .webP
        }
    }

    var fileExtension: String { rawValue == "jpeg" ? "jpg" : rawValue }
    var title: String { rawValue == "jpeg" ? "JPG" : rawValue.uppercased() }

    /// Solo i formati che ImageIO sa effettivamente scrivere su questo sistema (WebP dipende dalla versione).
    static let writable: [ImageFormat] = {
        let identifiers = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])
        return allCases.filter { identifiers.contains($0.type.identifier) }
    }()
}

enum AudioFormat: String, CaseIterable, Sendable {
    case m4a
    case wav
    case aiff

    var title: String { rawValue.uppercased() }
}

enum VideoTarget: String, CaseIterable, Sendable {
    case mp4
    case mov
    case compressed720
    case hevc1080

    var title: String {
        switch self {
        case .mp4: "MP4"
        case .mov: "MOV"
        case .compressed720: "Comprimi (720p)"
        case .hevc1080: "Comprimi (HEVC 1080p)"
        }
    }

    var preset: String {
        switch self {
        case .mp4, .mov: AVAssetExportPresetHighestQuality
        case .compressed720: AVAssetExportPreset1280x720
        case .hevc1080: AVAssetExportPresetHEVC1920x1080
        }
    }

    var fileType: AVFileType { self == .mov ? .mov : .mp4 }
    var fileExtension: String { self == .mov ? "mov" : "mp4" }
}

enum ConversionTarget: Hashable, Sendable, Identifiable {
    case image(ImageFormat)
    case imageToPDF
    case pdfToImages
    case video(VideoTarget)
    case extractAudio(AudioFormat)
    case audio(AudioFormat)

    var id: String { title }

    var title: String {
        switch self {
        case .image(let format): format.title
        case .imageToPDF: "PDF"
        case .pdfToImages: "Pagine come PNG"
        case .video(let target): target.title
        case .extractAudio(let format): "Estrai audio (\(format.title))"
        case .audio(let format): format.title
        }
    }
}

enum ConversionError: LocalizedError {
    case unreadable
    case unsupported
    case noAudioTrack
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .unreadable: "Impossibile leggere il file."
        case .unsupported: "Conversione non supportata per questo file."
        case .noAudioTrack: "Il file non contiene una traccia audio."
        case .exportFailed(let reason): "Esportazione non riuscita: \(reason)"
        }
    }
}

// MARK: - Convertitore

/// Conversioni locali con soli framework Apple: ImageIO, PDFKit, AVFoundation.
/// Tutto il lavoro gira fuori dal main thread (funzioni `nonisolated`).
enum FormatConverter {
    static func contentType(of url: URL) -> UTType? {
        (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: url.pathExtension)
    }

    static func targets(for url: URL) -> [ConversionTarget] {
        guard let type = contentType(of: url) else { return [] }
        let ext = url.pathExtension.lowercased()

        if type.conforms(to: .pdf) {
            return [.pdfToImages]
        }
        if type.conforms(to: .image) {
            let images = ImageFormat.writable
                .filter { $0.fileExtension != ext && !(ext == "jpeg" && $0 == .jpeg) }
                .map(ConversionTarget.image)
            return images + [.imageToPDF]
        }
        if type.conforms(to: .movie) {
            let video = VideoTarget.allCases
                .filter { $0.fileExtension != ext || $0 == .compressed720 || $0 == .hevc1080 }
                .map(ConversionTarget.video)
            return video + AudioFormat.allCases.map(ConversionTarget.extractAudio)
        }
        if type.conforms(to: .audio) {
            return AudioFormat.allCases
                .filter { $0.rawValue != ext && !(ext == "aif" && $0 == .aiff) }
                .map(ConversionTarget.audio)
        }
        return []
    }

    static func isPDF(_ url: URL) -> Bool { contentType(of: url)?.conforms(to: .pdf) == true }

    static func isPlayable(_ url: URL) -> Bool {
        guard let type = contentType(of: url) else { return false }
        return type.conforms(to: .audio) || type.conforms(to: .movie)
    }

    /// Esegue la conversione e restituisce i file (o la cartella) creati.
    nonisolated static func convert(
        _ source: URL,
        to target: ConversionTarget,
        destination: URL?,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let folder = outputFolder(for: source, preferred: destination)
        let name = source.deletingPathExtension().lastPathComponent
        switch target {
        case .image(let format):
            let output = uniqueURL(in: folder, name: name, ext: format.fileExtension)
            try convertImage(source, to: format, output: output)
            return output
        case .imageToPDF:
            let output = uniqueURL(in: folder, name: name, ext: "pdf")
            try imageToPDF(source, output: output)
            return output
        case .pdfToImages:
            let output = uniqueURL(in: folder, name: "\(name) – pagine", ext: nil)
            try pdfToImages(source, folder: output, progress: progress)
            return output
        case .video(let video):
            let output = uniqueURL(in: folder, name: name, ext: video.fileExtension)
            try await export(source, preset: video.preset, fileType: video.fileType, output: output, progress: progress)
            return output
        case .extractAudio(let format), .audio(let format):
            let output = uniqueURL(in: folder, name: name, ext: format.rawValue)
            if format == .m4a {
                try await export(source, preset: AVAssetExportPresetAppleM4A, fileType: .m4a, output: output, progress: progress)
            } else {
                try await transcodePCM(source, format: format, output: output, progress: progress)
            }
            return output
        }
    }

    /// Unisce più PDF nell'ordine dato.
    nonisolated static func mergePDFs(_ sources: [URL], destination: URL?) async throws -> URL {
        guard let first = sources.first else { throw ConversionError.unsupported }
        let merged = PDFDocument()
        for source in sources {
            guard let document = PDFDocument(url: source) else { throw ConversionError.unreadable }
            for index in 0..<document.pageCount {
                if let page = document.page(at: index)?.copy() as? PDFPage {
                    merged.insert(page, at: merged.pageCount)
                }
            }
        }
        let output = uniqueURL(in: outputFolder(for: first, preferred: destination), name: "PDF unito", ext: "pdf")
        guard merged.write(to: output) else { throw ConversionError.exportFailed("scrittura PDF") }
        return output
    }

    // MARK: Immagini

    nonisolated private static func convertImage(_ source: URL, to format: ImageFormat, output: URL) throws {
        guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil), CGImageSourceGetCount(imageSource) > 0 else {
            throw ConversionError.unreadable
        }
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, format.type.identifier as CFString, 1, nil) else {
            throw ConversionError.unsupported
        }
        var options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.9]
        if format == .jpeg {
            // JPEG non ha canale alfa: la trasparenza diventa bianca invece che nera.
            options[kCGImageDestinationBackgroundColor] = CGColor(gray: 1, alpha: 1)
        }
        CGImageDestinationAddImageFromSource(destination, imageSource, 0, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ConversionError.exportFailed(format.title) }
    }

    nonisolated private static func imageToPDF(_ source: URL, output: URL) throws {
        guard let image = NSImage(contentsOf: source), let page = PDFPage(image: image) else {
            throw ConversionError.unreadable
        }
        let document = PDFDocument()
        document.insert(page, at: 0)
        guard document.write(to: output) else { throw ConversionError.exportFailed("PDF") }
    }

    nonisolated private static func pdfToImages(_ source: URL, folder: URL, progress: @Sendable (Double) -> Void) throws {
        guard let document = PDFDocument(url: source), document.pageCount > 0 else { throw ConversionError.unreadable }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let scale: CGFloat = 2
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let bounds = page.bounds(for: .mediaBox)
            let width = Int(bounds.width * scale)
            let height = Int(bounds.height * scale)
            guard width > 0, height > 0,
                  let context = CGContext(
                    data: nil,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                  )
            else { continue }
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -bounds.minX, y: -bounds.minY)
            page.draw(with: .mediaBox, to: context)
            guard let image = context.makeImage() else { continue }
            let url = folder.appendingPathComponent(String(format: "Pagina %03d.png", index + 1))
            guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                continue
            }
            CGImageDestinationAddImage(destination, image, nil)
            CGImageDestinationFinalize(destination)
            progress(Double(index + 1) / Double(document.pageCount))
        }
    }

    // MARK: Audio / video

    nonisolated private static func export(
        _ source: URL,
        preset: String,
        fileType: AVFileType,
        output: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let asset = AVURLAsset(url: source)
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw ConversionError.unsupported
        }
        let states = session.states(updateInterval: 0.3)
        let monitor = Task {
            for await state in states {
                if case .exporting(let exportProgress) = state {
                    progress(exportProgress.fractionCompleted)
                }
            }
        }
        defer { monitor.cancel() }
        do {
            try await session.export(to: output, as: fileType)
        } catch {
            throw ConversionError.exportFailed(error.localizedDescription)
        }
    }

    /// WAV / AIFF: decodifica in PCM lineare a 16 bit con AVAssetReader e riscrittura con AVAssetWriter.
    nonisolated private static func transcodePCM(
        _ source: URL,
        format: AudioFormat,
        output: URL,
        progress: @Sendable (Double) -> Void
    ) async throws {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw ConversionError.noAudioTrack
        }
        let duration = try await asset.load(.duration).seconds
        let descriptions = try await track.load(.formatDescriptions)
        let basic = descriptions.first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
        let sampleRate = basic.map { $0.mSampleRate > 0 ? $0.mSampleRate : 44_100 } ?? 44_100
        let channels = min(max(Int(basic?.mChannelsPerFrame ?? 2), 1), 2)

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: format == .aiff,
            AVLinearPCMIsNonInterleaved: false
        ]

        let reader = try AVAssetReader(asset: asset)
        let readerOutput = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        readerOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(readerOutput) else { throw ConversionError.unsupported }
        reader.add(readerOutput)

        let writer = try AVAssetWriter(outputURL: output, fileType: format == .wav ? .wav : .aiff)
        let writerInput = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        writerInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(writerInput) else { throw ConversionError.unsupported }
        writer.add(writerInput)

        guard reader.startReading(), writer.startWriting() else {
            throw ConversionError.exportFailed(writer.error?.localizedDescription ?? reader.error?.localizedDescription ?? "avvio")
        }
        writer.startSession(atSourceTime: .zero)

        while let buffer = readerOutput.copyNextSampleBuffer() {
            while !writerInput.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            guard writerInput.append(buffer) else {
                reader.cancelReading()
                throw ConversionError.exportFailed(writer.error?.localizedDescription ?? "scrittura")
            }
            if duration > 0 {
                progress(min(CMSampleBufferGetPresentationTimeStamp(buffer).seconds / duration, 1))
            }
        }
        writerInput.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed {
            throw ConversionError.exportFailed(writer.error?.localizedDescription ?? "finalizzazione")
        }
    }

    // MARK: Percorsi

    nonisolated static func outputFolder(for source: URL, preferred: URL?) -> URL {
        if let preferred, FileManager.default.isWritableFile(atPath: preferred.path) {
            return preferred
        }
        let sibling = source.deletingLastPathComponent()
        if FileManager.default.isWritableFile(atPath: sibling.path) {
            return sibling
        }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? sibling
    }

    nonisolated static func uniqueURL(in folder: URL, name: String, ext: String?) -> URL {
        func candidate(_ suffix: String) -> URL {
            let file = folder.appendingPathComponent(name + suffix)
            return ext.map { file.appendingPathExtension($0) } ?? file
        }
        var url = candidate("")
        var counter = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = candidate(" \(counter)")
            counter += 1
        }
        return url
    }
}
