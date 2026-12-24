import SwiftUI
import Photos
import AVFoundation
import UserNotifications

// MARK: Live Photos to stills

struct LiveView: View {
    @Environment(Library.self) private var library
    @State private var selection: Set<String> = []

    var body: some View {
        let lives = library.items.filter { $0.kind == .live && $0.liveGain > 0 }.sorted { $0.liveGain > $1.liveGain }
        ScrollView {
            note("Keeps the photo and drops the motion. Date, location, favorite, albums and EXIF are preserved.")
            SelectableGrid(items: lives, selection: $selection, caption: { "−" + $0.liveGain.fileSize })
        }
        .navigationTitle("Live Photos")
        .toolbar { SelectAllButton(ids: lives.map(\.id), selection: $selection) }
        .safeAreaInset(edge: .bottom) {
            ActionBar(verb: "Convert", actions: actions(selection, .still)) { selection = [] }
        }
    }
}

func note(_ text: String) -> some View {
    Text(text)
        .font(.footnote).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal).padding(.bottom, 8)
}

// MARK: Categories (recordings, screenshots, documents, failed photos, app media)

/// A category to clean: pick items, delete them in one confirmation. Nothing is pre-selected.
struct PickView: View {
    let title: String
    var note: String? = nil
    let items: [Item]
    var caption: (Item) -> String? = { _ in nil }
    @State private var selection: Set<String> = []

    var body: some View {
        ScrollView {
            if let note { Text(note).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal).padding(.bottom, 8) }
            SelectableGrid(items: items, selection: $selection, caption: caption)
        }
        .overlay { if items.isEmpty { ContentUnavailableView("Nothing Here", systemImage: "checkmark.seal") } }
        .navigationTitle(title)
        .toolbar { SelectAllButton(ids: items.map(\.id), selection: $selection) }
        .safeAreaInset(edge: .bottom) {
            ActionBar(verb: "Delete", actions: actions(selection, .delete)) { selection = [] }
        }
    }
}

/// Screenshots, oldest first, with an age filter: old ones are rarely worth keeping.
struct ScreenshotsView: View {
    enum Age: Int, CaseIterable, Identifiable {
        case all = 0, month = 1, halfYear = 6, year = 12
        var id: Self { self }
        var label: String { switch self { case .all: "All"; case .month: "1 Month+"; case .halfYear: "6 Months+"; case .year: "1 Year+" } }
    }
    @Environment(Library.self) private var library
    @State private var age = Age.month

    var body: some View {
        let cutoff = Calendar.current.date(byAdding: .month, value: -age.rawValue, to: .now)!
        let shots = library.items
            .filter { $0.kind == .screenshot && !$0.isProtected && (age == .all || ($0.date ?? .now) < cutoff) }
            .sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
        PickView(title: "Screenshots", note: "Oldest first. \(shots.count) screenshots, \(shots.totalSize.fileSize).", items: shots)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Picker("Age", selection: $age) { ForEach(Age.allCases) { Text($0.label).tag($0) } }
                    } label: { Label(age.label, systemImage: "calendar") }
                }
            }
    }
}

/// Media apps saved into their own albums, biggest app first.
struct AppsView: View {
    @Environment(Library.self) private var library

    var body: some View {
        let apps = Dictionary(grouping: library.items.filter { $0.app != nil && !$0.isFavorite }) { $0.app! }
            .map { (name: $0.key, items: $0.value) }
            .sorted { $0.items.totalSize > $1.items.totalSize }
        List {
            Section {
                ForEach(apps, id: \.name) { app in
                    NavigationLink {
                        PickView(title: app.name, note: "Saved by \(app.name) into its album. Albums created by apps don't protect their items.",
                                 items: app.items)
                    } label: {
                        LabeledContent {
                            Text(app.items.totalSize.fileSize).monospacedDigit()
                        } label: {
                            Text(app.name)
                            Text("\(app.items.count) items").monospacedDigit()
                        }
                    }
                }
            } footer: {
                Text("Only apps that save into an album of their own name show up here.")
            }
        }
        .overlay { if apps.isEmpty { ContentUnavailableView("No App Albums", systemImage: "app.dashed") } }
        .navigationTitle("From Apps")
    }
}

// MARK: Compression

struct CompressView: View {
    @Environment(Library.self) private var library
    @State private var selection: Set<String> = []
    @State private var previewing: Item?
    @State private var showSettings = false

    var body: some View {
        let c = library.compression
        let candidates = library.items.filter { c.gain($0) > 0 }.sorted { c.gain($0) > c.gain($1) }
        ScrollView {
            note("Videos to HEVC \(c.preset.rawValue)\(c.normalSpeed ? ", slow-mo at normal speed" : ""). Photos to HEIC\(c.photoMaxSide.map { " at \($0) px" } ?? ""). Touch and hold an item to compare before and after. In Photos, sort by Date Captured to find each new version in its place.")
            SelectableGrid(items: candidates, selection: $selection, caption: { "−" + c.gain($0).fileSize }) { previewing = $0 }
        }
        .navigationTitle("Compress")
        .toolbar {
            SelectAllButton(ids: candidates.map(\.id), selection: $selection)
            Button("Settings", systemImage: "slider.horizontal.3") { showSettings = true }
        }
        .sheet(isPresented: $showSettings) { CompressionSettingsForm() }
        .safeAreaInset(edge: .bottom) {
            ActionBar(verb: "Compress", actions: actions(selection, .compress(c))) { selection = [] }
        }
        .sheet(item: $previewing) { CompressionPreview(item: $0, compression: c) }
    }
}

struct CompressionSettingsForm: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var library = library
        NavigationStack {
            Form {
                Section("Videos") {
                    Picker("Resolution", selection: $library.compression.preset) {
                        ForEach(Compression.Preset.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Toggle("Slow-Mo to Normal Speed", isOn: $library.compression.normalSpeed)
                }
                Section {
                    Picker("Maximum Size", selection: $library.compression.photoMaxSide) {
                        Text("Original").tag(Int?.none)
                        Text("2048 px").tag(Int?.some(2048))
                        Text("1440 px").tag(Int?.some(1440))
                    }
                } header: {
                    Text("Photos")
                } footer: {
                    Text("JPEG, PNG and ProRAW become HEIC. Videos already below the target bitrate are skipped. Best done while charging.")
                }
            }
            .navigationTitle("Compression")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
        .presentationDetents([.medium, .large])
    }
}

struct CompressionPreview: View {
    @Environment(Library.self) private var library
    let item: Item
    let compression: Compression
    @State private var result: (before: CGImage?, after: CGImage?, size: Int64)?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                if let result {
                    Text("\(item.size.fileSize) → \(result.size.fileSize)").font(.title2.bold())
                    side("Before", result.before)
                    side("After", result.after)
                } else if let error {
                    ContentUnavailableView("Preview Failed", systemImage: "exclamationmark.triangle", description: Text(error))
                } else {
                    ProgressView("Compressing…").padding(.top, 80)
                }
            }
            .padding()
            .navigationTitle("Before & After")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.large])
        .task(id: Connection.shared.online) {
            guard result == nil, let asset = library.assets[item.id] else { return }
            error = nil
            do { result = try await Transformer.preview(asset, compression) }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private func side(_ label: String, _ img: CGImage?) -> some View {
        VStack(alignment: .leading) {
            Text(label).font(.headline)
            if let img { Image(decorative: img, scale: 1).resizable().scaledToFit() }
        }
    }
}

// MARK: Duplicates and bursts

enum ClusterMode { case duplicates, bursts }

/// Duplicates: near-identical copies, the extras pre-selected. Bursts: native bursts and series of look-alikes,
/// nothing selected for the user.
struct ClustersView: View {
    @Environment(Library.self) private var library
    let mode: ClusterMode
    @State private var selection: Set<String> = []
    @State private var seen: Set<String> = []
    @State private var showSettings = false
    @State private var calibrating = false
    @State private var viewing: Cluster?

    var body: some View {
        let analyzed = library.duplicates != nil
        let clusters = mode == .bursts ? library.allBursts : (library.duplicates ?? [])
        // Only series depend on the matcher, so tuning lives with bursts.
        let canTune = mode == .bursts && analyzed && library.pairs.count >= Calibration.minimumPool
        let percent = (library.analysis ?? 0).formatted(.percent.precision(.fractionLength(0)))
        List {
            if canTune && library.similarity.calibrated == nil && !library.series.isEmpty {
                Section { CalibrationOffer { calibrating = true } }
            }
            Section {
                if !analyzed {
                    ProgressView(mode == .bursts ? "Looking for series… \(percent)" : "Analyzing photos… \(percent)",
                                 value: library.analysis ?? 0)
                } else if clusters.isEmpty {
                    empty(canTune: canTune)
                }
                ForEach(clusters) { c in
                    ClusterRow(cluster: c, picksBest: mode == .duplicates, selection: $selection) { viewing = c }
                }
            } footer: {
                if mode == .bursts && !clusters.isEmpty {
                    Text("Nothing is selected for you. Tap the photos to delete, or View to see a group full screen.")
                }
            }
        }
        .navigationTitle(mode == .bursts ? "Bursts" : "Duplicates")
        .toolbar { Button("Settings", systemImage: "slider.horizontal.3") { showSettings = true } }
        .safeAreaInset(edge: .bottom) {
            ActionBar(verb: "Delete", actions: actions(selection, .delete)) { selection = [] }
        }
        .sheet(isPresented: $showSettings) { SimilaritySettingsForm() }
        .fullScreenCover(isPresented: $calibrating) { CalibrationView() }
        .fullScreenCover(item: $viewing) { ClusterViewer(cluster: $0, selection: $selection) }
        // Copies: every item but the best one is pre-selected, once per group, so a refresh never resets a change.
        .task(id: clusters.map { [$0.id] + $0.keep.sorted() }) {
            guard mode == .duplicates else { return }
            for c in clusters where !seen.contains(c.id) {
                selection.formUnion(library.extras(c))
                selection.subtract(c.keep)          // it may have been an extra of an earlier version of the group
            }
            for c in clusters where selection.isSuperset(of: c.members) { selection.subtract(c.keep) }
            seen.formUnion(clusters.map(\.id))
        }
    }

    @ViewBuilder private func empty(canTune: Bool) -> some View {
        if mode == .duplicates {
            ContentUnavailableView("No Duplicates", systemImage: "square.on.square",
                                   description: Text("No identical copies found. Look-alikes taken seconds apart are in Bursts."))
        } else {
            ContentUnavailableView {
                Label("Nothing Found", systemImage: "square.stack.3d.down.right")
            } description: {
                if canTune { Text("Photos taken seconds apart didn't look alike enough. Tell EvictLib what you consider the same shot.") }
            } actions: {
                if canTune {
                    Button("Tune Series Detection") { calibrating = true }
                        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).tint(.indigo)
                }
            }
        }
    }
}

struct ClusterRow: View {
    @Environment(Library.self) private var library
    let cluster: Cluster
    var picksBest = true
    @Binding var selection: Set<String>
    var view: () -> Void = {}

    var body: some View {
        let items = cluster.members.compactMap { library.byID[$0] }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(picksBest ? "\(items.count) items · \(Int((cluster.similarity * 100).rounded()))% similar" : summary(items))
                    .font(.subheadline.bold())
                Spacer()
                if picksBest {
                    Button("Keep Best") {
                        selection.subtract(cluster.members)
                        selection.formUnion(library.extras(cluster))
                    }
                    .buttonStyle(.borderless).font(.subheadline)
                } else {
                    Button("View", action: view).buttonStyle(.borderless).font(.subheadline)
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(items) { item in
                        AssetCell(item: item, selected: selection.contains(item.id), best: picksBest && cluster.keep.contains(item.id),
                                  onTap: { selection.formSymmetricDifference([item.id]) })
                            .frame(width: 110)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    /// "6 photos · 4 sec": how many, and over how long.
    private func summary(_ items: [Item]) -> String {
        let count = "\(items.count) \(items.contains(where: \.isVideo) ? "items" : "photos")"
        let dates = items.compactMap(\.date)
        guard let first = dates.min(), let last = dates.max(), last.timeIntervalSince(first) >= 1 else { return count }
        let span = Duration.seconds(last.timeIntervalSince(first).rounded())
        return "\(count) · \(span.formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2)))"
    }
}

/// A group full screen, one item at a time, to pick what goes. Nothing is selected for the user.
struct ClusterViewer: View {
    @Environment(Library.self) private var library
    let cluster: Cluster
    @Binding var selection: Set<String>
    @State private var current: String?
    @State private var playing: Item?
    @State private var haptic = 0
    @State private var preloader = SwipePreloader()

    var body: some View {
        let items = cluster.members.compactMap { library.byID[$0] }
        let index = items.firstIndex { $0.id == current } ?? 0
        ZStack {
            Color.black.ignoresSafeArea()
            TabView(selection: $current) {
                ForEach(items) { item in
                    FullBleed(asset: library.assets[item.id], fit: true)
                        .tag(item.id as String?)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(item.kind.rawValue), \(item.size.fileSize)")
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
        }
        .safeAreaInset(edge: .top) {
            if !items.isEmpty {
                GameBar(title: "\(index + 1) of \(items.count)", subtitle: facts(items[index])) {
                    let picked = items.filter { selection.contains($0.id) }.count
                    if picked > 0 { Text("\(picked) selected") }
                }
            }
        }
        .safeAreaInset(edge: .bottom) { if !items.isEmpty { controls(items, items[index]) } }
        .sensoryFeedback(.selection, trigger: haptic)
        .environment(\.colorScheme, .dark)      // photos on black, like the games
        .onAppear { if current == nil { current = items.first?.id } }
        .task(id: current) {
            let near = items.indices.filter { abs($0 - index) <= 1 }.map { items[$0] }
            preloader.prepare(near.compactMap { library.assets[$0.id] }.filter { $0.mediaType == .image })
        }
        .onDisappear { preloader.prepare([]) }
        .fullScreenCover(item: $playing) { item in
            if let asset = library.assets[item.id] { PlayerView(asset: asset) }
        }
    }

    private func controls(_ items: [Item], _ item: Item) -> some View {
        let selected = selection.contains(item.id)
        return VStack(spacing: 10) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(items) { i in
                            Button { withAnimation { current = i.id } } label: {
                                Thumbnail(asset: library.assets[i.id], side: 120)
                                    .frame(width: 46, height: 46)
                                    .clipShape(.rect(cornerRadius: 6))
                                    .overlay {
                                        if selection.contains(i.id) {
                                            RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.35))
                                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, .blue)
                                        }
                                    }
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 6).strokeBorder(.white, lineWidth: i.id == item.id ? 2 : 0)
                                    }
                            }
                            .buttonStyle(.plain)
                            .id(i.id)
                            .accessibilityLabel("Item \((items.firstIndex { $0.id == i.id } ?? 0) + 1)")
                            .accessibilityAddTraits(selection.contains(i.id) ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .onChange(of: item.id) { withAnimation { proxy.scrollTo(item.id, anchor: .center) } }
            }
            HStack(spacing: 10) {
                if item.isPlayable {
                    Button { playing = item } label: {
                        Image(systemName: "play.fill").font(.title3.weight(.semibold)).frame(width: 56, height: 56)
                    }
                    .buttonStyle(PressStyle())
                    .glassBackground(Circle(), interactive: true)
                    .accessibilityLabel("Play")
                }
                Button {
                    selection.formSymmetricDifference([item.id])
                    haptic += 1
                } label: {
                    Label(selected ? "Selected" : "Select", systemImage: selected ? "checkmark.circle.fill" : "circle")
                        .font(.headline)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, selected ? Color.blue : Color.white)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .contentShape(Capsule())
                }
                .buttonStyle(PressStyle())
                .glassBackground(Capsule(), interactive: true)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            .padding(.horizontal, 16)
        }
        .padding(.bottom, 8)
    }

    private func facts(_ item: Item) -> String {
        [item.size.fileSize, item.date?.formatted(date: .omitted, time: .standard)].compactMap { $0 }.joined(separator: " · ")
    }
}

struct SimilaritySettingsForm: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var calibrating = false

    var body: some View {
        @Bindable var library = library
        NavigationStack {
            Form {
                Section {
                    Toggle("Time Window", isOn: Binding(get: { library.similarity.window > 0 },
                                                        set: { library.similarity.window = $0 ? 3 : 0 }))
                    if library.similarity.window > 0 {
                        slider("Max Gap", $library.similarity.window, 1...60, "\(Int(library.similarity.window)) s")
                    }
                } footer: {
                    Text(library.similarity.window > 0 ? "Only photos taken close together are compared."
                         : "Compares the whole library. Much slower.")
                }
                Section {
                    Button("Tune with a Few Questions") { calibrating = true }
                        .disabled(library.pairs.count < Calibration.minimumPool)
                    if library.similarity.calibrated != nil {
                        Button("Reset Tuning", role: .destructive) { library.resetCalibration() }
                    }
                } footer: {
                    if let date = library.similarity.calibrated {
                        Text("Tuned \(date.formatted(.relative(presentation: .named))) from your answers.")
                    } else {
                        Text("EvictLib compares what each photo shows, where its light falls and its colors. Your answers set how close photos must be to form a series.")
                    }
                }
                Section {
                    Toggle("Include Videos", isOn: $library.similarity.videos)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
        .presentationDetents([.medium, .large])
        .fullScreenCover(isPresented: $calibrating) { CalibrationView() }
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ label: String) -> some View {
        VStack(alignment: .leading) {
            LabeledContent(title, value: label)
            Slider(value: value, in: range, step: range.upperBound > 2 ? 1 : 0.01)
        }
    }
}

// MARK: Swipe

/// Liquid Glass on iOS 26; the system material before it.
extension View {
    @ViewBuilder func glassBackground<S: Shape>(_ shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(iOS 26, *) {
            glassEffect(Glass.regular.tint(tint).interactive(interactive), in: shape)
        } else if let tint {
            background(tint.opacity(0.8), in: shape)
        } else {
            background(.ultraThinMaterial, in: shape)
        }
    }
}

extension View {
    /// iOS 26's soft scroll edge under the bars; nothing before.
    @ViewBuilder func softTopEdge() -> some View {
        if #available(iOS 26, *) { scrollEdgeEffectStyle(.soft, for: .top) } else { self }
    }
}

/// Groups glass shapes so they blend and morph together on iOS 26.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 20
    @ViewBuilder var content: Content

    var body: some View {
        if #available(iOS 26, *) { GlassEffectContainer(spacing: spacing) { content } } else { content }
    }
}

/// The moves of a swipe session, kept by the game so they outlive the swipe view.
@MainActor @Observable
final class SwipeHistory {
    enum Choice { case delete, keep, favorite }
    fileprivate(set) var moves: [(id: String, choice: Choice)] = []
    fileprivate(set) var flying = false         // a card is on its way out, its choice not recorded yet

    /// False once the last item is gone from the library.
    func canUndo(_ library: Library) -> Bool { moves.last.map { library.byID[$0.id] != nil } ?? false }

    func undo(_ library: Library) {
        guard !flying, let (id, c) = moves.popLast() else { return }
        switch c {
        case .delete: library.marked.remove(id)
        case .keep: library.kept.remove(id)
        case .favorite:
            library.kept.remove(id)
            Task { await library.setFavorite(id, false) }
        }
    }
}

/// The photo owns the screen; size, facts and controls float on glass. Largest items first.
struct SwipeView: View {
    /// A game's items, in play order; nil plays the whole library, largest first.
    var deck: [String]?
    @State private var history: SwipeHistory
    private typealias Choice = SwipeHistory.Choice
    @Environment(Library.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var drag: CGSize = .zero
    @State private var reviewing = false
    @State private var playing: Item?
    @State private var haptic = 0
    @State private var whole = false        // double-tap: whole frame instead of full screen
    @State private var preloader = SwipePreloader()
    @AppStorage("swipeMuted") private var muted = true

    private let threshold: CGFloat = 110

    init(deck: [String]? = nil, history: SwipeHistory? = nil) {
        self.deck = deck
        _history = State(initialValue: history ?? SwipeHistory())
    }

    var body: some View {
        let window = deck.map { ids in Array(ids.lazy.compactMap { library.byID[$0] }.filter(library.needsSorting).prefix(3)) }
            ?? Array(library.items.lazy.filter(library.needsSorting).prefix(3))
        let next = window.first
        let marked = library.items.filter { library.marked.contains($0.id) }
        ZStack {
            Color.black.ignoresSafeArea()
            if let item = next {
                media(item)
                    .id(item.id)
                    .transition(.opacity)
                edgeGlow
            } else {
                ContentUnavailableView("All Sorted", systemImage: "checkmark.seal",
                                       description: Text("Swipe left to delete, right to keep, up to favorite."))
            }
        }
        .overlay(alignment: .top) { header(next, marked) }
        .overlay(alignment: .bottom) {
            if next != nil { controls(next) } else if history.canUndo(library) { undoOnly }
        }
        .environment(\.colorScheme, .dark)     // media viewer, like Photos
        .sensoryFeedback(.impact(weight: .medium), trigger: haptic)
        // The current item and the next two are kept ready; anything else is released.
        .task(id: window.map(\.id) + [Connection.shared.online ? "online" : ""]) { preloader.prepare(window.compactMap { library.assets[$0.id] }) }
        .onDisappear { preloader.prepare([]) }
        .sheet(isPresented: $reviewing) { MarkedReview() }
        .fullScreenCover(item: $playing) { item in
            if let asset = library.assets[item.id] { PlayerView(asset: asset) }
        }
    }

    // MARK: Media and gesture

    private func media(_ item: Item) -> some View {
        FullBleed(asset: library.assets[item.id], fit: whole)
            .overlay {
                if let player = preloader.players[item.id] {
                    LoopingVideo(player: player, fill: !whole, muted: muted)
                        .ignoresSafeArea()
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.25), value: preloader.players[item.id] != nil)
            .onTapGesture(count: 2) { withAnimation(.snappy) { whole.toggle() } }
            .overlay {
                if item.kind == .live {
                    Button { playing = item } label: {
                        Image(systemName: "play.fill").font(.title.weight(.semibold))
                            .frame(width: 76, height: 76)
                    }
                    .buttonStyle(.plain)
                    .glassBackground(Circle(), interactive: true)
                    .accessibilityLabel("Play")
                }
            }
            .offset(drag)
            .rotationEffect(.degrees(reduceMotion ? 0 : Double(drag.width) / 22), anchor: .bottom)
            .gesture(DragGesture(minimumDistance: 12)
                .onChanged { v in
                    guard !history.flying else { return }
                    let before = decision(drag)
                    drag = v.translation
                    if decision(drag) != nil && before == nil { haptic += 1 }     // the one haptic of a swipe
                }
                .onEnded { v in
                    guard !history.flying else { return }
                    if let c = decision(v.translation) ?? decision(v.predictedEndTranslation) {
                        if decision(v.translation) == nil { haptic += 1 }     // a fast flick never crossed the threshold
                        commit(c, item, toward: v.predictedEndTranslation)
                    } else {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.78)) { drag = .zero }
                    }
                })
            .accessibilityElement(children: .contain)
            .accessibilityAction(named: "Delete") { tap(.delete, item) }
            .accessibilityAction(named: "Keep") { tap(.keep, item) }
            .accessibilityAction(named: "Favorite") { tap(.favorite, item) }
            .accessibilityAction(named: whole ? "Fill Screen" : "Show Whole Photo") { whole.toggle() }
    }

    /// The edge the item travels toward lights up in that choice's colour, with its symbol.
    private var edgeGlow: some View {
        let left = max(0, -drag.width) / threshold, right = max(0, drag.width) / threshold
        let up = abs(drag.height) > abs(drag.width) ? max(0, -drag.height) / threshold : 0
        return ZStack {
            glow(.red, "trash.fill", from: .leading, level: left)
            glow(.green, "checkmark", from: .trailing, level: right)
            glow(.pink, "heart.fill", from: .top, level: up)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private func glow(_ color: Color, _ icon: String, from edge: UnitPoint, level: CGFloat) -> some View {
        let l = min(level, 1)
        return LinearGradient(colors: [color.opacity(0.6), .clear], startPoint: edge,
                              endPoint: UnitPoint(x: 1 - edge.x * 0.4 - (1 - edge.x) * 0.6, y: edge == .top ? 0.45 : edge.y))
            .overlay(alignment: Alignment(horizontal: edge == .leading ? .leading : edge == .trailing ? .trailing : .center,
                                          vertical: edge == .top ? .top : .center)) {
                Image(systemName: icon).font(.system(size: 44, weight: .bold))
                    .padding(edge == .top ? 140 : 28)
                    .scaleEffect(0.6 + 0.4 * l)
            }
            .opacity(l)
    }

    private func decision(_ t: CGSize) -> Choice? {
        if t.height < -threshold && abs(t.height) > abs(t.width) { return .favorite }
        if t.width < -threshold { return .delete }
        if t.width > threshold { return .keep }
        return nil
    }

    /// Buttons and VoiceOver: no threshold was crossed, so this is the decision's one haptic.
    private func tap(_ c: Choice, _ item: Item) {
        guard !history.flying else { return }
        haptic += 1
        commit(c, item, toward: .zero)
    }

    /// Flies the item off along the swipe's own direction with a spring, then the next one fades in.
    private func commit(_ c: Choice, _ item: Item, toward predicted: CGSize) {
        guard !reduceMotion else {
            withAnimation(.easeOut(duration: 0.2)) { choose(c, item) }
            return
        }
        let away: CGSize = switch c {
        case .delete: CGSize(width: -720, height: drag.height + predicted.height * 0.2)
        case .keep: CGSize(width: 720, height: drag.height + predicted.height * 0.2)
        case .favorite: CGSize(width: drag.width + predicted.width * 0.2, height: -1100)
        }
        history.flying = true
        withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) { drag = away } completion: {
            withAnimation(.easeOut(duration: 0.2)) { choose(c, item) }
            history.flying = false
        }
    }

    private func choose(_ c: Choice, _ item: Item) {
        switch c {
        case .delete: library.marked.insert(item.id)
        case .keep: library.kept.insert(item.id)
        case .favorite:
            library.kept.insert(item.id)
            Task { await library.setFavorite(item.id, true) }
        }
        history.moves.append((item.id, c))
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { drag = .zero; whole = false }
    }

    private func revert() {
        withAnimation(.easeOut(duration: 0.2)) { history.undo(library) }
    }

    // MARK: Glass HUD

    private func header(_ item: Item?, _ marked: [Item]) -> some View {
        VStack(alignment: .trailing, spacing: 10) {
            if let item {
                // Stacks at accessibility text sizes instead of truncating the facts.
                Group {
                    if typeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 8) {
                            size(item)
                            facts(item)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        HStack(spacing: 16) {
                            size(item)
                            Spacer(minLength: 8)
                            facts(item).fixedSize().layoutPriority(1)     // the size figure shrinks first
                        }
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 14)
                .glassBackground(RoundedRectangle(cornerRadius: 28, style: .continuous))
                .accessibilityElement(children: .combine)
            }
            if !marked.isEmpty {
                GlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        Button { reviewing = true } label: {
                            Label("\(marked.count) · \(marked.totalSize.fileSize)", systemImage: "trash")
                                .font(.subheadline.weight(.semibold)).monospacedDigit()
                                .contentTransition(.numericText())
                                .padding(.horizontal, 16).padding(.vertical, 11)
                        }
                        .buttonStyle(.plain)
                        .glassBackground(Capsule(), interactive: true)
                        .accessibilityLabel("\(marked.count) to delete, \(marked.totalSize.fileSize). Review")
                        Button("Delete") { library.run(actions(library.marked, .delete)) }
                            .font(.subheadline.weight(.bold))
                            .padding(.horizontal, 16).padding(.vertical, 11)
                            .buttonStyle(.plain)
                            .glassBackground(Capsule(), tint: .red.opacity(0.75), interactive: true)
                            .disabled(library.busy != nil)
                    }
                }
                .transition(.scale(scale: 0.85, anchor: .topTrailing).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 16).padding(.top, 8)
        .animation(.snappy, value: marked.count)
    }

    private func size(_ item: Item) -> some View {
        Text(item.size.fileSize)
            .font(.largeTitle.bold()).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.6)
    }

    private func facts(_ item: Item) -> some View {
        HStack(alignment: .top, spacing: 16) {
            fact("TYPE", type(item))
            fact("DATE", item.date?.formatted(.dateTime.month(.abbreviated).year()) ?? "—")
        }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: 2) {
            Text(label).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            Text(value).font(.subheadline.weight(.semibold)).monospacedDigit()
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
        }
    }

    private func type(_ item: Item) -> String {
        switch item.kind {
        case .video: "Video " + Duration.seconds(item.duration).formatted(.time(pattern: .minuteSecond))
        case .recording: "Recording " + Duration.seconds(item.duration).formatted(.time(pattern: .minuteSecond))
        case .live: "Live Photo"
        case .screenshot: "Screenshot"
        case .burst: "Burst"
        case .photo: "Photo"
        }
    }

    /// When everything is sorted, Undo is the only thing left to do.
    private var undoOnly: some View {
        control("Undo", "arrow.uturn.backward", .primary) { revert() }
            .padding(6)
            .glassBackground(Capsule(), interactive: true)
            .padding(.bottom, 14)
    }

    /// One glass control bar, like a Photos toolbar: Delete, Undo, Favorite, Keep.
    private func controls(_ item: Item?) -> some View {
        VStack(alignment: .trailing, spacing: 12) {
            if let item, item.isVideo { soundButton(item) }
            actionBar(item)
        }
    }

    /// Videos autoplay muted; this turns the sound on for every video until turned off again.
    private func soundButton(_ item: Item) -> some View {
        Button {
            muted.toggle()
            if !muted { try? AVAudioSession.sharedInstance().setCategory(.playback) }    // plays even in silent mode
        } label: {
            Group {
                if preloader.missing.contains(item.id) {
                    Image(systemName: "icloud.slash").font(.body.weight(.semibold))
                } else if preloader.players[item.id] == nil {
                    ProgressView()
                } else {
                    Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.body.weight(.semibold))
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: 48, height: 48)
        }
        .buttonStyle(PressStyle())
        .glassBackground(Circle(), interactive: true)
        .padding(.trailing, 20)
        .accessibilityLabel(preloader.missing.contains(item.id) ? "Video not on this iPhone" : muted ? "Turn sound on" : "Mute")
    }

    private func actionBar(_ item: Item?) -> some View {
        HStack(spacing: 6) {
            control("Delete", "trash.fill", .red) { if let item { tap(.delete, item) } }.disabled(item == nil)
            control("Undo", "arrow.uturn.backward", .secondary) { revert() }.disabled(!history.canUndo(library))
            control("Favorite", "heart.fill", .pink) { if let item { tap(.favorite, item) } }.disabled(item == nil)
            control("Keep", "checkmark", .green) { if let item { tap(.keep, item) } }.disabled(item == nil)
        }
        .padding(6)
        .glassBackground(Capsule(), interactive: true)
        .padding(.bottom, 14)
    }

    private func control(_ title: String, _ icon: String, _ color: some ShapeStyle,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.title2.weight(.semibold)).foregroundStyle(color)
                .frame(width: 66, height: 56)
                .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(title)
    }
}

/// Keeps the swipe window ready: videos as players (downloaded from iCloud when needed, high quality),
/// photos warm in the image cache. Whatever leaves the window is released.
@MainActor @Observable
final class SwipePreloader {
    static let images = PHCachingImageManager()
    static let photoSize = CGSize(width: 1400, height: 2600)

    private(set) var players: [String: AVPlayer] = [:]
    private(set) var missing: Set<String> = []      // videos that couldn't be loaded: in iCloud, and offline
    @ObservationIgnored private var loading: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var warm: [PHAsset] = []

    func prepare(_ window: [PHAsset]) {
        let ids = Set(window.map(\.localIdentifier))
        for (id, request) in loading where !ids.contains(id) {
            request.cancel()
            loading[id] = nil
        }
        for (id, player) in players where !ids.contains(id) {
            player.pause()
            players[id] = nil
        }
        missing = []
        let online = Connection.isOnline
        for (n, a) in window.enumerated() where a.mediaType == .video && players[a.localIdentifier] == nil && loading[a.localIdentifier] == nil {
            let id = a.localIdentifier
            if online && n > 0 && !Connection.isGenerous { continue }      // on cellular, only what is on screen
            loading[id] = Task {
                let item: AVPlayerItem? = try? await Cloud.request(stall: online ? Transformer.stall : nil) { moved, finish in
                    let o = PHVideoRequestOptions()
                    o.isNetworkAccessAllowed = online
                    o.deliveryMode = .automatic
                    o.progressHandler = { p, _, _, _ in moved(p) }
                    let request = PHImageManager.default().requestPlayerItem(forVideo: a, options: o) { item, _ in
                        finish(item.map { .success($0) } ?? .failure(Transformer.Failure.noResource))
                    }
                    return { PHImageManager.default().cancelImageRequest(request) }
                }
                guard !Task.isCancelled else { return }
                loading[id] = nil
                guard let item else { missing.insert(id); return }
                let player = AVPlayer(playerItem: item)
                player.isMuted = true
                player.actionAtItemEnd = .none
                players[id] = player
            }
        }
        let photos = window.filter { $0.mediaType == .image }
        Self.images.stopCachingImages(for: warm.filter { !photos.contains($0) }, targetSize: Self.photoSize,
                                      contentMode: .aspectFill, options: nil)
        Self.images.startCachingImages(for: photos, targetSize: Self.photoSize, contentMode: .aspectFill, options: nil)
        warm = photos
    }
}

/// A muted, looping video with no controls, filling or fitting the screen.
struct LoopingVideo: UIViewRepresentable {
    let player: AVPlayer
    var fill = true
    var muted = true

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        var loop: NSObjectProtocol?
    }

    func makeUIView(context: Context) -> PlayerView {
        let v = PlayerView()
        v.backgroundColor = .clear
        v.playerLayer.player = player
        v.loop = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                        object: player.currentItem, queue: .main) { [weak player] _ in
            player?.seek(to: .zero)
            player?.play()
        }
        player.play()
        return v
    }

    func updateUIView(_ v: PlayerView, context: Context) {
        v.playerLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        player.isMuted = muted
    }

    static func dismantleUIView(_ v: PlayerView, coordinator: ()) {
        v.playerLayer.player?.pause()
        if let loop = v.loop { NotificationCenter.default.removeObserver(loop) }
    }
}

/// The media at screen size, edge to edge under the glass; `fit` shows the whole frame instead.
struct FullBleed: View {
    let asset: PHAsset?
    var fit = false
    @State private var image: UIImage?
    @State private var missing = false

    var body: some View {
        let online = Connection.shared.online
        GeometryReader { geo in
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: fit ? .fit : .fill)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
            } else if missing {
                Label("In iCloud, not on this iPhone", systemImage: "icloud.slash")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .frame(width: geo.size.width, height: geo.size.height)
            } else {
                ProgressView().tint(.white).frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .task(id: "\(asset?.localIdentifier ?? "") \(online)") {
            guard let asset else { return }
            // Same manager and size as the preloader, so the next photos come out of its warm cache.
            let o = PHImageRequestOptions()
            o.isNetworkAccessAllowed = online
            o.deliveryMode = .opportunistic
            SwipePreloader.images.requestImage(for: asset, targetSize: SwipePreloader.photoSize,
                                               contentMode: .aspectFill, options: o) { img, info in
                if let img { image = img }
                else if (info?[PHImageResultIsDegradedKey] as? Bool) != true { missing = true }
            }
        }
    }
}

/// Swiped-left items: tap one to keep it, then delete the rest in one confirmation.
struct MarkedReview: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var shown: Set<String> = []      // stays put, so a tap can be taken back

    var body: some View {
        let selection = Binding { library.marked } set: { new in
            let rescued = library.marked.subtracting(new)
            library.kept = library.kept.union(rescued).subtracting(new)
            library.marked = new
        }
        NavigationStack {
            ScrollView {
                note("Tap an item to keep it.")
                SelectableGrid(items: library.items.filter { shown.contains($0.id) }, selection: selection)
            }
            .onAppear { shown = library.marked }
            .navigationTitle("To Delete")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .safeAreaInset(edge: .bottom) {
                ActionBar(verb: "Delete", actions: actions(library.marked, .delete)) { dismiss() }
            }
        }
    }
}

// MARK: History

struct HistoryView: View {
    @Environment(Library.self) private var library
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                Label("Deleted items stay in Recently Deleted for 30 days. Empty that album in Photos to free the space now. With Optimize iPhone Storage, part of it is freed in iCloud.",
                      systemImage: "info.circle")
                Button("Open Photos", systemImage: "photo.on.rectangle") { openURL(photosURL) }
            }
            if !library.history.isEmpty {
                Section("Total Freed: \(library.history.reduce(0) { $0 + $1.freed }.fileSize)") {
                    ForEach(library.history) { s in
                        LabeledContent(s.date.formatted(date: .abbreviated, time: .shortened),
                                       value: "\(s.freed.fileSize) · \(s.count) items")
                    }
                }
            }
        }
        .navigationTitle("History")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Done") { dismiss() } }
    }
}

// MARK: Reminders

struct RemindersForm: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @AppStorage(Reminders.Key.every) private var every = 7
    @AppStorage(Reminders.Key.time) private var time = 10 * 60
    @AppStorage(Reminders.Key.newItems) private var newItems = 100
    @State private var status: UNAuthorizationStatus?

    var body: some View {
        NavigationStack {
            Form {
                if status == .denied {
                    Section {
                        Button("Open Settings", systemImage: "gear") {
                            openURL(URL(string: UIApplication.openNotificationSettingsURLString)!)
                        }
                    } footer: {
                        Text("Notifications are turned off for EvictLib.")
                    }
                }
                Section {
                    Picker("Remind Me", selection: $every) {
                        Text("Never").tag(0)
                        Text("Every Day").tag(1)
                        Text("Every Week").tag(7)
                        Text("Every 2 Weeks").tag(14)
                        Text("Every Month").tag(30)
                    }
                    if every > 0 {
                        DatePicker("Time", selection: clock, displayedComponents: .hourAndMinute)
                    }
                } footer: {
                    Text("Counted from your last visit, so a week you already cleaned is never interrupted.")
                }
                Section {
                    Picker("Notify After", selection: $newItems) {
                        Text("Never").tag(0)
                        ForEach([50, 100, 250, 500], id: \.self) { Text("\($0) New Items").tag($0) }
                    }
                } header: {
                    Text("New Photos")
                } footer: {
                    Text(UIApplication.shared.backgroundRefreshStatus == .available
                         ? "Lets you know when many photos and videos arrived since your last visit. iOS chooses when to check."
                         : "Turn on Background App Refresh for EvictLib in Settings so it can check for new photos.")
                }
            }
            .navigationTitle("Reminders")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .task(id: every > 0 || newItems > 0) { status = await Reminders.authorize() }
        }
        .presentationDetents([.medium, .large])
    }

    private var clock: Binding<Date> {
        Binding {
            Calendar.current.date(bySettingHour: time / 60, minute: time % 60, second: 0, of: .now) ?? .now
        } set: {
            let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
            time = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        }
    }
}
