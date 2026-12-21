import Foundation
import Photos
import Testing
@testable import EvictLib

@Test func compressionSkipsWhatWouldNotShrink() {
    let c = Compression()   // 1080p ≈ 8 Mbit/s
    #expect(c.gain(Item(id: "heavy", kind: .video, size: 400_000_000, duration: 60)) == 340_000_000)
    #expect(c.gain(Item(id: "light", kind: .video, size: 60_000_000, duration: 60)) == 0)
    #expect(c.gain(Item(id: "jpeg", kind: .photo, size: 4_000_000, uti: "public.jpeg", width: 4000, height: 3000)) == 2_000_000)
    let heic = Item(id: "heic", kind: .photo, size: 2_000_000, uti: "public.heic", width: 4000, height: 3000)
    #expect(c.gain(heic) == 0)
    var resize = c
    resize.photoMaxSide = 2000
    #expect(resize.gain(heic) == 1_500_000)
    #expect(c.gain(Item(id: "live", kind: .live, size: 5_000_000, uti: "public.jpeg")) == 0)
    // Spatial, Cinematic and animated items would lose a view, the focus track or frames.
    #expect(c.gain(Item(id: "cinematic", kind: .video, size: 400_000_000, duration: 60, layered: true)) == 0)
    #expect(resize.gain(Item(id: "spatial", kind: .photo, size: 2_000_000, uti: "public.heic",
                             width: 4000, height: 3000, layered: true)) == 0)
}

@Test func burstsKeepPicksAndFavorites() {
    let t = Date(timeIntervalSince1970: 0)
    func frame(_ id: String, _ s: Double, pick: Bool = false, fav: Bool = false) -> Item {
        Item(id: id, kind: .burst, size: 1, date: t.addingTimeInterval(s), isFavorite: fav, burstID: "B", burstPick: pick)
    }
    let picked = Similarity.bursts([frame("a", 0), frame("b", 1, pick: true), frame("c", 2, fav: true)])
    #expect(picked.count == 1)
    #expect(picked[0].keep == ["b", "c"])
    #expect(Similarity.bursts([frame("a", 1), frame("b", 0)])[0].keep == ["b"])     // no pick: keep the first frame
    #expect(Similarity.bursts([frame("single", 0)]).isEmpty)
}

@Test func bestItemFavoriteThenSharpness() {
    let sharp = Print(modified: nil, hashes: [0], vector: Data(), sharpness: 100, faces: nil)
    let blurry = Print(modified: nil, hashes: [0], vector: Data(), sharpness: 10, faces: nil)
    let a = Item(id: "a", kind: .photo, size: 1, width: 10, height: 10)
    let b = Item(id: "b", kind: .photo, size: 1, width: 10, height: 10, isFavorite: true)
    #expect(Similarity.best([(a, sharp), (Item(id: "c", kind: .photo, size: 1, width: 10, height: 10), blurry)]) == "a")
    #expect(Similarity.best([(a, sharp), (b, blurry)]) == "b")
}

@Test func clusteringRespectsWindowAndThresholds() async {
    func unit(_ axis: Int) -> Data {
        var v = [Float](repeating: 0, count: 768)
        v[axis] = 1
        return v.withUnsafeBytes { Data($0) }
    }
    let t = Date(timeIntervalSince1970: 0)
    let items = [
        Item(id: "a", kind: .photo, size: 3, date: t),
        Item(id: "b", kind: .photo, size: 2, date: t.addingTimeInterval(1)),        // same scene as a
        Item(id: "c", kind: .photo, size: 1, date: t.addingTimeInterval(100)),      // same scene, far away in time
        Item(id: "d", kind: .photo, size: 1, date: t.addingTimeInterval(2)),        // different scene, same dHash as a
    ]
    func scene(_ hash: UInt64, _ vector: Data, sharpness: Float) -> Print {
        let flat = [Float](repeating: 1 / 16, count: 256).withUnsafeBytes { Data($0) }       // unit norm
        let colors = [Float](repeating: 1 / 64, count: 64).withUnsafeBytes { Data($0) }
        return Print(modified: nil, hashes: [hash], vector: vector, sharpness: sharpness, faces: nil, layout: flat, palette: colors)
    }
    let cache = [
        "a": scene(1, unit(0), sharpness: 1),
        "b": scene(2, unit(0), sharpness: 2),
        "c": scene(3, unit(0), sharpness: 1),
        "d": scene(1, unit(1), sharpness: 1),
    ]
    let assets = Dictionary(uniqueKeysWithValues: items.map { ($0.id, PHAsset()) })

    var s = SimilaritySettings()
    s.exact = 0.99                                  // d only matches a through the dHash
    let (windowed, _) = await Similarity.analyze(items, assets, s, cache: cache) { _ in }
    #expect(windowed?.duplicates.map { Set($0.members) } == [["a", "b", "d"]])
    #expect(windowed?.duplicates.first?.keep == ["b"])      // the sharpest
    #expect(windowed?.series.isEmpty == true)                // the same group is not shown twice

    s.exact = 1.01                                  // dHash disabled
    s.window = 0                                    // global scan: c joins a and b
    let (global, _) = await Similarity.analyze(items, assets, s, cache: cache) { _ in }
    #expect(global?.duplicates.map { Set($0.members) } == [["a", "b", "c"]])
}

@Test func copiesGoToDuplicatesLookAlikesToSeries() async {
    /// Unit vector at `cosine` from axis 0, so two of them compare exactly as wanted.
    func vision(_ cosine: Float) -> Data {
        var v = [Float](repeating: 0, count: 768)
        v[0] = cosine
        v[1] = (1 - cosine * cosine).squareRoot()
        return v.withUnsafeBytes { Data($0) }
    }
    let flat = [Float](repeating: 1 / 16, count: 256).withUnsafeBytes { Data($0) }
    let colors = [Float](repeating: 1 / 64, count: 64).withUnsafeBytes { Data($0) }
    func print(_ hash: UInt64, _ v: Data) -> Print {
        Print(modified: nil, hashes: [hash], vector: v, sharpness: 1, faces: nil, layout: flat, palette: colors)
    }
    let t = Date(timeIntervalSince1970: 0)
    let items = ["a", "a2", "b", "c", "d"].enumerated().map { n, id in
        Item(id: id, kind: .photo, size: 1, date: t.addingTimeInterval(Double(n)))
    }
    let cache = [
        "a": print(1, vision(1)),
        "a2": print(2, vision(0.995)),      // a copy of a
        "b": print(3, vision(0.93)),        // same moment, the subject moved
        "c": print(4, vision(0.2)),         // something else
        "d": print(5, vision(0.2)),         // a copy of c, alone with it
    ]
    let assets = Dictionary(uniqueKeysWithValues: items.map { ($0.id, PHAsset()) })
    var s = SimilaritySettings()
    s.window = 1.5
    let (groups, _) = await Similarity.analyze(items, assets, s, cache: cache) { _ in }
    #expect(Set(groups?.duplicates.map { Set($0.members) } ?? []) == [["a", "a2"], ["c", "d"]])
    #expect(groups?.series.map { Set($0.members) } == [["a", "a2", "b"]])

    // Calibrating can't hide copies: a matcher that refuses everything still finds them.
    s.matcher = Matcher(weights: [30, 10, 10], bias: -100)
    let (strict, _) = await Similarity.analyze(items, assets, s, cache: cache) { _ in }
    #expect(Set(strict?.duplicates.map { Set($0.members) } ?? []) == [["a", "a2"], ["c", "d"]])
    #expect(strict?.series.isEmpty == true)
}

