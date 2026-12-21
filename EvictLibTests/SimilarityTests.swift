import Foundation
import UIKit
import Testing
@testable import EvictLib

private func render(_ draw: (CGContext) -> Void) -> CGImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: CGSize(width: 300, height: 400), format: format).image { draw($0.cgContext) }.cgImage!
}

/// A sky, a hill and a sun; `light` darkens or brightens the whole frame like another exposure would.
private func landscape(light: CGFloat = 1, sunX: CGFloat = 200) -> CGImage {
    render { c in
        UIColor(red: 0.35 * light, green: 0.6 * light, blue: 0.95 * light, alpha: 1).setFill()
        c.fill(CGRect(x: 0, y: 0, width: 300, height: 400))
        UIColor(red: 0.2 * light, green: 0.55 * light, blue: 0.2 * light, alpha: 1).setFill()
        c.fillEllipse(in: CGRect(x: -100, y: 220, width: 500, height: 400))
        UIColor(red: 1 * light, green: 0.85 * light, blue: 0.3 * light, alpha: 1).setFill()
        c.fillEllipse(in: CGRect(x: sunX, y: 50, width: 60, height: 60))
    }
}

private func portrait() -> CGImage {
    render { c in
        UIColor(red: 0.5, green: 0.15, blue: 0.1, alpha: 1).setFill()
        c.fill(CGRect(x: 0, y: 0, width: 300, height: 400))
        UIColor(red: 0.95, green: 0.8, blue: 0.7, alpha: 1).setFill()
        c.fillEllipse(in: CGRect(x: 90, y: 60, width: 120, height: 160))
        UIColor(white: 0.1, alpha: 1).setFill()
        c.fill(CGRect(x: 40, y: 260, width: 220, height: 140))
    }
}

private func correlation(_ a: [Float], _ b: [Float]) -> Float {
    a.withUnsafeBufferPointer { x in b.withUnsafeBufferPointer { y in Similarity.correlation(x[...], y[...]) } }
}

private func overlap(_ a: [Float], _ b: [Float]) -> Float { zip(a, b).reduce(0) { $0 + min($1.0, $1.1) } }

@Test func layoutIgnoresLightingButNotTheScene() {
    let base = Similarity.layout(landscape())
    #expect(correlation(base, Similarity.layout(landscape(light: 0.55))) > 0.98)
    #expect(correlation(base, Similarity.layout(landscape(sunX: 205))) > 0.95)          // slight move
    #expect(correlation(base, Similarity.layout(portrait())) < 0.6)
}

@Test func paletteIgnoresBrightnessButNotColors() {
    let base = Similarity.palette(landscape())
    #expect(overlap(base, Similarity.palette(landscape(light: 0.6))) > 0.85)
    #expect(overlap(base, Similarity.palette(portrait())) < 0.4)
}

@Test func uniformFramesMatchEachOtherOnly() {
    let black = Similarity.layout(render { c in UIColor.black.setFill(); c.fill(CGRect(x: 0, y: 0, width: 300, height: 400)) })
    #expect(correlation(black, black) == 1)
    #expect(correlation(black, Similarity.layout(landscape())) == 0)
}

@Test func defaultMatcherNeedsTheSignalsToAgree() {
    let m = Matcher()
    #expect(m.matches([0.97, 0.97, 0.97]))          // same shot
    #expect(m.matches([0.9, 0.9, 0.9]))             // prints without layout fall back on Vision alone
    #expect(!m.matches([0.75, 0.2, 0.68]))          // saved together, different pictures
    #expect(!m.matches([0.93, 0.3, 0.6]))           // same subject, another framing
    #expect(!m.matches([0.79, 0.93, 0.91]))         // unrelated photos at their closest
}

@Test func bestScoreBoundsTheScore() {
    let m = Matcher(weights: [25, 14, 6], bias: 0.7)
    for s in [[0.8, 0.1, 0.9], [0.95, 1, 1], [0.6, 0.5, 0.2]] {
        #expect(m.bestScore(vision: s[0]) >= m.score(s))
    }
}

@Test func fitLearnsWhatTheUserCallsTheSameShot() {
    let closeButDimmer = [0.82, 0.93, 0.92]
    #expect(!Matcher().matches(closeButDimmer))
    let answers: [(signals: [Double], same: Bool)] = [
        ([0.82, 0.93, 0.92], true), ([0.83, 0.95, 0.9], true), ([0.81, 0.92, 0.94], true),
        ([0.82, 0.45, 0.6], false), ([0.84, 0.5, 0.55], false),
        ([0.6, 0.5, 0.5], false), ([0.97, 0.98, 0.97], true),
    ]
    let m = Matcher.fit(answers)
    #expect(m.matches(closeButDimmer))
    #expect(!m.matches([0.82, 0.45, 0.6]))
    #expect(!m.matches([0.5, 0.4, 0.5]))
    #expect(m.weights.allSatisfy { $0 >= 0 })
    #expect(Matcher.fit([]) == Matcher())
}

@Test func fitStaysSaneWhenEveryAnswerIsDifferent() {
    let duplicates = [[0.98, 0.99, 0.97], [0.97, 0.98, 0.98], [0.99, 0.99, 0.99], [0.96, 0.97, 0.98], [0.98, 0.96, 0.97], [0.97, 0.99, 0.96]]
    let unrelated = [[0.6, 0.4, 0.5], [0.7, 0.3, 0.6], [0.55, 0.5, 0.45], [0.75, 0.2, 0.7], [0.65, 0.35, 0.5], [0.5, 0.6, 0.4]]
    let answers = (duplicates + unrelated).map { (signals: $0, same: false) }
    let m = Matcher.fit(answers)
    #expect(m.weights.allSatisfy { (0...60).contains($0) })
    #expect((-15...5).contains(m.bias))
    #expect(m.bias < Matcher().bias)                                     // stricter than before
    #expect(unrelated.allSatisfy { !m.matches($0) })
    #expect(m.probability([0.98, 0.98, 0.98]) < Matcher().probability([0.98, 0.98, 0.98]))
}

@Test func fitIsTheSameWhateverTheOrder() {
    let answers: [(signals: [Double], same: Bool)] = [([0.84, 0.9, 0.9], true), ([0.95, 0.3, 0.5], false), ([0.7, 0.8, 0.8], false)]
    let a = Matcher.fit(answers), b = Matcher.fit(answers.reversed())
    #expect(zip(a.weights + [a.bias], b.weights + [b.bias]).allSatisfy { abs($0 - $1) < 1e-6 })
}

@Test func calibrationAsksMostlyUncertainPairsNeverTheSamePhotoTwice() {
    let m = Matcher()
    let pool = (0..<60).map { i in
        let v = 0.6 + Double(i % 20) * 0.02                                  // 0.60 … 0.98
        return PhotoPair(a: "a\(i)", b: "b\(i)", signals: [v, v, v])
    } + [PhotoPair(a: "a14", b: "c", signals: [0.88, 0.88, 0.88])]      // shares a photo with an uncertain pair
    let picked = Calibration.pick(pool, m)
    #expect(picked.count == Calibration.questions)
    let photos = picked.flatMap { [$0.a, $0.b] }
    #expect(Set(photos).count == photos.count)
    let unsure = picked.filter { (0.15..<0.85).contains(m.probability($0.signals)) }
    #expect(unsure.count >= picked.count / 2)
    #expect(Calibration.pick([], m).isEmpty)
}

@Test func settingsSurviveARelaunch() throws {
    var s = SimilaritySettings()
    s.matcher = Matcher(weights: [20, 12, 8], bias: 1.5)
    s.calibrated = Date(timeIntervalSince1970: 1_000)
    let data = try PropertyListEncoder().encode(s)
    #expect(try PropertyListDecoder().decode(SimilaritySettings.self, from: data) == s)
}
