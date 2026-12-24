import Foundation
import Photos
import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// Hands a non-Sendable value to a PhotoKit / AVFoundation callback that requires one.
final class Unchecked<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}

/// The only service (besides the basket delete) that writes to the library.
/// PhotoKit can't change an asset's resources: we create a new asset, verify it,
/// and only then delete the original, inside the basket's batched delete.
enum Transformer {
    enum Failure: LocalizedError {
        case noResource, noGain, verify, offline, export(String), incomplete([String])
        var errorDescription: String? {
            switch self {
            case .noResource: "resource not found"
            case .noGain: "no savings"
            case .verify: "new item failed verification"
            case .offline: "only in iCloud, needs an internet connection"
            case .export(let m): "export: \(m)"
            case .incomplete(let lost): "kept as is, the new version would lose \(lost.joined(separator: ", "))"
            }
        }
    }

    static func name(_ a: PHAsset) -> String {
        PHAssetResource.assetResources(for: a).first?.originalFilename ?? a.localIdentifier
    }

    /// Still kept when converting a Live Photo: the rendered edit if any, otherwise the original.
    static func stillResource(_ res: [PHAssetResource]) -> PHAssetResource? {
        res.first { $0.type == .fullSizePhoto } ?? res.first { $0.type == .photo }
    }

    /// A replacement file ready to be added to the library, already verified.
    struct Prepared {
        let original: PHAsset
        let file: URL
        let type: PHAssetResourceType
        let name: String
        let bytes: Int64
        let albums: [PHAssetCollection]
        var caption: String? = nil
        var rating = 0
    }

    /// Creates the replacement (date, location, favorite, hidden, albums, caption, rating, file metadata), verifies it, returns its id and size.
    static func replace(_ asset: PHAsset, _ action: Action, requireGain: Bool = true) async throws -> (id: String, size: Int64) {
        let p = try await prepare(asset, action, requireGain: requireGain)
        do {
            guard let created = try await create([p])[asset.localIdentifier] else { throw Failure.verify }
            return created
        } catch {
            try? FileManager.default.removeItem(at: p.file)
            throw error
        }
    }

    /// Renders and verifies the replacement file (size, savings, duration) without touching the library.
    static func prepare(_ asset: PHAsset, _ action: Action, requireGain: Bool = true) async throws -> Prepared {
        // A RAW + JPEG pair is one asset: the new file would only hold the JPEG.
        guard !PHAssetResource.assetResources(for: asset).contains(where: { $0.type == .alternatePhoto }) else {
            throw Failure.incomplete(["RAW"])
        }
        let (file, type) = try await render(asset, action)
        var verified = false
        defer { if !verified { try? FileManager.default.removeItem(at: file) } }
        let fileBytes = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        let resources = PHAssetResource.assetResources(for: asset)
        let original = resources.reduce(0) { $0 + $1.bytes }
        guard fileBytes > 0 else { throw Failure.verify }
        if requireGain, case .compress = action, fileBytes > original * 9 / 10 { throw Failure.noGain }
        if type == .video {
            // Same duration, except slow-mo brought back to normal speed (shorter by design).
            let d = try await AVURLAsset(url: file).load(.duration).seconds
            var normalSpeed = false
            if case .compress(let c) = action { normalSpeed = c.normalSpeed && asset.mediaSubtypes.contains(.videoHighFrameRate) }
            guard d > 0, normalSpeed || abs(d - asset.duration) < 1 else { throw Failure.verify }
        }
        let base = resources.first { $0.type == .photo || $0.type == .video }?.originalFilename ?? "IMG"
        let name = (base.split(separator: ".").first.map(String.init) ?? "IMG") + "." + file.pathExtension
        var albums: [PHAssetCollection] = []
        PHAssetCollection.fetchAssetCollectionsContaining(asset, with: .album, options: nil)
            .enumerateObjects { album, _, _ in if album.canPerform(.addContent) { albums.append(album) } }
        var p = Prepared(original: asset, file: file, type: type, name: name, bytes: fileBytes, albums: albums)
        if #available(iOS 27, *) {
            p.caption = asset.extendedMetadata.caption
            p.rating = asset.rating.rawValue
        }
        if let date = asset.creationDate {
            try? FileManager.default.setAttributes([.creationDate: date, .modificationDate: date],
                                                   ofItemAtPath: file.path(percentEncoded: false))
        }
        verified = true
        return p
    }

    /// Adds a batch of replacements in one library transaction: original id → new id and size.
    /// The transaction is atomic: either every item of the batch exists afterwards, or none does.
    static func create(_ batch: [Prepared]) async throws -> [String: (id: String, size: Int64)] {
        let created = Unchecked<[String: String]>([:])
        try await PHPhotoLibrary.shared().performChanges {
            var byAlbum: [String: (album: PHAssetCollection, items: [PHObjectPlaceholder])] = [:]
            for p in batch {
                let req = PHAssetCreationRequest.forAsset()
                let o = PHAssetResourceCreationOptions()
                o.originalFilename = p.name
                o.shouldMoveFile = true
                req.addResource(with: p.type, fileURL: p.file, options: o)
                req.creationDate = p.original.creationDate
                req.location = p.original.location
                req.isFavorite = p.original.isFavorite
                req.isHidden = p.original.isHidden
                if #available(iOS 27, *) {
                    if let caption = p.caption, !caption.isEmpty { req.caption = caption }
                    if let rating = PHAsset.Rating(rawValue: p.rating), rating != .unset { req.rating = rating }
                }
                guard let ph = req.placeholderForCreatedAsset else { continue }
                created.value[p.original.localIdentifier] = ph.localIdentifier
                for album in p.albums { byAlbum[album.localIdentifier, default: (album, [])].items.append(ph) }
            }
            // One change request per album, however many items of the batch join it.
            for (_, entry) in byAlbum { PHAssetCollectionChangeRequest(for: entry.album)?.addAssets(entry.items as NSArray) }
        }
        // Files were verified before creation. Past this point never throw: the new items exist,
        // and a retry would duplicate them. A size can read 0 right after creation, so fall back to the file.
        var assets: [String: PHAsset] = [:]
        PHAsset.fetchAssets(withLocalIdentifiers: Array(created.value.values), options: nil)
            .enumerateObjects { a, _, _ in assets[a.localIdentifier] = a }
        var out: [String: (id: String, size: Int64)] = [:]
        for p in batch {
            guard let id = created.value[p.original.localIdentifier] else { continue }
            let size = assets[id].map { PHAssetResource.assetResources(for: $0).reduce(0) { $0 + $1.bytes } } ?? 0
            out[p.original.localIdentifier] = (id, size > 0 ? size : p.bytes)
        }
        return out
    }

    /// Writes the replacement file to tmp.
    static func render(_ asset: PHAsset, _ action: Action) async throws -> (URL, PHAssetResourceType) {
        switch action {
        case .delete:
            throw Failure.noResource
        case .still:
            guard let r = stillResource(PHAssetResource.assetResources(for: asset)) else { throw Failure.noResource }
            return (try await download(r), .photo)
        case .compress(let c) where asset.mediaType == .video:
            return (try await compressVideo(asset, c), .video)
        case .compress(let c):
            guard let r = stillResource(PHAssetResource.assetResources(for: asset)) else { throw Failure.noResource }
            let src = try await download(r)
            defer { try? FileManager.default.removeItem(at: src) }
            return (try heic(src, maxSide: c.photoMaxSide, date: asset.creationDate), .photo)
        }
    }

    static func download(_ r: PHAssetResource) async throws -> URL {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString + "-" + r.originalFilename)
        try await write(r, to: url)
        return url
    }

    /// Copies a resource to a file: from the device when it is there, from iCloud otherwise.
    /// Nothing is left behind on failure.
    static func write(_ r: PHAssetResource, to url: URL, progress: ((Double) -> Void)? = nil) async throws {
        do {
            let o = PHAssetResourceRequestOptions()
            o.isNetworkAccessAllowed = false
            return try await PHAssetResourceManager.default().writeData(for: r, toFile: url, options: o)
        } catch {
            try? FileManager.default.removeItem(at: url)
            try Task.checkCancellation()
            guard Connection.isOnline else { throw Cloud.needsNetwork(error) ? Failure.offline : error }
        }
        do { try await fetch(r, to: url, progress: progress) } catch {
            try? FileManager.default.removeItem(at: url)
            throw Cloud.needsNetwork(error) ? Failure.offline : error
        }
    }

    private static func fetch(_ r: PHAssetResource, to url: URL, progress: ((Double) -> Void)?) async throws {
        try Data().write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        let failed = Unchecked<Error?>(nil)
        try await Cloud.request(stall: stall) { moved, finish in
            let o = PHAssetResourceRequestOptions()
            o.isNetworkAccessAllowed = true
            o.progressHandler = { moved($0); progress?($0) }
            let id = PHAssetResourceManager.default().requestData(for: r, options: o) { chunk in
                moved(0)
                guard failed.value == nil else { return }
                do { try handle.write(contentsOf: chunk) } catch { failed.value = error }
            } completionHandler: { error in
                finish((error ?? failed.value).map { .failure($0) } ?? .success(()))
            }
            return { PHAssetResourceManager.default().cancelDataRequest(id) }
        }
    }

    /// How long an iCloud download may stay silent before it counts as offline.
    static let stall: TimeInterval = 45

    // MARK: Photos → HEIC (JPEG, PNG, ProRAW/DNG)

    static var gainMaps: [CFString] {
        if #available(iOS 18, *) { [kCGImageAuxiliaryDataTypeHDRGainMap, kCGImageAuxiliaryDataTypeISOGainMap] }
        else { [kCGImageAuxiliaryDataTypeHDRGainMap] }
    }

    /// Depth and Portrait mattes: kept so Portrait photos stay editable. Gain maps are handled by the encoder.
    static let auxiliaryData = [kCGImageAuxiliaryDataTypeDepth, kCGImageAuxiliaryDataTypeDisparity,
                                kCGImageAuxiliaryDataTypePortraitEffectsMatte,
                                kCGImageAuxiliaryDataTypeSemanticSegmentationSkinMatte,
                                kCGImageAuxiliaryDataTypeSemanticSegmentationHairMatte,
                                kCGImageAuxiliaryDataTypeSemanticSegmentationTeethMatte,
                                kCGImageAuxiliaryDataTypeSemanticSegmentationGlassesMatte,
                                kCGImageAuxiliaryDataTypeSemanticSegmentationSkyMatte]

    static func heic(_ src: URL, maxSide: Int?, date: Date? = nil) throws -> URL {
        guard let source = CGImageSourceCreateWithURL(src as CFURL, nil) else { throw Failure.noResource }
        let dst = URL.temporaryDirectory.appending(path: UUID().uuidString + ".heic")
        guard let dest = CGImageDestinationCreateWithURL(dst as CFURL, UTType.heic.identifier as CFString, 1, nil) else {
            throw Failure.export("HEIC unavailable")
        }
        let exif = correctedDate(source, date)
        let isRAW = (CGImageSourceGetType(source) as String?).flatMap { UTType($0) }?.conforms(to: .rawImage) == true
        let raw = isRAW ? CIRAWFilter(imageURL: src) : nil
        if let raw {
            var props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
            if let maxSide, let size = raw.outputImage?.extent.size {
                raw.scaleFactor = Float(min(1, CGFloat(maxSide) / max(size.width, size.height)))
            }
            guard let image = raw.outputImage.flatMap({ CIContext().createCGImage($0, from: $0.extent) }) else {
                throw Failure.noResource
            }
            if let exif {
                props[kCGImagePropertyExifDictionary] = (props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:])
                    .merging(exif) { $1 }
            }
            props[kCGImagePropertyOrientation] = 1      // RAW render is already upright
            props[kCGImageDestinationLossyCompressionQuality] = 0.8
            CGImageDestinationAddImage(dest, image, props as CFDictionary)   // EXIF, GPS, TIFF carried over
        } else {
            // Re-encoding from the source keeps every metadata block (EXIF, GPS, TIFF, IPTC, XMP, Apple maker notes)
            // and the HDR gain maps, scaled with the image. Pixels stay in sensor orientation so depth and mattes line up.
            var options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.8,
                                            kCGImageDestinationPreserveGainMap: true]
            if let maxSide { options[kCGImageDestinationImageMaxPixelSize] = maxSide }
            if let exif { options[kCGImagePropertyExifDictionary] = exif }
            CGImageDestinationAddImageFromSource(dest, source, 0, options as CFDictionary)
            for type in auxiliaryData {
                if let info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, type) {
                    CGImageDestinationAddAuxiliaryDataInfo(dest, type, info)
                }
            }
        }
        guard CGImageDestinationFinalize(dest) else {
            try? FileManager.default.removeItem(at: dst)
            throw Failure.export("HEIC write failed")
        }

        // Nothing may go missing silently: the original is only replaced when the new file holds every part of it.
        // A RAW is rendered, so only its metadata is checked.
        let written = CGImageSourceCreateWithURL(dst as CFURL, nil).map { parts($0, auxiliary: raw == nil) } ?? []
        let lost = parts(source, auxiliary: raw == nil).subtracting(written)
        guard lost.isEmpty else {
            try? FileManager.default.removeItem(at: dst)
            throw Failure.incomplete(lost.sorted())
        }
        return dst
    }

    /// Photos also orders the library by the date inside the file, whatever creation date it is given.
    /// A file without one (screenshots, images from apps), or whose date was corrected in Photos, gets the library's.
    static func correctedDate(_ source: CGImageSource, _ date: Date?) -> [CFString: Any]? {
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        guard let date else { return nil }
        if let text = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            // Without an offset the time zone is unknown, so only a gap no time zone explains counts.
            let offset = exif[kCGImagePropertyExifOffsetTimeOriginal] as? String
            let f = formatter(offset == nil ? "yyyy:MM:dd HH:mm:ss" : "yyyy:MM:dd HH:mm:ssxxx")
            guard let written = f.date(from: text + (offset ?? "")),
                  abs(written.timeIntervalSince(date)) > (offset == nil ? 26 * 3600 : 2) else { return nil }
        }
        return [kCGImagePropertyExifDateTimeOriginal: stamp(date, "yyyy:MM:dd HH:mm:ss"),
                kCGImagePropertyExifDateTimeDigitized: stamp(date, "yyyy:MM:dd HH:mm:ss"),
                kCGImagePropertyExifOffsetTimeOriginal: stamp(date, "xxx"),
                kCGImagePropertyExifOffsetTimeDigitized: stamp(date, "xxx")]
    }

    private static func stamp(_ date: Date, _ format: String) -> String {
        formatter(format).string(from: date)
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }

    /// Readable names of the metadata blocks and auxiliary images a photo file holds.
    static func parts(_ source: CGImageSource, auxiliary: Bool) -> Set<String> {
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let blocks: [(CFString, String)] = [(kCGImagePropertyExifDictionary, "EXIF"), (kCGImagePropertyGPSDictionary, "GPS"),
                                            (kCGImagePropertyIPTCDictionary, "IPTC"), (kCGImagePropertyMakerAppleDictionary, "Apple metadata")]
        var found = Set(blocks.filter { props[$0.0] != nil }.map(\.1))
        guard auxiliary else { return found }
        for type in gainMaps + auxiliaryData where CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, type) != nil {
            found.insert((type as String).replacingOccurrences(of: "kCGImageAuxiliaryDataType", with: "")
                .replacingOccurrences(of: "SemanticSegmentation", with: "")
                .replacingOccurrences(of: "GainMap", with: " gain map").replacingOccurrences(of: "Matte", with: " matte"))
        }
        return found
    }

    // MARK: Videos → HEVC

    /// Progress of the long steps (iCloud download, encoding) while a cleanup runs: step name and fraction.
    static var onStep: ((_ step: String, _ fraction: Double) -> Void)?

    /// The full-quality video: from the device when it is there, from iCloud otherwise.
    static func avAsset(_ a: PHAsset, original: Bool, progress: ((Double) -> Void)? = nil) async throws -> AVAsset {
        do {
            let local = try await request(a, original: original, network: false)
            if await isComplete(local, a, original: original) { return local }
        } catch {
            try Task.checkCancellation()
            guard Connection.isOnline || Cloud.needsNetwork(error) else { throw error }
        }
        try Task.checkCancellation()
        guard Connection.isOnline else { throw Failure.offline }
        do { return try await request(a, original: original, network: true, progress: progress) }
        catch { throw Cloud.needsNetwork(error) ? Failure.offline : error }
    }

    /// Any version, for a few small frames: never downloads the full video.
    static func smallVideo(_ a: PHAsset) async throws -> AVAsset {
        if let local = try? await request(a, original: false, network: false, quality: .automatic) { return local }
        guard Connection.isGenerous else { throw Failure.offline }
        return try await request(a, original: false, network: true, quality: .fastFormat)
    }

    private static func request(_ a: PHAsset, original: Bool, network: Bool,
                                quality: PHVideoRequestOptionsDeliveryMode = .highQualityFormat,
                                progress: ((Double) -> Void)? = nil) async throws -> AVAsset {
        try await Cloud.request(stall: network ? stall : nil) { moved, finish in
            let o = PHVideoRequestOptions()
            o.isNetworkAccessAllowed = network
            o.deliveryMode = quality
            o.version = original ? .original : .current
            o.progressHandler = { p, _, _, _ in moved(p); progress?(p) }
            let id = PHImageManager.default().requestAVAsset(forVideo: a, options: o) { av, _, info in
                if let av { return finish(.success(av)) }
                let error = info?[PHImageErrorKey] as? Error
                let inCloud = (info?[PHImageResultIsInCloudKey] as? Bool) == true
                finish(.failure(!network && inCloud ? Failure.offline : error ?? Failure.noResource))
            }
            return { PHImageManager.default().cancelImageRequest(id) }
        }
    }

    /// With optimized storage the iPhone may only hold a small version, which must never replace the original.
    private static func isComplete(_ av: AVAsset, _ a: PHAsset, original: Bool) async -> Bool {
        guard let track = try? await av.loadTracks(withMediaType: .video).first,
              let size = try? await track.load(.naturalSize) else { return false }
        if max(size.width, size.height) < 0.9 * CGFloat(max(a.pixelWidth, a.pixelHeight)) { return false }
        guard original || !a.hasAdjustments, let url = (av as? AVURLAsset)?.url,
              let bytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return true }
        // Unknown size: let the full-quality request decide.
        guard let expected = PHAssetResource.assetResources(for: a).first(where: { $0.type == .video })?.knownBytes else { return false }
        return Int64(bytes) >= expected * 9 / 10
    }

    static func compressVideo(_ asset: PHAsset, _ c: Compression) async throws -> URL {
        let normalSpeed = c.normalSpeed && asset.mediaSubtypes.contains(.videoHighFrameRate)
        // A slow-mo's .original is the raw 120/240 fps file without the slow ramp: played at 30 fps it's normal speed.
        let step = onStep
        let av = try await avAsset(asset, original: normalSpeed) { step?("Downloading from iCloud", $0) }
        guard let s = AVAssetExportSession(asset: av, presetName: AVAssetExportPresetHEVCHighestQuality) else {
            throw Failure.export("HEVC unavailable")
        }
        s.videoComposition = try await composition(av, shortSide: c.preset.shortSide, maxFPS: normalSpeed ? 30 : nil)
        s.metadata = try await metadata(asset, av)
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mov")
        let session = Unchecked(s)
        step?("Encoding", 0)
        let poll = Task {
            while !Task.isCancelled {
                step?("Encoding", Double(session.value.progress))
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        var exported = false
        defer {
            poll.cancel()
            if !exported { try? FileManager.default.removeItem(at: url) }
        }
        try await withTaskCancellationHandler {
            if #available(iOS 18, *) {
                try await s.export(to: url, as: .mov)
            } else {
                s.outputURL = url
                s.outputFileType = .mov
                await s.export()
                if let e = s.error { throw e }
            }
        } onCancel: { session.value.cancelExport() }
        let (before, after) = (try await av.load(.duration).seconds, try await AVURLAsset(url: url).load(.duration).seconds)
        guard abs(before - after) < 1 else { throw Failure.verify }
        exported = true
        return url
    }

    /// The file's metadata (capture date and time zone, place, camera, lens, software).
    /// Slow-mo and edited videos come as a render without it: it is read from the original then.
    static func metadata(_ asset: PHAsset, _ av: AVAsset) async throws -> [AVMetadataItem] {
        let source = av is AVURLAsset && !asset.hasAdjustments ? av : try await avAsset(asset, original: true)
        let items = try await source.load(.metadata)
        // Videos from apps and screen recordings only have the container's date, which the export resets to now,
        // and Photos orders the library by the date inside the file.
        guard let date = asset.creationDate else { return items }
        if let written = items.first(where: { $0.identifier == .quickTimeMetadataCreationDate }) {
            // Same moment, or unreadable: kept as is, with its own time zone.
            guard let d = try? await written.load(.dateValue), abs(d.timeIntervalSince(date)) > 2 else { return items }
        }
        let item = AVMutableMetadataItem()
        item.identifier = .quickTimeMetadataCreationDate
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        item.value = stamp(date, "yyyy-MM-dd'T'HH:mm:ssxx") as NSString
        return items.filter { $0.identifier != .quickTimeMetadataCreationDate } + [item]
    }

    /// Scales down to the target short side (keeping orientation) and caps the frame rate if asked.
    /// The source color properties (HDR, HLG) are kept.
    static func composition(_ av: AVAsset, shortSide: CGFloat, maxFPS: Float?) async throws -> AVVideoComposition {
        guard let track = try await av.loadTracks(withMediaType: .video).first else { throw Failure.noResource }
        let (natural, transform, fps) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let comp = try await AVMutableVideoComposition.videoComposition(withPropertiesOf: av)
        let oriented = CGRect(origin: .zero, size: natural).applying(transform).size
        let (w, h) = (abs(oriented.width), abs(oriented.height))
        let scale = min(1, shortSide / min(w, h))
        let even = { (v: CGFloat) in (v * scale / 2).rounded() * 2 }
        comp.renderSize = CGSize(width: even(w), height: even(h))

        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        layer.setTransform(transform.concatenating(CGAffineTransform(scaleX: scale, y: scale)), at: .zero)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: try await av.load(.duration))
        instruction.layerInstructions = [layer]
        comp.instructions = [instruction]
        if let maxFPS, fps > maxFPS { comp.frameDuration = CMTime(value: 1, timescale: CMTimeScale(maxFPS)) }
        return comp
    }

    // MARK: Before / after preview

    static func frame(_ av: AVAsset) async -> CGImage? {
        let g = AVAssetImageGenerator(asset: av)
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: 1200, height: 1200)
        g.requestedTimeToleranceBefore = .zero
        g.requestedTimeToleranceAfter = .zero
        guard let d = try? await av.load(.duration) else { return nil }
        return try? await g.image(at: CMTime(seconds: d.seconds / 2, preferredTimescale: 600)).image
    }

    /// Renders one item without touching the library: before/after frames at the same instant, and the real size.
    static func preview(_ asset: PHAsset, _ c: Compression) async throws -> (before: CGImage?, after: CGImage?, size: Int64) {
        let (url, _) = try await render(asset, .compress(c))
        defer { try? FileManager.default.removeItem(at: url) }
        let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        if asset.mediaType == .video {
            let before = await frame(try await avAsset(asset, original: false))
            return (before, await frame(AVURLAsset(url: url)), size)
        }
        let after = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap {
            CGImageSourceCreateThumbnailAtIndex($0, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                        kCGImageSourceThumbnailMaxPixelSize: 1200,
                                                        kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
        }
        return (await Similarity.image(asset, side: 1200, network: Connection.isOnline), after, size)
    }
}
