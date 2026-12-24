import Foundation
import Photos
import UIKit

enum Kind: String, CaseIterable, Identifiable {
    case video = "Videos", recording = "Screen Recordings", photo = "Photos", live = "Live Photos",
         screenshot = "Screenshots", burst = "Bursts"
    var id: Self { self }

    init(_ a: PHAsset) {
        if a.mediaType == .video { self = a.mediaSubtypes.contains(.videoScreenRecording) ? .recording : .video }
        else if a.mediaSubtypes.contains(.photoScreenshot) { self = .screenshot }
        else if a.burstIdentifier != nil { self = .burst }
        else if a.mediaSubtypes.contains(.photoLive) { self = .live }
        else { self = .photo }
    }
}

struct Item: Identifiable {
    let id: String                  // PHAsset.localIdentifier
    let kind: Kind
    let size: Int64                 // sum of all PHAssetResources
    var liveGain: Int64 = 0         // Live Photo: everything but the still we keep
    var uti: String? = nil          // type of the original resource
    var edited = false
    var date: Date? = nil
    var duration: TimeInterval = 0
    var width = 0
    var height = 0
    var isFavorite = false
    var inAlbum = false
    var burstID: String? = nil
    var burstPick = false           // frame picked by iOS or the user
    var slowMo = false
    var app: String? = nil          // saved by WhatsApp, Telegram… (from that app's album)
    var layered = false             // spatial, Cinematic, animated: re-encoding would drop the 2nd view, focus track or frames
    var isProtected: Bool { isFavorite || inAlbum }
    var isVideo: Bool { kind == .video || kind == .recording }
}

extension Item {
    init(_ a: PHAsset, _ m: Meta, inAlbum: Bool, app: String?) {
        self.init(id: a.localIdentifier, kind: Kind(a), size: m.size, liveGain: m.liveGain, uti: m.uti,
                  edited: m.edited, date: a.creationDate, duration: a.duration,
                  width: a.pixelWidth, height: a.pixelHeight, isFavorite: a.isFavorite, inAlbum: inAlbum,
                  burstID: a.burstIdentifier, burstPick: a.representsBurst || !a.burstSelectionTypes.isEmpty,
                  slowMo: a.mediaSubtypes.contains(.videoHighFrameRate), app: app,
                  layered: !a.mediaSubtypes.isDisjoint(with: [.spatialMedia, .videoCinematic, .photoAnimation]))
    }
}

/// The expensive part of a scan (reading resources), cached by modification date.
struct Meta: Codable {
    var modified: Date?
    var size: Int64
    var liveGain: Int64
    var uti: String?
    var edited: Bool
    var partial: Bool?              // a size was unknown: read again at the next scan

    init(_ a: PHAsset) {
        let res = PHAssetResource.assetResources(for: a)
        size = res.reduce(0) { $0 + $1.bytes }
        liveGain = a.mediaSubtypes.contains(.photoLive) ? size - (Transformer.stillResource(res)?.knownBytes ?? size) : 0
        partial = res.contains { $0.knownBytes == nil } ? true : nil
        uti = res.first { $0.type == .photo || $0.type == .video }?.uniformTypeIdentifier
        edited = res.contains { $0.type == .adjustmentData }
        modified = a.modificationDate
    }
}

extension PHAssetResource {
    /// Size without downloading the original. iOS 27 made it public (`dataSize`, nil when unknown);
    /// earlier systems only expose it through the "fileSize" key, which every one of them has.
    var knownBytes: Int64? {
        let size: Int64? = if #available(iOS 27, *) { dataSize.map { Int64($0) } }
            else { (value(forKey: "fileSize") as? NSNumber)?.int64Value }
        return size.flatMap { $0 > 0 ? $0 : nil }
    }
    var bytes: Int64 { knownBytes ?? 0 }
}

struct Filter {
    var kind: Kind?
    var minSize: Int64 = 0
    var byDate = false
    var from = Calendar.current.date(byAdding: .year, value: -1, to: .now)!
    var to = Date.now
    var includeProtected = false    // favorites and album items are excluded by default

    func matches(_ i: Item) -> Bool {
        if let kind, i.kind != kind { return false }
        if i.size < minSize { return false }
        if i.isProtected && !includeProtected { return false }
        if byDate {
            let cal = Calendar.current
            let end = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: to))!
            guard let d = i.date, d >= cal.startOfDay(for: from), d < end else { return false }
        }
        return true
    }
}

enum Action: Codable, Hashable {
    case delete, still, compress(Compression)

    var isCompress: Bool { if case .compress = self { return true } else { return false } }

    var symbol: String {
        switch self {
        case .delete: "trash.circle.fill"
        case .still: "livephoto.slash"
        case .compress: "arrow.down.circle.fill"
        }
    }
}

struct Compression: Codable, Hashable {
    enum Preset: String, Codable, CaseIterable, Identifiable {
        case uhd = "4K", fhd = "1080p", hd = "720p"
        var id: Self { self }
        var shortSide: CGFloat { switch self { case .uhd: 2160; case .fhd: 1080; case .hd: 720 } }
        // ponytail: estimated HEVC bitrates (video + audio); recalibrate against real preview sizes.
        var bitrate: Double { switch self { case .uhd: 20e6; case .fhd: 8e6; case .hd: 4e6 } }
    }
    var preset = Preset.fhd
    var normalSpeed = false         // slow-mo → normal speed at 30 fps
    var photoMaxSide: Int?          // optional photo downscale

    /// Estimated savings; 0 when not worth compressing (video already under target bitrate, HEIC, etc.).
    func gain(_ i: Item) -> Int64 {
        guard !i.layered else { return 0 }
        let estimate: Double
        switch i.kind {
        case .video, .recording:
            guard i.duration > 0 else { return 0 }
            estimate = preset.bitrate * i.duration / 8
        case .photo, .screenshot:
            let ratio = switch i.uti {
            case "public.jpeg": 0.5
            case "public.png": 0.3
            case "com.adobe.raw-image": 0.12    // ProRAW / DNG
            default: 1.0
            }
            let side = Double(max(i.width, i.height, 1))
            let resize = photoMaxSide.map { min(1, Double($0) / side) } ?? 1
            estimate = Double(i.size) * ratio * resize * resize
        default:
            return 0
        }
        // Under 20% savings is not worth the quality loss.
        return estimate < Double(i.size) * 0.8 ? i.size - Int64(estimate) : 0
    }
}

/// The new version of an original that is still to delete.
struct Replacement: Codable, Equatable {
    let id: String
    let size: Int64
    let modified: Date?             // the original's modification date when it was converted
}

struct Session: Codable, Identifiable {
    var id: Date { date }
    let date: Date
    let freed: Int64
    let count: Int
}

struct Report {
    var freed: Int64 = 0
    var count = 0
    var failures: [String] = []
    var waiting = 0                 // originals only in iCloud, kept for when there is a connection
    var cancelled = false
}

extension Sequence<Item> {
    var totalSize: Int64 { reduce(0) { $0 + $1.size } }
}

/// Printed to stdout so `xcrun devicectl device process launch --console` shows what happens on the phone.
func trace(_ message: String) { print("EvictLib:", message) }

extension Int64 {
    var fileSize: String { formatted(.byteCount(style: .file, spellsOutZero: false)) }
}

/// Binary plist persistence. Caches = can be recomputed, Application Support = must survive.
enum Store {
    static func url(_ name: String, cache: Bool) -> URL {
        (cache ? URL.cachesDirectory : URL.applicationSupportDirectory).appending(path: name)
    }
    static func load<T: Decodable>(_ name: String, cache: Bool = false) -> T? {
        try? PropertyListDecoder().decode(T.self, from: Data(contentsOf: url(name, cache: cache)))
    }
    static func save<T: Encodable>(_ value: T, _ name: String, cache: Bool = false) {
        let e = PropertyListEncoder()
        e.outputFormat = .binary
        try? FileManager.default.createDirectory(at: url("", cache: cache), withIntermediateDirectories: true)
        try? e.encode(value).write(to: url(name, cache: cache), options: .atomic)
    }
}

private final class ChangeObserver: NSObject, PHPhotoLibraryChangeObserver {
    let onChange: () -> Void
    init(_ onChange: @escaping () -> Void) { self.onChange = onChange }
    func photoLibraryDidChange(_ changeInstance: PHChange) { onChange() }
}

@MainActor @Observable
final class Library {
    static let shared = Library()

    private(set) var items: [Item] = []             // largest first
    private(set) var byID: [String: Item] = [:]
    private(set) var assets: [String: PHAsset] = [:]
    private(set) var bursts: [Cluster] = []
    private(set) var progress: Double?              // library scan
    private(set) var isLimited = false              // the user shares only a selection of the library

    /// Work of the current cleanup, saved after every item so an interrupted run can be finished later.
    private(set) var pending: [String: Action]
    private(set) var replaced: [String: Replacement]        // by original
    private(set) var history: [Session] = Store.load("history.plist") ?? []
    var marked: Set<String> = Store.load("marked.plist") ?? [] { didSet { saveSoon() } }  // swiped left
    var kept: Set<String> = Store.load("kept.plist") ?? [] { didSet { saveSoon() } }      // swiped right

    var compression = Compression()
    var similarity: SimilaritySettings = Store.load("similarity.plist") ?? SimilaritySettings() {
        didSet {
            guard similarity != oldValue else { return }
            Store.save(similarity, "similarity.plist")
            startSimilarAnalysis(after: .milliseconds(500))
        }
    }
    private(set) var duplicates: [Cluster]?         // near-identical copies, nil until analyzed
    private(set) var series: [Cluster] = []         // look-alikes taken seconds apart, shown with bursts
    private(set) var pairs: [PhotoPair] = []        // photos taken close together, for calibration
    private(set) var analysis: Double?              // runs on its own, whatever screen is shown
    private var prints: [String: Print]?
    private var analysisTask: Task<Void, Never>?
    private var analysisRun = UUID()
    private(set) var insights: [String: Insight] = [:]     // documents, dark and blurry photos
    private(set) var insightProgress: Double?
    private var insightTask: Task<Void, Never>?
    private var analyzedOffline = false     // iCloud-only items may have been skipped
    private var analyzed: (items: Set<String>, settings: SimilaritySettings)?  // what the current groups were computed from

    struct Busy {
        var title: String
        var detail = ""
        var progress: Double
        var long = false        // videos: worth telling the user to keep the app open
    }
    private(set) var busy: Busy?
    var report: Report?
    private var commitTask: Task<Void, Never>?
    private var exportTask: Task<(files: Int, missing: Int, failed: [String]), Never>?
    @ObservationIgnored private var step: UUID?     // the video being converted
    private var observer: ChangeObserver?
    private var rescan = false

    private(set) var scans = 0
    var scanned: Bool { scans > 0 }
    private var saveTask: Task<Void, Never>?

    private init() {
        let done: [String: Replacement] = Store.load("replacements.plist") ?? [:]
        replaced = done
        pending = Self.resumable(Store.load("pending.plist") ?? [:], replaced: done)
    }

    /// What an interrupted cleanup may finish later: conversions, and originals whose new version exists.
    /// Plain deletes are forgotten, or an item rescued since could still go with the next cleanup.
    nonisolated static func resumable(_ pending: [String: Action], replaced: [String: Replacement]) -> [String: Action] {
        pending.filter { replaced[$0.key] != nil || $0.value != .delete }
    }

    /// Saves shortly after the last change, so bursts of swipes write once.
    private func saveSoon() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { persist() }
        }
    }

    /// Originals that may go: the new version still exists, and the original wasn't edited since.
    nonisolated static func replaceable(_ ids: [String], _ replaced: [String: Replacement],
                                        alive: Set<String>, modified: [String: Date]) -> Set<String> {
        Set(ids.filter { id in replaced[id].map { alive.contains($0.id) && $0.modified == modified[id] } ?? true })
    }

    func persist() {
        Store.save(pending, "pending.plist")
        Store.save(replaced, "replacements.plist")
        Store.save(history, "history.plist")
        Store.save(marked, "marked.plist")
        Store.save(kept, "kept.plist")
    }

    // MARK: Scanner

    func scan() async {
        guard progress == nil, busy == nil else { rescan = true; return }
        if observer == nil {
            let o = ChangeObserver { Task { @MainActor in await Library.shared.scan() } }
            PHPhotoLibrary.shared().register(o)
            observer = o
        }
        progress = 0
        let (items, assets) = await Task.detached(priority: .userInitiated) {
            Self.load { p in Task { @MainActor in if self.progress != nil { self.progress = p } } }
        }.value
        self.items = items
        self.assets = assets
        isLimited = PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited
        byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        bursts = Similarity.bursts(items)
        duplicates = duplicates?.compactMap { $0.pruned(to: assets) }
        series = series.compactMap { $0.pruned(to: assets) }
        // Out of a limited selection isn't gone: full access brings it back.
        if !isLimited && !assets.isEmpty {
            pending = pending.filter { assets[$0.key] != nil }
            replaced = replaced.filter { assets[$0.key] != nil }
            marked = marked.filter { assets[$0] != nil }
        }
        progress = nil
        scans += 1
        if rescan { rescan = false; await scan(); return }
        // Re-group only when something it depends on changed: avoids a re-run (and a flicker) on every iCloud sync tick.
        if analyzed?.items != Set(byID.keys) || analyzed?.settings != similarity { startSimilarAnalysis() }
    }

    /// Albums that apps create to save media into; they don't make their items protected.
    nonisolated static let appAlbums = ["WhatsApp", "Telegram", "Instagram", "Snapchat", "Messenger", "Signal", "TikTok",
                                        "Facebook", "Twitter", "X", "Threads", "Pinterest", "Viber", "WeChat", "LINE",
                                        "Discord", "Teams", "Slack", "CapCut", "VSCO", "Snapseed", "Lightroom"]

    nonisolated private static func load(progress: @escaping (Double) -> Void) -> ([Item], [String: PHAsset]) {
        let cached: [String: Meta] = Store.load("meta.plist", cache: true) ?? [:]
        var fresh: [String: Meta] = [:]

        // Albums protect their items, except the ones apps create on their own (WhatsApp, Telegram…).
        var inAlbum = Set<String>()
        var app: [String: String] = [:]
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
            .enumerateObjects { album, _, _ in
                let owner = album.localizedTitle.flatMap { title in appAlbums.first { $0.caseInsensitiveCompare(title) == .orderedSame } }
                PHAsset.fetchAssets(in: album, options: nil).enumerateObjects { a, _, _ in
                    if let owner { app[a.localIdentifier] = owner } else { inAlbum.insert(a.localIdentifier) }
                }
            }

        let options = PHFetchOptions()
        options.includeAllBurstAssets = true
        let fetch = PHAsset.fetchAssets(with: options)
        var items: [Item] = []
        var assets: [String: PHAsset] = [:]
        items.reserveCapacity(fetch.count)
        fetch.enumerateObjects { a, i, _ in
            let id = a.localIdentifier
            let m = cached[id].flatMap { $0.modified == a.modificationDate && $0.size > 0 && $0.partial != true ? $0 : nil } ?? Meta(a)
            fresh[id] = m
            items.append(Item(a, m, inAlbum: inAlbum.contains(id), app: app[id]))
            assets[id] = a
            if i % 500 == 0 { progress(Double(i) / Double(fetch.count)) }
        }
        Store.save(fresh, "meta.plist", cache: true)
        items.sort { $0.size > $1.size }
        return (items, assets)
    }

    // MARK: Savings

    func gain(_ id: String, _ action: Action) -> Int64 {
        guard let i = byID[id] else { return 0 }
        switch action {
        case .delete: return i.size - (replaced[id]?.size ?? 0)
        case .still: return i.liveGain
        case .compress(let c): return c.gain(i)
        }
    }

    func gain(_ actions: [String: Action]) -> Int64 { actions.reduce(0) { $0 + gain($1.key, $1.value) } }

    /// Everything in a cluster except the best item, favorites and album items.
    func extras(_ g: Cluster) -> [String] { g.members.filter { !g.keep.contains($0) } }

    func gain(_ g: Cluster) -> Int64 { extras(g).reduce(0) { $0 + (byID[$1]?.size ?? 0) } }

    /// Native bursts and detected series together, the biggest first.
    var allBursts: [Cluster] { (bursts + series).sorted { gain($0) > gain($1) } }

    /// Every group of look-alikes once: the series, and the copies no series already holds.
    var lookalikes: [Cluster]? {
        duplicates.map { copies in
            series + copies.filter { c in !series.contains { Set($0.members).isSuperset(of: c.members) } }
        }
    }

    func setFavorite(_ id: String, _ on: Bool) async {
        guard let a = assets[id] else { return }
        try? await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest(for: a).isFavorite = on }
    }

    // MARK: Analyzer (similar items)

    /// Restarts the analysis (fingerprints are cached, so a restart only redoes the grouping).
    func startSimilarAnalysis(after delay: Duration = .zero) {
        analysisTask?.cancel()
        analysisTask = Task {
            try? await Task.sleep(for: delay)
            if !Task.isCancelled { await analyzeSimilar() }
        }
    }

    /// Back online: items skipped by an offline analysis get their turn.
    func connectionReturned() {
        if analyzedOffline, Connection.isOnline, analysis == nil { startSimilarAnalysis(after: .seconds(2)) }
    }

    private func analyzeSimilar() async {
        let run = UUID()
        analysisRun = run
        if prints == nil {
            prints = await Task.detached { Store.load("prints.plist", cache: true) ?? [:] }.value
        }
        analysis = 0
        trace("similar: analyzing \(items.count) items, window \(similarity.window)s")
        let (items, assets, settings, cache) = (items, assets, similarity, prints ?? [:])
        analyzedOffline = !Connection.isOnline
        let started = Date.now
        let (groups, newPrints) = await Similarity.analyze(items, assets, settings, cache: cache) { p in
            Task { @MainActor in
                guard self.analysisRun == run else { return }
                let old = Int((self.analysis ?? 0) * 100), new = Int(p * 100)
                guard new != old else { return }
                if new / 10 != old / 10 { trace("similar: \(new)% after \(Int(Date.now.timeIntervalSince(started)))s") }
                self.analysis = p
            }
        }
        if !Connection.isOnline { analyzedOffline = true }      // lost on the way
        trace("similar: \(groups.map { "\($0.duplicates.count) duplicates, \($0.series.count) series" } ?? "cancelled"), \(newPrints.count) fingerprints")
        if analysisRun == run { analysis = nil }
        if newPrints.count != cache.count || groups != nil {
            prints = newPrints
            Task.detached { Store.save(newPrints, "prints.plist", cache: true) }
        }
        if let groups {
            duplicates = groups.duplicates
            series = groups.series
            analyzed = (Set(items.map(\.id)), settings)
            let pool = await Task.detached(priority: .utility) { Similarity.pairs(items, newPrints, settings) }.value
            if analysisRun == run { pairs = pool }
            startInsights()
        }
    }

    /// Refits the matcher on the user's "same shot?" answers; the groups follow.
    func calibrate(_ answers: [(signals: [Double], same: Bool)]) {
        var s = similarity
        s.matcher = Matcher.fit(answers, prior: s.matcher)
        s.calibrated = .now
        trace("calibration: \(answers.count) answers → weights \(s.matcher.weights.map { Int($0.rounded()) }), bias \((s.matcher.bias * 100).rounded() / 100)")
        similarity = s
    }

    func resetCalibration() {
        similarity.matcher = Matcher()
        similarity.calibrated = nil
    }

    // MARK: Insights (documents, dark and blurry photos)

    /// Runs after the similarity pass, one photo at a time, cached by modification date.
    func startInsights() {
        guard insightTask == nil else { return }
        insightTask = Task {
            await runInsights()
            insightTask = nil
        }
    }

    private func runInsights() async {
        if insights.isEmpty {
            insights = await Task.detached { Store.load("insights.plist", cache: true) ?? [:] }.value
        }
        let todo = items
            .filter { ($0.kind == .photo || $0.kind == .live) && insights[$0.id]?.modified != assets[$0.id]?.modificationDate }
            .compactMap { assets[$0.id] }
        guard !todo.isEmpty else { return }
        trace("insights: \(todo.count) photos to inspect")
        let started = Date.now
        var fresh: [String: Insight] = [:]
        insightProgress = 0
        for (n, a) in todo.enumerated() {
            if Task.isCancelled { break }
            if let i = await Insights.inspect(a) { fresh[a.localIdentifier] = i }
            if (n + 1) % 200 == 0 || n == todo.count - 1 {     // publish in steps, not per photo
                insights.merge(fresh) { _, new in new }
                fresh = [:]
                insightProgress = Double(n + 1) / Double(todo.count)
                let snapshot = insights
                Task.detached { Store.save(snapshot, "insights.plist", cache: true) }
            }
        }
        insightProgress = nil
        let found = insights.values
        trace("insights: done in \(Int(Date.now.timeIntervalSince(started)))s, \(found.filter(\.document).count) documents, "
              + "\(found.filter(\.dark).count) dark, \(found.filter(\.blurry).count) blurry")
    }

    // MARK: Executor

    var isCommitting: Bool { commitTask != nil }

    /// Runs a cleanup, and only that. With no actions, finishes the interrupted one.
    func run(_ actions: [String: Action] = [:]) {
        guard commitTask == nil else { return }
        // An original whose new version already exists only has to go: converting it again would add a second copy.
        for (id, action) in actions { pending[id] = replaced[id] == nil ? action : .delete }
        persist()
        let scope = actions.isEmpty ? Set(pending.keys) : Set(actions.keys)
        commitTask = Task {
            await commit(scope)
            commitTask = nil        // before the scan, or a cleanup started meanwhile would be ignored
            await scan()
        }
    }

    var canStop: Bool { commitTask != nil || exportTask != nil }

    func stop() {
        commitTask?.cancel()
        exportTask?.cancel()
    }

    /// Forgets the interrupted cleanup; what was already converted stays next to its original.
    func discardPending() {
        guard commitTask == nil else { return }
        pending = [:]
        replaced = [:]
        persist()
    }

    /// 1. Transforms one by one (create + verify; the original then becomes a plain delete).
    /// 2. A single batched delete, so a single system confirmation.
    /// Pending work is saved after every item, so an interrupted run resumes where it stopped.
    private func commit(_ scope: Set<String>) async {
        var report = Report()
        UIApplication.shared.isIdleTimerDisabled = true      // the work needs the app open
        trace("commit: \(scope.count) of \(pending.count) pending")

        let transforms = pending.filter { scope.contains($0.key) && $0.value != .delete }.map { ($0.key, $0.value) }
        let photos = transforms.filter { assets[$0.0]?.mediaType == .image }
        let videos = transforms.filter { assets[$0.0]?.mediaType == .video }
        var done = 0
        let total = max(transforms.count, 1)
        func progress(_ title: String, detail: String = "", within: Double = 0, long: Bool = false) {
            setBusy((Double(done) + within) / Double(total) * 0.95, title, detail: detail, long: long)
        }

        // Photos (Live to still, HEIC): prepared 3 at a time, then added 12 per library transaction.
        for start in stride(from: 0, to: photos.count, by: 12) {
            if Task.isCancelled { break }
            progress("Converting \(done + 1)–\(min(done + 12, photos.count)) of \(photos.count)",
                     detail: photos.count == transforms.count ? "" : "Photos first, then \(videos.count) videos")
            let batch = photos[start..<min(start + 12, photos.count)]
            let began = Date.now
            var prepared: [Transformer.Prepared] = []
            await withTaskGroup(of: (String, Result<Transformer.Prepared, Error>).self) { group in
                var queue = batch.compactMap { id, action in assets[id].map { (id, $0, action) } }[...]
                func next() {
                    guard !Task.isCancelled, let (id, asset, action) = queue.popFirst() else { return }
                    group.addTask { do { return (id, .success(try await Transformer.prepare(asset, action))) } catch { return (id, .failure(error)) } }
                }
                for _ in 0..<3 { next() }
                for await (id, result) in group {
                    switch result {
                    case .success(let p): prepared.append(p)
                    case .failure(Transformer.Failure.noGain):
                        pending[id] = nil
                        report.failures.append("\(assets[id].map(Transformer.name) ?? id): no savings, skipped")
                    case .failure(Transformer.Failure.offline): report.waiting += 1
                    case .failure where Task.isCancelled: break
                    case .failure(let error):
                        trace("commit: \(id) failed: \(error)")
                        if case Transformer.Failure.incomplete = error { pending[id] = nil }   // same result next time
                        report.failures.append("\(assets[id].map(Transformer.name) ?? id): \(error.localizedDescription)")
                    }
                    next()
                }
            }
            do {
                let modified = Dictionary(uniqueKeysWithValues: prepared.map { ($0.original.localIdentifier, $0.original.modificationDate) })
                for (id, created) in try await Transformer.create(prepared) {
                    replaced[id] = Replacement(id: created.id, size: created.size, modified: modified[id] ?? nil)
                    pending[id] = .delete
                }
            } catch {
                trace("commit: batch failed: \(error)")
                prepared.forEach { try? FileManager.default.removeItem(at: $0.file) }
                report.failures.append("\(prepared.count) items: \(error.localizedDescription)")
            }
            done += batch.count
            trace("commit: \(batch.count) photos in \(String(format: "%.1f", Date.now.timeIntervalSince(began)))s")
            persist()
        }

        // Videos: one at a time, encoding already uses the whole device.
        for (n, (id, action)) in videos.enumerated() {
            if Task.isCancelled { break }
            guard let asset = assets[id] else { pending[id] = nil; continue }
            let title = "Compressing video \(n + 1) of \(videos.count)", name = Transformer.name(asset)
            progress(title, detail: name, long: true)
            let token = UUID()
            step = token
            Transformer.onStep = { step, fraction in
                Task { @MainActor in
                    guard self.step == token else { return }        // a late callback must not bring the card back
                    progress(title, detail: "\(name) · \(step) \(fraction.formatted(.percent.precision(.fractionLength(0))))",
                             within: fraction * 0.9, long: true)
                }
            }
            defer { Transformer.onStep = nil; step = nil }
            do {
                let created = try await Transformer.replace(asset, action)
                replaced[id] = Replacement(id: created.id, size: created.size, modified: asset.modificationDate)
                pending[id] = .delete
                trace("commit: replaced \(Transformer.name(asset))")
            } catch Transformer.Failure.noGain {
                pending[id] = nil
                report.failures.append("\(Transformer.name(asset)): no savings, skipped")
            } catch Transformer.Failure.offline {
                report.waiting += 1
            } catch where Task.isCancelled {
                break
            } catch {
                trace("commit: \(Transformer.name(asset)) failed: \(error)")
                report.failures.append("\(Transformer.name(asset)): \(error.localizedDescription)")
            }
            done += 1
            persist()
        }

        var ids = pending.filter { scope.contains($0.key) && $0.value == .delete }.map(\.key)
        let stale = Set(ids).subtracting(stillReplaceable(ids))
        if !stale.isEmpty {
            for id in stale { pending[id] = nil; replaced[id] = nil }
            ids.removeAll(where: stale.contains)
            report.failures.append("\(stale.count) \(stale.count == 1 ? "original" : "originals") kept: edited since, or the new version is gone")
        }
        if !ids.isEmpty && !Task.isCancelled {
            setBusy(0.97, "Deleting", detail: "Confirm in the iOS dialog")
            do {
                let gone = try await delete(ids)
                report.freed = gone.reduce(0) { $0 + (byID[$1]?.size ?? 0) - (replaced[$1]?.size ?? 0) }
                report.count = gone.count
                for id in gone { pending[id] = nil; replaced[id] = nil; marked.remove(id) }
                if !gone.isEmpty { history.insert(Session(date: .now, freed: report.freed, count: report.count), at: 0) }
            } catch let e as PHPhotosError where e.code == .userCancelled {
                report.cancelled = true
            } catch {
                trace("commit: delete failed: \(error)")
                report.failures.append(error.localizedDescription)
            }
        }
        report.cancelled = report.count == 0 && (report.cancelled || Task.isCancelled)
        pending = Self.resumable(pending, replaced: replaced)
        persist()
        UIApplication.shared.isIdleTimerDisabled = false
        busy = nil
        self.report = report
    }

    private func stillReplaceable(_ ids: [String]) -> Set<String> {
        guard ids.contains(where: { replaced[$0] != nil }) else { return Set(ids) }
        let options = PHFetchOptions()
        options.includeAllBurstAssets = true
        options.includeHiddenAssets = true
        var alive = Set<String>(), modified: [String: Date] = [:]
        PHAsset.fetchAssets(withLocalIdentifiers: ids + ids.compactMap { replaced[$0]?.id }, options: options)
            .enumerateObjects { a, _, _ in
                alive.insert(a.localIdentifier)
                modified[a.localIdentifier] = a.modificationDate
            }
        return Self.replaceable(ids, replaced, alive: alive, modified: modified)
    }

    private func delete(_ ids: [String]) async throws -> Set<String> {
        let options = PHFetchOptions()
        options.includeAllBurstAssets = true
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: options)
        try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.deleteAssets(fetch) }
        var gone = Set<String>()
        fetch.enumerateObjects { a, _, _ in gone.insert(a.localIdentifier) }
        return gone
    }

    /// Copies originals straight to a chosen folder (Files, external drive, NAS), no local staging.
    /// Items only in iCloud are skipped without a connection, and counted; a failed item doesn't stop the others.
    func export(_ ids: [String], to folder: URL) async -> (files: Int, missing: Int, failed: [String])? {
        guard busy == nil, commitTask == nil else { return nil }
        let task = Task { await copy(ids, to: folder) }
        exportTask = task
        let result = await task.value
        exportTask = nil
        busy = nil
        UIApplication.shared.isIdleTimerDisabled = false
        if rescan { rescan = false; await scan() }
        return result
    }

    private func copy(_ ids: [String], to folder: URL) async -> (files: Int, missing: Int, failed: [String]) {
        guard folder.startAccessingSecurityScopedResource() else {
            return (0, 0, [CocoaError(.fileWriteNoPermission).localizedDescription])
        }
        defer { folder.stopAccessingSecurityScopedResource() }
        UIApplication.shared.isIdleTimerDisabled = true
        let skip: Set<PHAssetResourceType> = [.adjustmentData, .adjustmentBasePhoto, .adjustmentBaseVideo,
                                              .adjustmentBasePairedVideo, .photoProxy]
        var files = 0, missing = 0, failed: [String] = []
        for (n, id) in ids.enumerated() {
            if Task.isCancelled { failed.append("\(ids.count - n) not copied, export stopped"); break }
            let title = "Exporting \(n + 1) of \(ids.count)"
            setBusy(Double(n) / Double(ids.count), title, long: true)
            guard let a = assets[id] else { continue }
            let token = UUID()
            step = token
            defer { step = nil }
            do {
                for r in PHAssetResource.assetResources(for: a) where !skip.contains(r.type) {
                    try await Transformer.write(r, to: Self.free(r.originalFilename, id, in: folder)) { p in
                        Task { @MainActor in
                            guard self.step == token else { return }
                            self.setBusy((Double(n) + p) / Double(ids.count), title,
                                         detail: "Downloading from iCloud \(p.formatted(.percent.precision(.fractionLength(0))))", long: true)
                        }
                    }
                    files += 1
                }
            } catch Transformer.Failure.offline {
                missing += 1
            } catch where Task.isCancelled {
                failed.append("\(ids.count - n) not copied, export stopped")
                break
            } catch {
                failed.append("\(Transformer.name(a)): \(error.localizedDescription)")
            }
        }
        return (files, missing, failed)
    }

    /// A name not taken in the folder yet: an earlier export is never overwritten.
    static func free(_ name: String, _ id: String, in folder: URL) -> URL {
        let names = [name, "\(id.prefix(8))-\(name)"] + (2...999).map { "\(id.prefix(8))-\($0)-\(name)" }
        let urls = names.lazy.map { folder.appending(path: $0) }
        return urls.first { !FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
            ?? folder.appending(path: "\(UUID().uuidString)-\(name)")
    }

    private func setBusy(_ p: Double, _ title: String, detail: String = "", long: Bool = false) {
        busy = Busy(title: title, detail: detail, progress: p, long: long)
    }
}
