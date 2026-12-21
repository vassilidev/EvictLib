import SwiftUI
import Photos

/// "Same shot?" questions about photos taken close together; the answers refit the matcher that finds series.
enum Calibration {
    static let questions = 12
    static let minimumPool = 4

    /// Mostly pairs the matcher is unsure about, a few clear ones on each side, never the same photo twice.
    static func pick(_ pool: [PhotoPair], _ matcher: Matcher, count: Int = questions) -> [PhotoPair] {
        let bands: [Range<Double>] = [0.35..<0.65, 0.15..<0.35, 0.65..<0.85, 0.05..<0.15, 0.85..<0.95, 0..<0.05, 0.95..<1.01]
        let order = [0, 1, 2, 0, 3, 4, 1, 2, 0, 5, 6]          // the uncertain band comes up most often
        var buckets = bands.map { band in pool.filter { band.contains(matcher.probability($0.signals)) }.shuffled() }
        var picked: [PhotoPair] = [], used = Set<String>()
        while picked.count < count, buckets.contains(where: { !$0.isEmpty }) {
            for b in order where picked.count < count {
                while let p = buckets[b].popLast() {
                    guard !used.contains(p.a), !used.contains(p.b) else { continue }
                    picked.append(p)
                    used.formUnion([p.a, p.b])
                    break
                }
            }
        }
        return picked
    }
}

/// Two photos, one above the other: same shot, different, or not sure. Nothing is deleted here.
struct CalibrationView: View {
    @Environment(Library.self) private var library
    @State private var questions: [PhotoPair]?
    @State private var answers: [Bool?] = []          // nil: not sure
    @State private var applied: Bool?                  // set when finished
    @State private var updating = true
    @State private var haptic = 0
    @State private var preloader = SwipePreloader()

    private var current: PhotoPair? {
        guard let questions, applied == nil, answers.count < questions.count else { return nil }
        return questions[answers.count]
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let applied {
                result(applied)
            } else if let q = current {
                VStack(spacing: 2) {
                    FullBleed(asset: library.assets[q.a]).id(q.a)
                    FullBleed(asset: library.assets[q.b]).id(q.b)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Two photos taken a few seconds apart")
            } else if questions != nil {
                GameOver(icon: "square.on.square", color: .indigo, title: "Nothing to Ask",
                         message: "Tuning needs photos taken a few seconds apart. Take a few, then try again.")
            }
        }
        .safeAreaInset(edge: .top) { if current != nil { bar } }
        .safeAreaInset(edge: .bottom) { if current != nil { controls } }
        .sensoryFeedback(.selection, trigger: haptic)
        .environment(\.colorScheme, .dark)      // photos on black, like the games
        .task {
            guard questions == nil else { return }
            let pool = library.pairs.filter { library.assets[$0.a] != nil && library.assets[$0.b] != nil }
            questions = Calibration.pick(pool, library.similarity.matcher)
        }
        .task(id: answers.count) {
            guard let questions else { return }
            let next = questions.dropFirst(answers.count).prefix(3).flatMap { [$0.a, $0.b] }
            preloader.prepare(next.compactMap { library.assets[$0] }.filter { $0.mediaType == .image })
        }
        .onDisappear { preloader.prepare([]) }
    }

    private var bar: some View {
        GameBar(title: "Same Shot?", subtitle: "Would you keep only one of them?") {
            Text("\(answers.count + 1)/\(questions?.count ?? 0)")
                .accessibilityLabel("Question \(answers.count + 1) of \(questions?.count ?? 0)")
        }
    }

    private var controls: some View {
        HStack(spacing: 4) {
            Button { answers.removeLast() } label: {
                Image(systemName: "arrow.uturn.backward").font(.title3.weight(.semibold)).frame(width: 52, height: 56)
                    .contentShape(Capsule())
            }
            .disabled(answers.isEmpty)
            .accessibilityLabel("Previous Question")
            answerButton("Different", icon: "xmark", tint: .red, answer: false)
            answerButton("Not Sure", icon: nil, tint: .primary, answer: nil)
            answerButton("Same", icon: "checkmark", tint: .green, answer: true)
        }
        .buttonStyle(PressStyle())
        .padding(6)
        .glassBackground(Capsule(), interactive: true)
        .padding(.horizontal, 12)
        .padding(.bottom, 14)
    }

    private func answerButton(_ title: String, icon: String?, tint: Color, answer: Bool?) -> some View {
        Button {
            answers.append(answer)
            haptic += 1
            if answers.count == questions?.count { finish() }
        } label: {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon).foregroundStyle(tint) }
                Text(title).foregroundStyle(.primary)
            }
            .font(.headline).lineLimit(1).minimumScaleFactor(0.75)
            .padding(.horizontal, 10)
            .frame(minHeight: 56)
            .contentShape(Capsule())
        }
    }

    private func finish() {
        let given = zip(questions ?? [], answers).compactMap { q, a in a.map { (signals: q.signals, same: $0) } }
        let enough = given.count >= 3
        if enough { library.calibrate(given) }
        withAnimation { applied = enough }
    }

    @ViewBuilder private func result(_ applied: Bool) -> some View {
        if applied {
            let groups = library.series.count
            GameOver(icon: "checkmark.seal.fill", color: .indigo, title: "Tuned",
                     message: updating ? "Updating your groups…"
                        : groups == 0 ? "No series for now. New photos are grouped the way you answered."
                        : "Bursts now shows \(groups) series of look-alikes.")
                .task {
                    // The matcher change restarts the grouping after a short delay; wait for it to end.
                    try? await Task.sleep(for: .seconds(1))
                    while library.analysis != nil { try? await Task.sleep(for: .milliseconds(200)) }
                    updating = false
                }
        } else {
            GameOver(icon: "questionmark.circle", color: .indigo, title: "Nothing Changed",
                     message: "Answer at least 3 questions with Same or Different to tune the groups.")
        }
    }
}

/// The offer at the top of Bursts, until the user has tuned the matcher once.
struct CalibrationOffer: View {
    let start: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "wand.and.sparkles")
                .font(.title2).foregroundStyle(.indigo)
                .frame(width: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Tune Series Detection").font(.headline)
                Text("Answer \(Calibration.questions) quick “same shot?” questions so the groups match what you would keep.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button("Start", action: start)
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).tint(.indigo)
                    .padding(.top, 4)
            }
        }
        .padding(.vertical, 6)
    }
}
