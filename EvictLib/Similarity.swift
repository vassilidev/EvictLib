import Foundation
import Photos
import Vision
import Accelerate
import AVFoundation

struct SimilaritySettings: Codable, Equatable {
    var window: Double = 3          // seconds, 0 = scan the whole library
    var exact = 1.0                 // dHash threshold
    var videos = false              // 3 keyframes per video
    var matcher = Matcher()
    var calibrated: Date?           // last time the user tuned the matcher
}

/// Fingerprint of an item: one entry per frame (1 for a photo, 3 for a video).
struct Print: Codable {
    var modified: Date?
    var hashes: [UInt64]            // 64-bit dHash
    var vector: Data                // Vision feature prints (768 normalized Floats per frame), concatenated
    var sharpness: Float            // variance of the Laplacian
    var faces: Float?               // best face capture quality
    var layout: Data? = nil         // Similarity.layout, 256 Floats per frame
    var palette: Data? = nil        // Similarity.palette, 64 Floats per frame
}

/// Same shot or not, from three signals: Vision's feature print (what the photo shows), the layout (where light and
/// shadow fall) and the palette (which colors). Logistic, so a weak signal can be outweighed by two strong ones;
/// the user's answers refit it (see Calibration).
// Measured on the Mac (sample library): same shot ≥ 0.96 on all three signals; photos saved together but different
// ≤ 0.75 vision and ≤ 0.57 layout; unrelated photos reach 0.79 / 0.93 / 0.91 at most, never all three at once.
struct Matcher: Codable, Equatable {
    static let centers = [0.9, 0.85, 0.85]
    var weights = [30.0, 10.0, 10.0]
    var bias = 0.0

    func probability(_ signals: [Double]) -> Double {
        1 / (1 + exp(-score(signals)))
    }

    func matches(_ signals: [Double]) -> Bool { score(signals) >= 0 }

    func score(_ signals: [Double]) -> Double {
        zip(weights.indices, signals).reduce(bias) { $0 + weights[$1.0] * ($1.1 - Self.centers[$1.0]) }
    }

    /// Highest score possible with this vision value: lets the global scan skip most pairs before computing the rest.
    func bestScore(vision: Double) -> Double {
        bias + weights[0] * (vision - Self.centers[0]) + weights[1] * (1 - Self.centers[1]) + weights[2] * (1 - Self.centers[2])
    }

    /// Maximum a posteriori fit: the answers pull the model, the prior holds it where they are few.
    /// Newton's method with backtracking, since a confident wrong guess gives a tiny curvature and a huge raw step.
    static func fit(_ answers: [(signals: [Double], same: Bool)], prior: Matcher = Matcher()) -> Matcher {
        let spread = [15.0, 10.0, 10.0, 2.0]                    // how far each weight, then the bias, may move
        let start = prior.weights + [prior.bias]
        func model(_ p: [Double]) -> Matcher { Matcher(weights: Array(p[0..<3]), bias: p[3]) }
        func softplus(_ z: Double) -> Double { max(z, 0) + log1p(exp(-abs(z))) }
        func loss(_ p: [Double]) -> Double {
            let m = model(p)
            return (0..<4).reduce(0) { $0 + pow((p[$1] - start[$1]) / spread[$1], 2) / 2 }
                + answers.reduce(0) { $0 + softplus($1.same ? -m.score($1.signals) : m.score($1.signals)) }
        }
        var p = start
        for _ in 0..<50 {
            let m = model(p)
            var g = (0..<4).map { (p[$0] - start[$0]) / (spread[$0] * spread[$0]) }
            var h = (0..<4).map { i in (0..<4).map { j in i == j ? 1 / (spread[i] * spread[i]) : 0 } }
            for a in answers {
                let x = (0..<3).map { a.signals[$0] - centers[$0] } + [1]
                let q = m.probability(a.signals)
                for i in 0..<4 {
                    g[i] += (q - (a.same ? 1 : 0)) * x[i]
                    for j in 0..<4 { h[i][j] += q * (1 - q) * x[i] * x[j] }
                }
            }
            let step = solve(h, g)
            let slope = zip(g, step).reduce(0) { $0 + $1.0 * $1.1 }
            let current = loss(p)
            var t = 1.0
            while t > 1e-8, loss((0..<4).map { p[$0] - t * step[$0] }) > current - 1e-4 * t * slope { t /= 2 }
            p = (0..<4).map { p[$0] - t * step[$0] }
            if (step.map(abs).max() ?? 0) * t < 1e-7 { break }
        }
        // A closer layout or palette must never count against a match.
        return Matcher(weights: (0..<3).map { max(p[$0], 0) }, bias: p[3])
    }

    /// Gaussian elimination with partial pivoting; h is symmetric positive definite here.
    private static func solve(_ h: [[Double]], _ g: [Double]) -> [Double] {
        var a = h.indices.map { h[$0] + [g[$0]] }
        let n = g.count
        for c in 0..<n {
            let pivot = (c..<n).max { abs(a[$0][c]) < abs(a[$1][c]) }!
            a.swapAt(c, pivot)
            for r in (c + 1)..<n {
                let f = a[r][c] / a[c][c]
                for k in c...n { a[r][k] -= f * a[c][k] }
            }
        }
        var x = [Double](repeating: 0, count: n)
        for r in (0..<n).reversed() {
            x[r] = (a[r][n] - ((r + 1)..<n).reduce(0) { $0 + a[r][$1] * x[$1] }) / a[r][r]
        }
        return x
    }
}

/// Two photos taken close together, with their signals: what Calibration asks about.
struct PhotoPair: Equatable {
    let a: String
    let b: String
    let signals: [Double]
}

/// What one analysis finds. A series that is only a group of copies is left to Duplicates.
struct Groups {
    var duplicates: [Cluster]       // near-identical copies
    var series: [Cluster]           // look-alikes taken seconds apart, shown with bursts
}

struct Cluster: Identifiable {
    let id: String
    let members: [String]
    let keep: Set<String>           // best item + favorites and album items
    let similarity: Double

    func pruned(to assets: [String: PHAsset]) -> Cluster? {
        let m = members.filter { assets[$0] != nil }
        // When the best item is gone, another one takes its place: a group never goes entirely.
        let kept = keep.intersection(m)
        return m.count > 1 ? Cluster(id: id, members: m, keep: kept.isEmpty ? [m[0]] : kept, similarity: similarity) : nil
    }
}

enum Similarity {
    /// Native bursts, grouped by burstIdentifier; frames picked by iOS or the user are kept.
    static func bursts(_ items: [Item]) -> [Cluster] {
        Dictionary(grouping: items.filter { $0.burstID != nil }) { $0.burstID! }
            .compactMap { id, frames -> Cluster? in
                guard frames.count > 1 else { return nil }
                let ordered = frames.sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
                let picks = frames.filter { $0.burstPick || $0.isProtected }.map(\.id)
                return Cluster(id: id, members: ordered.map(\.id), keep: Set(picks.isEmpty ? [ordered[0].id] : picks), similarity: 1)
            }
            .sorted { $0.members.count > $1.members.count }
    }

    /// What can be grouped, oldest first.
    static func candidates(_ items: [Item], _ s: SimilaritySettings) -> [Item] {
        items
            .filter { $0.date != nil && ([.photo, .live, .screenshot].contains($0.kind) || (s.videos && $0.kind == .video)) }
            .sorted { $0.date! < $1.date! }
    }

    /// Index pairs of candidates taken at most `window` seconds apart.
    static func neighbors(_ cands: [Item], window: Double) -> [(Int, Int)] {
        var pairs: [(Int, Int)] = []
        for i in cands.indices {
            var j = i + 1
            while j < cands.count, cands[j].date!.timeIntervalSince(cands[i].date!) <= window { pairs.append((i, j)); j += 1 }
        }
        return pairs
    }

    /// Time window → missing fingerprints → pairs (copies, or the matcher) → union-find → groups.
    /// Returns nil groups when cancelled; computed fingerprints are always returned for the cache.
    // The dHash can't tell "slightly moved" from "different", so it only flags exact duplicates.
    static func analyze(_ items: [Item], _ assets: [String: PHAsset], _ s: SimilaritySettings,
                        cache: [String: Print], progress: @escaping (Double) -> Void) async -> (Groups?, [String: Print]) {
        let cands = candidates(items, s)
        let n = cands.count

        // 1. Time window: only neighbors less than N seconds apart are compared.
        let windowPairs = s.window > 0 ? neighbors(cands, window: s.window) : []
        let needed = s.window > 0 ? Set(windowPairs.flatMap { [$0.0, $0.1] }) : Set(0..<n)

        // 2. Missing fingerprints, one at a time: the analysis runs while the app is used, so it must stay light.
        // Prints made before the layout and palette signals existed are made again.
        var prints = cache.filter { assets[$0.key] != nil }
        let missing = needed.map { cands[$0] }
            .filter { item in prints[item.id].map { $0.modified != assets[item.id]?.modificationDate || $0.layout == nil } ?? true }
            .compactMap { assets[$0.id] }
        trace("similar: \(n) candidates, \(needed.count) in pairs, \(missing.count) fingerprints to compute")
        for (done, a) in missing.enumerated() {
            if Task.isCancelled { return (nil, prints) }
            if let p = await makePrint(a) { prints[a.localIdentifier] = p }
            if done % 10 == 0 { progress(Double(done) / Double(missing.count)) }
        }

        // 3. Similar pairs.
        let P = cands.map { prints[$0.id] }
        func link(_ i: Int, _ j: Int) -> Link? {
            guard (cands[i].kind == .video) == (cands[j].kind == .video), let a = P[i], let b = P[j],
                  let m = similarity(a, b, s) else { return nil }
            return Link(i: i, j: j, value: m.value, copy: m.copy)
        }
        var edges: [Link] = []
        if s.window > 0 {
            edges = windowPairs.compactMap { link($0.0, $0.1) }
        } else {
            // ponytail: global scan is O(n²) (~200M pairs for 20k photos), spread across cores.
            let rows = UnsafeMutableBufferPointer<[Link]>.allocate(capacity: n)
            rows.initialize(repeating: [])
            defer { _ = rows.deinitialize(); rows.deallocate() }
            let out = Unchecked(rows)       // each iteration writes its own slot
            DispatchQueue.concurrentPerform(iterations: n) { i in
                var row: [Link] = []
                for j in (i + 1)..<n { if let l = link(i, j) { row.append(l) } }
                out.value[i] = row
            }
            edges = rows.flatMap { $0 }
        }

        // 4. Union-find over copies, then over every match; the best item of each group.
        func cluster(_ c: (members: [Int], similarity: Double)) -> Cluster {
            let winner = best(c.members.map { (cands[$0], P[$0]) })
            let keep = Set([winner] + c.members.map { cands[$0] }.filter(\.isProtected).map(\.id))
            return Cluster(id: winner, members: c.members.map { cands[$0].id }, keep: keep, similarity: c.similarity)
        }
        let copies = components(edges.filter(\.copy), n)
        let copySets = Set(copies.map { Set($0.members) })
        let series = components(edges, n).filter { !copySets.contains(Set($0.members)) }
        let size = Dictionary(uniqueKeysWithValues: cands.map { ($0.id, $0.size) })
        let gain = { (g: Cluster) in g.members.filter { !g.keep.contains($0) }.reduce(Int64(0)) { $0 + (size[$1] ?? 0) } }
        return (Groups(duplicates: copies.map(cluster).sorted { gain($0) > gain($1) },
                       series: series.map(cluster).sorted { gain($0) > gain($1) }), prints)
    }

    private struct Link {
        let i: Int
        let j: Int
        let value: Double
        let copy: Bool
    }

    /// Connected components of the links, each with the lowest similarity along its links.
    private static func components(_ edges: [Link], _ n: Int) -> [(members: [Int], similarity: Double)] {
        var parent = Array(0..<n)
        var minSim: [Int: Double] = [:]
        func find(_ x: Int) -> Int {
            var x = x
            while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
            return x
        }
        for e in edges {
            let (ri, rj) = (find(e.i), find(e.j))
            let m = min(minSim[ri] ?? 1, minSim[rj] ?? 1, e.value)
            if ri != rj { parent[ri] = rj }
            minSim[rj] = m
        }
        var comps: [Int: Set<Int>] = [:]
        for e in edges { comps[find(e.i), default: []].formUnion([e.i, e.j]) }
        return comps.map { root, members in (members.sorted(), minSim[root] ?? 1) }
    }

    /// Favorite first, then sharpness, face quality, resolution, edited.
    // ponytail: weighted score instead of a strict lexicographic sort (two sharpness values are never exactly equal).
    static func best(_ members: [(Item, Print?)]) -> String {
        let maxSharp = max(members.compactMap { $0.1?.sharpness }.max() ?? 1, 1e-6)
        let maxPixels = Double(max(members.map { $0.0.width * $0.0.height }.max() ?? 1, 1))
        func score(_ m: (Item, Print?)) -> Double {
            (m.0.isFavorite ? 10 : 0)
                + Double((m.1?.sharpness ?? 0) / maxSharp)
                + Double(m.1?.faces ?? 0) * 0.8
                + Double(m.0.width * m.0.height) / maxPixels * 0.3
                + (m.0.edited ? 0.2 : 0)
        }
        return members.max { score($0) < score($1) }!.0.id
    }

    static func dot(_ a: Data, _ b: Data) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var r: Float = 0
        a.withUnsafeBytes { pa in b.withUnsafeBytes { pb in
            vDSP_dotpr(pa.bindMemory(to: Float.self).baseAddress!, 1, pb.bindMemory(to: Float.self).baseAddress!, 1,
                       &r, vDSP_Length(a.count / MemoryLayout<Float>.size))
        } }
        return r
    }

    /// Near-identical on all three signals (vision, layout, palette): a copy, whatever the matcher says.
    // Burst frames where the subject moved stay below it: on a real library, no such pair reached 0.96 on vision.
    static let copyFloor = [0.97, 0.97, 0.95]

    /// Mean similarity of two prints (shown on the group) and whether they are copies when they match, nil otherwise.
    static func similarity(_ a: Print, _ b: Print, _ s: SimilaritySettings) -> (value: Double, copy: Bool)? {
        guard a.hashes.count == b.hashes.count, !a.hashes.isEmpty else { return nil }
        let frames = Double(a.hashes.count)
        let h = zip(a.hashes, b.hashes).reduce(0.0) { $0 + 1 - Double(($1.0 ^ $1.1).nonzeroBitCount) / 64 } / frames
        let v = Double(dot(a.vector, b.vector)) / frames      // mean cosine similarity
        if h >= s.exact { return (max(h, v), true) }
        guard v >= copyFloor[0] || s.matcher.bestScore(vision: v) >= 0, let x = signals(a, b, vision: v) else { return nil }
        let copy = zip(x, copyFloor).allSatisfy { $0 >= $1 }
        return copy || s.matcher.matches(x) ? (v, copy) : nil
    }

    /// Vision, layout and palette similarities, averaged over frames. Prints without layout fall back on Vision alone.
    static func signals(_ a: Print, _ b: Print, vision: Double? = nil) -> [Double]? {
        guard a.hashes.count == b.hashes.count, !a.hashes.isEmpty else { return nil }
        let frames = a.hashes.count
        let v = vision ?? Double(dot(a.vector, b.vector)) / Double(frames)
        guard let la = a.layout, let lb = b.layout, let pa = a.palette, let pb = b.palette,
              la.count == lb.count, la.count == frames * 256 * 4, pa.count == pb.count, pa.count == frames * 64 * 4
        else { return [v, v, v] }
        var layout = 0.0, palette = 0.0
        la.withUnsafeBytes { ra in lb.withUnsafeBytes { rb in
            let x = ra.bindMemory(to: Float.self), y = rb.bindMemory(to: Float.self)
            for f in 0..<frames { layout += Double(correlation(x[(f * 256)..<(f * 256 + 256)], y[(f * 256)..<(f * 256 + 256)])) }
        } }
        pa.withUnsafeBytes { ra in pb.withUnsafeBytes { rb in
            let x = ra.bindMemory(to: Float.self), y = rb.bindMemory(to: Float.self)
            for f in 0..<frames { palette += Double(zip(x[(f * 64)..<(f * 64 + 64)], y[(f * 64)..<(f * 64 + 64)]).reduce(0) { $0 + min($1.0, $1.1) }) }
        } }
        return [v, layout / Double(frames), palette / Double(frames)]
    }

    /// Neighbors in time that both have a print, with their signals: the pool Calibration asks about.
    /// Exact duplicates are left out, they always match.
    static func pairs(_ items: [Item], _ prints: [String: Print], _ s: SimilaritySettings) -> [PhotoPair] {
        let cands = candidates(items, s)
        return neighbors(cands, window: s.window > 0 ? s.window : 30).compactMap { i, j in
            let (a, b) = (cands[i], cands[j])
            guard (a.kind == .video) == (b.kind == .video), let pa = prints[a.id], let pb = prints[b.id],
                  zip(pa.hashes, pb.hashes).contains(where: { $0 != $1 }), let x = signals(pa, pb) else { return nil }
            return PhotoPair(a: a.id, b: b.id, signals: x)
        }
    }

    // MARK: Fingerprints

    /// Vision runs synchronously; keep it off Swift's cooperative threads so the rest of the app never waits on it.
    static let visionQueue = DispatchQueue(label: "com.vassilidev.evictlib.vision", qos: .utility)

    static func makePrint(_ a: PHAsset) async -> Print? {
        var frames: [CGImage] = []
        if a.mediaType == .video {
            frames = await videoFrames(a)
        } else if let img = await image(a) {
            frames = [img]
        } else if Connection.isOnline, let img = await image(a, network: true) {
            frames = [img]
        }
        guard !frames.isEmpty else { return nil }
        let modified = a.modificationDate
        return await withCheckedContinuation { c in
            visionQueue.async { c.resume(returning: fingerprint(frames, modified: modified)) }
        }
    }

    // ponytail: no face-quality pass here (it doubled the cost); best() ranks on favorite, sharpness, resolution, edits.
    private static func fingerprint(_ frames: [CGImage], modified: Date?) -> Print? {
        var print = Print(modified: modified, hashes: [], vector: Data(), sharpness: 0, faces: nil)
        for f in frames {
            let fp = VNGenerateImageFeaturePrintRequest()
            fp.revision = VNGenerateImageFeaturePrintRequestRevision2
            try? VNImageRequestHandler(cgImage: f).perform([fp])
            guard let o = fp.results?.first, o.elementType == .float else { return nil }
            print.vector.append(o.data)
            print.hashes.append(dHash(f))
            print.sharpness += sharpness(f) / Float(frames.count)
            print.layout = (print.layout ?? Data()) + layout(f).withUnsafeBytes { Data($0) }
            print.palette = (print.palette ?? Data()) + palette(f).withUnsafeBytes { Data($0) }
        }
        return print
    }

    /// Without network: the small thumbnail Photos always keeps on device (instant, enough to fingerprint).
    /// With network: a real high-quality render, downloaded from iCloud if needed.
    static func image(_ a: PHAsset, side: CGFloat = 384, network: Bool = false) async -> CGImage? {
        try? await Cloud.request(stall: network ? Transformer.stall : nil) { moved, finish in
            let o = PHImageRequestOptions()
            o.deliveryMode = network ? .highQualityFormat : .fastFormat     // both call the handler exactly once
            o.isNetworkAccessAllowed = network
            o.resizeMode = .fast
            o.progressHandler = { p, _, _, _ in moved(p) }
            let id = PHImageManager.default().requestImage(for: a, targetSize: CGSize(width: side, height: side),
                                                           contentMode: .aspectFit, options: o) { img, _ in
                finish(img?.cgImage.map { .success($0) } ?? .failure(Transformer.Failure.noResource))
            }
            return { PHImageManager.default().cancelImageRequest(id) }
        }
    }

    static func videoFrames(_ a: PHAsset) async -> [CGImage] {
        guard let av = try? await Transformer.smallVideo(a) else { return [] }
        let g = AVAssetImageGenerator(asset: av)
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: 384, height: 384)
        var out: [CGImage] = []
        for f in [0.25, 0.5, 0.75] {
            if let r = try? await g.image(at: CMTime(seconds: a.duration * f, preferredTimescale: 600)) { out.append(r.image) }
        }
        return out.count == 3 ? out : []
    }

    /// dHash: 9×8 grayscale thumbnail, one bit per horizontal comparison.
    static func dHash(_ img: CGImage) -> UInt64 {
        let px = gray(img, 9, 8)
        var h: UInt64 = 0
        for y in 0..<8 { for x in 0..<8 { h = h << 1 | (px[y * 9 + x] < px[y * 9 + x + 1] ? 1 : 0) } }
        return h
    }

    /// Where light and shadow fall: 32×32 grayscale, Gaussian blur (5×5 binomial) against noise and small moves,
    /// halved to 16×16, then zero mean and unit norm so exposure and contrast changes cancel out.
    static func layout(_ img: CGImage) -> [Float] {
        let n = 32, src = gray(img, n, n).map(Float.init)
        let k: [Float] = [1, 4, 6, 4, 1]
        func at(_ a: [Float], _ x: Int, _ y: Int) -> Float { a[min(max(y, 0), n - 1) * n + min(max(x, 0), n - 1)] }
        var rows = [Float](repeating: 0, count: n * n), blurred = rows
        for y in 0..<n { for x in 0..<n { rows[y * n + x] = (0..<5).reduce(0) { $0 + k[$1] * at(src, x + $1 - 2, y) } / 16 } }
        for y in 0..<n { for x in 0..<n { blurred[y * n + x] = (0..<5).reduce(0) { $0 + k[$1] * at(rows, x, y + $1 - 2) } / 16 } }
        var out = [Float](repeating: 0, count: 256)
        for y in 0..<16 {
            for x in 0..<16 {
                let i = 2 * y * n + 2 * x
                out[y * 16 + x] = (blurred[i] + blurred[i + 1] + blurred[i + n] + blurred[i + n + 1]) / 4
            }
        }
        let mean = out.reduce(0, +) / 256
        out = out.map { $0 - mean }
        let norm = out.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return norm < 1e-3 ? [Float](repeating: 0, count: 256) : out.map { $0 / norm }
    }

    /// Best normalized cross-correlation of two layouts shifted by up to one cell (about 6 % of the frame).
    static func correlation(_ a: Slice<UnsafeBufferPointer<Float>>, _ b: Slice<UnsafeBufferPointer<Float>>) -> Float {
        let (oa, ob) = (a.startIndex, b.startIndex)
        let (flatA, flatB) = (!a.contains { $0 != 0 }, !b.contains { $0 != 0 })     // uniform frames, like black shots
        if flatA || flatB { return flatA && flatB ? 1 : 0 }
        var best: Float = -1
        for dy in -1...1 {
            for dx in -1...1 {
                var s: Float = 0, na: Float = 0, nb: Float = 0
                for y in max(0, -dy)..<min(16, 16 - dy) {
                    for x in max(0, -dx)..<min(16, 16 - dx) {
                        let p = a[oa + y * 16 + x], q = b[ob + (y + dy) * 16 + x + dx]
                        s += p * q; na += p * p; nb += q * q
                    }
                }
                if na > 0, nb > 0 { best = max(best, s / (na * nb).squareRoot()) }
            }
        }
        return best
    }

    /// Which colors: 8×8 histogram of chromaticity (r and g over r + g + b), so brightness doesn't move a pixel
    /// to another bin. Near-black pixels carry no color and are skipped.
    static func palette(_ img: CGImage) -> [Float] {
        let w = 32
        var px = [UInt8](repeating: 0, count: w * w * 4)
        px.withUnsafeMutableBytes { buf in
            let c = CGContext(data: buf.baseAddress, width: w, height: w, bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            c.interpolationQuality = .medium
            c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: w))
        }
        var hist = [Float](repeating: 0, count: 64), total: Float = 0
        for i in stride(from: 0, to: px.count, by: 4) {
            let r = Float(px[i]), g = Float(px[i + 1]), sum = r + g + Float(px[i + 2])
            guard sum >= 24 else { continue }
            hist[min(Int(r / sum * 8), 7) * 8 + min(Int(g / sum * 8), 7)] += 1
            total += 1
        }
        return total > 0 ? hist.map { $0 / total } : hist
    }

    /// Variance of the Laplacian on a 256×256 thumbnail: higher means sharper.
    static func sharpness(_ img: CGImage) -> Float {
        let w = 256
        let px = gray(img, w, w).map(Float.init)
        var sum: Float = 0, sum2: Float = 0
        for y in 1..<(w - 1) {
            for x in 1..<(w - 1) {
                let i = y * w + x
                let l = px[i - 1] + px[i + 1] + px[i - w] + px[i + w] - 4 * px[i]
                sum += l; sum2 += l * l
            }
        }
        let count = Float((w - 2) * (w - 2))
        return sum2 / count - (sum / count) * (sum / count)
    }

    /// Mean luminance 0–255 on a 64×64 thumbnail.
    static func luminance(_ img: CGImage) -> Float {
        let px = gray(img, 64, 64)
        return Float(px.reduce(0) { $0 + Int($1) }) / Float(px.count)
    }

    static func gray(_ img: CGImage, _ w: Int, _ h: Int) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: w * h)
        px.withUnsafeMutableBytes { buf in
            let c = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
            c.interpolationQuality = .medium
            c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return px
    }
}

/// What a photo is, from its local thumbnail: a document or receipt, too dark, or too blurry.
struct Insight: Codable {
    var modified: Date?
    var document = false
    var dark = false
    var blurry = false
}

enum Insights {
    // Vision's own classes for paper. Measured: a printed page scores 0.35–0.54, landscapes under 0.001.
    static let paper: Set<String> = ["document", "receipt", "printed_page", "handwriting", "newspaper", "ticket",
                                     "whiteboard", "sticky_note", "checkbook"]

    static func inspect(_ a: PHAsset) async -> Insight? {
        guard let img = await Similarity.image(a) else { return nil }
        let modified = a.modificationDate
        return await withCheckedContinuation { c in
            Similarity.visionQueue.async { c.resume(returning: inspect(img, modified: modified)) }
        }
    }

    // Measured on 256 px: sharp photos 520–2,600, heavy blur 2–8; pocket shots average 14–27 out of 255.
    // ponytail: fixed thresholds, conservative on purpose; nothing is pre-selected, so a miss costs nothing.
    static func inspect(_ img: CGImage, modified: Date?) -> Insight {
        let request = VNClassifyImageRequest()
        try? VNImageRequestHandler(cgImage: img).perform([request])
        let document = (request.results ?? []).contains { paper.contains($0.identifier) && $0.confidence >= 0.3 }
        let mean = Similarity.luminance(img)
        let judgeable = min(img.width, img.height) >= 200          // smaller thumbnails look blurry anyway
        let blurry = judgeable && mean >= 15 && Similarity.sharpness(img) < 15
        return Insight(modified: modified, document: document, dark: mean < 15, blurry: blurry)
    }
}
