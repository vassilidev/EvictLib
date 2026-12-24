import SwiftUI
import Photos

// MARK: Play tab

/// Short games that sort the library a few photos at a time.
struct GamesView: View {
    @Environment(Library.self) private var library
    @AppStorage(Games.dailyCountKey) private var dailyCount = Games.defaultDailyCount
    @AppStorage(DailyReminder.enabledKey) private var reminder = false
    @AppStorage(DailyReminder.timeKey) private var reminderTime = DailyReminder.defaultTime
    @State private var memories: [Memory] = []
    @State private var week = false
    @State private var notificationsOff = false
    @State private var reviewing = false

    var body: some View {
        let games = Games.shared
        List {
            let marked = library.marked.compactMap { library.byID[$0] }
            if !marked.isEmpty {
                Section {
                    Button { reviewing = true } label: {
                        GameRow(title: "Marked to Delete",
                                detail: "\(marked.count) \(marked.count == 1 ? "item" : "items"), \(marked.totalSize.fileSize)",
                                icon: "trash.fill", color: .red)
                    }
                    .foregroundStyle(.primary)
                }
            }
            Section {
                NavigationLink(value: Game.daily) { dailyRow(games) }
                Picker("Photos per Day", selection: $dailyCount) {
                    ForEach([5, 10, 20, 30], id: \.self) { Text("\($0)").tag($0) }
                }
                Toggle("Daily Reminder", isOn: $reminder)
                if reminder {
                    DatePicker("Time", selection: reminderDate, displayedComponents: .hourAndMinute)
                }
            } footer: {
                Text(notificationsOff ? "Notifications are off for EvictLib. Turn them on in Settings › Notifications."
                     : "A new random pick every day. Sort it all to keep your streak.")
            }
            Section("Memories") {
                let open = memories.filter { !library.isSorted($0.id) }
                NavigationLink(value: Game.onThisDay) {
                    GameRow(title: week ? "This Week, Years Ago" : "On This Day", detail: memoriesDetail(open),
                            icon: "calendar.badge.clock", color: .pink)
                }
                .disabled(open.isEmpty)
            }
            Section("Challenges") {
                NavigationLink(value: Game.sprint) {
                    GameRow(title: "60-Second Sprint",
                            detail: games.sprintBest > 0 ? "Best: \(games.sprintBest.fileSize)" : "Free as much as you can in a minute",
                            icon: "stopwatch.fill", color: .red)
                }
                NavigationLink(value: Game.duel) {
                    GameRow(title: "This or That", detail: duelDetail, icon: "rectangle.split.1x2.fill", color: .indigo)
                }
            }
        }
        .navigationTitle("Play")
        .sheet(isPresented: $reviewing) { MarkedReview() }
        .navigationDestination(for: Game.self) { GameView(game: $0) }
        .task(id: "\(library.items.count) \(Calendar.current.startOfDay(for: .now))") {
            let items = library.items
            (memories, week) = await Task.detached { Decks.onThisDay(items, today: .now) }.value
        }
        .onAppear { games.checkDaily(library) }
        .onChange(of: reminder) { Task { await updateReminder() } }
        .onChange(of: reminderTime) { Task { await DailyReminder.reschedule() } }
        .onChange(of: dailyCount) { Task { await DailyReminder.reschedule() } }
    }

    private func dailyRow(_ games: Games) -> some View {
        let deck = games.todayDeck(library)
        let total = deck?.count ?? dailyCount
        let sorted = deck?.filter(library.isSorted).count ?? 0
        let detail = if library.items.isEmpty && !library.scanned { "Reading your library…" }
            else if deck == nil { "\(dailyCount) random photos are waiting" }
            else if sorted == total { "Done for today" }
            else { "\(sorted) of \(total) sorted" }
        return GameRow(title: "Daily \(total)", detail: detail, icon: "die.face.5.fill", color: .orange,
                       progress: deck == nil || sorted == total ? nil : Double(sorted) / Double(max(total, 1))) {
            if games.streak > 0 {
                Label("\(games.streak)", systemImage: "flame.fill")
                    .font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(.orange)
                    .accessibilityLabel("\(games.streak)-day streak")
            }
        }
    }

    private func memoriesDetail(_ open: [Memory]) -> String {
        let day = Date.now.formatted(.dateTime.month(.wide).day())
        guard !memories.isEmpty else { return "Nothing from \(day) in past years" }
        guard !open.isEmpty else { return "All sorted for today" }
        let year = Calendar.current.component(.year, from: .now)
        let years = open.map { year - $0.yearsAgo }
        let range = years.min() == years.max() ? "from \(years[0])" : "from \(years.min()!) to \(years.max()!)"
        return "\(open.count) \(open.count == 1 ? "photo" : "photos") \(range)"
    }

    private var duelDetail: String {
        guard let similar = library.lookalikes else {
            return "Finding look-alikes… \((library.analysis ?? 0).formatted(.percent.precision(.fractionLength(0))))"
        }
        let groups = Decks.duels(similar, open: { library.byID[$0].map(library.needsSorting) ?? false }, size: { _ in 0 }).count
        return groups == 0 ? "No look-alikes left" : "\(groups) \(groups == 1 ? "group" : "groups") of look-alikes"
    }

    private var reminderDate: Binding<Date> {
        Binding {
            Calendar.current.date(bySettingHour: reminderTime / 60, minute: reminderTime % 60, second: 0, of: .now) ?? .now
        } set: {
            let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
            reminderTime = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        }
    }

    private func updateReminder() async {
        if reminder, !(await DailyReminder.authorize()) {
            notificationsOff = true
            reminder = false
            return
        }
        if reminder { notificationsOff = false }
        await DailyReminder.reschedule()
    }
}

/// Settings-style row: tinted icon tile, title over a one-line description.
struct GameRow<Trailing: View>: View {
    let title: String
    let detail: String
    let icon: String
    let color: Color
    var progress: Double?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.body.weight(.semibold)).foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(color.gradient, in: .rect(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(detail).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                if let progress {
                    ProgressView(value: progress).tint(color).padding(.top, 3)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.vertical, 2)
    }
}

extension GameRow where Trailing == EmptyView {
    init(title: String, detail: String, icon: String, color: Color) {
        self.init(title: title, detail: detail, icon: icon, color: color) { EmptyView() }
    }
}

// MARK: Game screens

/// A game takes the whole screen; horizontal swipes belong to the game, so there is no back swipe.
struct GameView: View {
    let game: Game

    var body: some View {
        Group {
            if game == .duel { DuelGame() } else { DeckGame(game: game) }
        }
        .environment(\.colorScheme, .dark)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
    }
}

/// Close button and a glass strip with the game's name, context and progress, above the swipe HUD.
struct GameBar<Trailing: View>: View {
    let title: String
    var subtitle: String?
    var close: (() -> Void)?                // instead of leaving right away
    @ViewBuilder var trailing: Trailing
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack(spacing: 10) {
            Button { if let close { close() } else { dismiss() } } label: {
                Image(systemName: "xmark").font(.body.weight(.semibold)).frame(width: 48, height: 48)
                    .contentShape(Circle())
            }
            .buttonStyle(PressStyle())
            .glassBackground(Circle(), interactive: true)
            .accessibilityLabel("Close")
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.headline).lineLimit(1)
                    if let subtitle {
                        Text(subtitle).font(.footnote).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                trailing.font(.headline).monospacedDigit()
            }
            .padding(.horizontal, 18).padding(.vertical, 6)
            .frame(minHeight: 48)
            .glassBackground(Capsule())
            .accessibilityElement(children: .combine)
        }
        .padding(.horizontal, 16).padding(.top, 4)
    }
}

/// End of a game: what happened, one button to delete what it marked, and the way back.
struct GameOver: View {
    let icon: String
    let color: Color
    let title: String
    let message: String
    var marked: [String] = []
    var againTitle = "Play Again"
    var doneTitle = "Done"
    var undo: (() -> Void)?                 // takes back the last move
    var again: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var shown = false

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 60, weight: .semibold)).foregroundStyle(color)
                    .symbolEffect(.bounce, value: shown)
                    .accessibilityHidden(true)
                Text(title).font(.largeTitle.bold())
                Text(message).foregroundStyle(.secondary).monospacedDigit()
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 32)
            Spacer()
            VStack(spacing: 6) {
                if !marked.isEmpty {
                    ActionBar(verb: "Delete", actions: actions(Set(marked), .delete))
                }
                if let undo { TextButton(title: "Undo Last", action: undo) }
                if let again { TextButton(title: againTitle, action: again) }
                TextButton(title: doneTitle) { dismiss() }
            }
            .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .onAppear { shown = true }
    }
}

/// Leaving before the end: what was marked can go now. It stays marked otherwise, listed in the Play and Clean tabs.
struct LeaveGame: View {
    @Environment(Library.self) private var library
    let marked: [String]
    var resume: (() -> Void)?

    var body: some View {
        let size = marked.compactMap { library.byID[$0] }.totalSize.fileSize
        GameOver(icon: "trash.circle.fill", color: .red, title: marked.isEmpty ? "All Clean" : "Delete Before You Go?",
                 message: marked.isEmpty ? "What you marked is gone." : "\(marked.count) \(marked.count == 1 ? "item" : "items") marked, \(size). You can also do it later from the Play tab.",
                 marked: marked, againTitle: "Keep Playing", doneTitle: "Not Now", again: resume)
    }
}

// MARK: Swipe games (daily pick, on this day, sprint)

struct DeckGame: View {
    let game: Game
    @Environment(Library.self) private var library
    @State private var deck: [String]?              // nil until drawn; the sprint plays the whole library
    @State private var yearsAgo: [String: Int] = [:]
    @State private var week = false
    @State private var markedBefore: Set<String> = []
    @State private var start: Date?
    @State private var score: Int64?                // set when the sprint's time is up
    @State private var record = false
    @State private var leaving = false
    @State private var closing = false              // closed while a card was flying off
    @State private var history = SwipeHistory()
    @Environment(\.dismiss) private var dismiss

    /// What this game marked and is still to delete.
    private var markedHere: [String] {
        game == .sprint ? (start == nil ? [] : sprintFound.map(\.id)) : (deck ?? []).filter(library.marked.contains)
    }

    var body: some View {
        let open = deck?.filter { !library.isSorted($0) } ?? []
        let over = game == .sprint ? score != nil : deck != nil && open.isEmpty
        ZStack {
            Color.black.ignoresSafeArea()
            if leaving {
                // A sprint can't be resumed: its clock kept running.
                LeaveGame(marked: markedHere, resume: game == .sprint ? nil : { leaving = false }).transition(.opacity)
            } else if over {
                // The swipe view goes away with its players, so no video keeps playing under the result.
                if let score { sprintOver(score).transition(.opacity) }
                else if let deck { deckOver(deck).transition(.opacity) }
            } else if game == .sprint || deck != nil {
                SwipeView(deck: game == .sprint ? nil : deck, history: history)
                    .safeAreaInset(edge: .top) { bar(open) }
                if game == .sprint && start == nil { intro.transition(.opacity) }
            } else {
                ProgressView().tint(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .safeAreaInset(edge: .top) { GameBar(title: title(Games.shared.dailyCount)) { EmptyView() } }
            }
        }
        .animation(.easeOut(duration: 0.25), value: score)
        .animation(.easeOut(duration: 0.25), value: leaving)
        .onChange(of: cleaned) { if cleaned { dismiss() } }
        .onChange(of: history.flying) { if closing && !history.flying { closing = false; close() } }
        .animation(.easeOut(duration: 0.25), value: start)
        .task(id: "\(library.items.isEmpty) \(library.scanned)") { await prepare() }
        .task(id: start) { await runClock() }
        .onChange(of: open.count) { if game == .daily { Games.shared.checkDaily(library) } }
    }

    private func prepare() async {
        guard deck == nil else { return }
        if library.items.isEmpty {
            if library.scanned && game != .sprint { deck = [] }
            return
        }
        switch game {
        case .daily:
            deck = Games.shared.prepareDaily(library)
            Games.shared.checkDaily(library)
        case .onThisDay:
            let items = library.items
            let (memories, week) = await Task.detached { Decks.onThisDay(items, today: .now) }.value
            let open = memories.filter { !library.isSorted($0.id) }
            yearsAgo = Dictionary(uniqueKeysWithValues: open.map { ($0.id, $0.yearsAgo) })
            self.week = week
            deck = open.map(\.id)
        case .sprint, .duel:
            break
        }
    }

    private func close() {
        if history.flying { closing = true } else if markedHere.isEmpty { dismiss() } else { leaving = true }
    }

    /// Everything marked was deleted on the way out, and the result has been read.
    private var cleaned: Bool { leaving && markedHere.isEmpty && library.busy == nil && library.report == nil }

    // MARK: Bar

    @ViewBuilder private func bar(_ open: [String]) -> some View {
        if game == .sprint {
            let found = sprintFound.totalSize
            GameBar(title: "60-Second Sprint", subtitle: found > 0 ? "\(found.fileSize) found" : "Swipe left to delete", close: close) {
                if let start {
                    Text(timerInterval: start...start.addingTimeInterval(Games.sprintLength), countsDown: true)
                } else {
                    Text(Duration.seconds(Games.sprintLength).formatted(.time(pattern: .minuteSecond)))
                }
            }
        } else {
            let total = deck?.count ?? 0
            GameBar(title: title(total), subtitle: open.first.flatMap(context), close: close) {
                Text("\(min(total - open.count + 1, total))/\(total)")
                    .accessibilityLabel("\(total - open.count) of \(total) sorted")
            }
        }
    }

    private func title(_ total: Int) -> String {
        switch game {
        case .onThisDay: week ? "This Week, Years Ago" : "On This Day"
        default: "Daily \(total)"
        }
    }

    /// When the photo on screen was taken, the way the game frames it.
    private func context(_ id: String) -> String? {
        guard let date = library.byID[id]?.date else { return nil }
        let year = date.formatted(.dateTime.year())
        if game == .onThisDay, let k = yearsAgo[id] {
            return "\(k == 1 ? "1 Year Ago" : "\(k) Years Ago") · \(week ? date.formatted(.dateTime.month(.abbreviated).day().year()) : year)"
        }
        return "Taken \(date.formatted(.dateTime.month(.wide))) \(year)"
    }

    // MARK: Ends

    @ViewBuilder private func deckOver(_ deck: [String]) -> some View {
        let marked = markedHere
        let undo = history.canUndo(library) ? { history.undo(library) } : nil
        if game == .daily {
            let streak = Games.shared.streak
            GameOver(icon: "flame.fill", color: .orange,
                     title: deck.isEmpty ? "Nothing to Sort" : "Done for Today",
                     message: deck.isEmpty ? "Every photo is already sorted."
                        : streak > 1 ? "\(streak)-day streak. A new pick is waiting tomorrow."
                        : "Your streak starts today. A new pick is waiting tomorrow.",
                     marked: marked, undo: undo)
        } else {
            GameOver(icon: "calendar.badge.checkmark", color: .pink, title: "All Caught Up",
                     message: "Nothing left from this day in past years. Tomorrow brings another one.",
                     marked: marked, undo: undo)
        }
    }

    // MARK: Sprint

    private var sprintFound: [Item] {
        library.marked.subtracting(markedBefore).compactMap { library.byID[$0] }.sorted { $0.size > $1.size }
    }

    private var intro: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "stopwatch.fill").font(.system(size: 60, weight: .semibold)).foregroundStyle(.red)
                .accessibilityHidden(true)
            Text("60-Second Sprint").font(.largeTitle.bold())
            Text("Your largest items, one after another. Swipe left on everything you don't need. How much can you free in a minute?")
                .foregroundStyle(.secondary)
            if Games.shared.sprintBest > 0 {
                Text("Best: \(Games.shared.sprintBest.fileSize)").font(.headline).monospacedDigit().padding(.top, 4)
            }
            Spacer()
            Button {
                markedBefore = library.marked
                start = .now
            } label: {
                Text("Start").font(.headline).foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 56)
                    .contentShape(Capsule())
            }
            .buttonStyle(PressStyle())
            .glassBackground(Capsule(), tint: .red.opacity(0.85), interactive: true)
            .padding(.horizontal, 20)
            NotNowButton()
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 12).padding(.bottom, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial)       // the first item waits, blurred, behind
    }

    private func runClock() async {
        guard let start else { return }
        try? await Task.sleep(for: .seconds(max(0, start.addingTimeInterval(Games.sprintLength).timeIntervalSinceNow)))
        while history.flying && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }     // the last swipe counts
        guard !Task.isCancelled, !leaving else { return }
        let found = sprintFound.totalSize
        record = Games.shared.recordSprint(found)
        score = found
    }

    private func sprintOver(_ score: Int64) -> some View {
        let best = Games.shared.sprintBest
        return GameOver(icon: "stopwatch.fill", color: .red, title: record ? "New Record" : "Time's Up",
                        message: score == 0 ? "Nothing marked this time. Swipe left on what you don't need."
                            : record ? "\(score.fileSize) found in 60 seconds."
                            : "\(score.fileSize) found. Your best is \(best.fileSize).",
                        marked: sprintFound.map(\.id)) {
            self.score = nil
            record = false
            start = nil
        }
    }
}

private struct NotNowButton: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View { TextButton(title: "Not Now") { dismiss() } }
}

/// A plain text button whose whole row is tappable.
private struct TextButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.headline).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }
        .padding(.horizontal, 20)
    }
}

// MARK: This or That

/// Two look-alikes, one above the other: tap the one to keep, the other is marked for deletion.
/// The winner stays on top and meets the next photo of its group.
struct DuelGame: View {
    @Environment(Library.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var duel: Duel?
    @State private var steps: [Step] = []
    @State private var verdict: Verdict?
    @State private var leaving = false
    @Environment(\.dismiss) private var dismiss
    @State private var haptic = 0
    @State private var preloader = SwipePreloader()

    private enum Verdict: Equatable { case keep(String), neither }

    private struct Step {
        let before: Duel
        let marked: [String]
        let kept: [String]
    }

    var body: some View {
        let pair = duel?.pair
        ZStack {
            Color.black.ignoresSafeArea()
            if leaving {
                LeaveGame(marked: markedHere) { leaving = false }.transition(.opacity)
            } else if let pair {
                VStack(spacing: 2) {
                    side(pair.champion, top: true)
                    side(pair.challenger, top: false)
                }
            } else if duel != nil {
                over
            } else {
                ProgressView("Finding look-alikes… \(Int((library.analysis ?? 0) * 100))%", value: library.analysis ?? 0)
                    .tint(.white).padding(40)
            }
        }
        .safeAreaInset(edge: .top) { if !leaving && (duel == nil || pair != nil) { bar } }
        .safeAreaInset(edge: .bottom) { if !leaving && pair != nil { controls } }
        .sensoryFeedback(.impact(weight: .medium), trigger: haptic)
        .task(id: library.duplicates == nil) { prepare() }
        .task(id: pair.map { [$0.champion, $0.challenger] }) {
            let ids = (pair.map { [$0.champion, $0.challenger] } ?? []) + (duel?.upcoming ?? [])
            preloader.prepare(ids.compactMap { library.assets[$0] }.filter { $0.mediaType == .image })
        }
        .animation(.easeOut(duration: 0.25), value: leaving)
        .onChange(of: cleaned) { if cleaned { dismiss() } }
        .onChange(of: library.scans) { duel?.prune { library.byID[$0] != nil } }
        .onDisappear { preloader.prepare([]) }
    }

    private func close() {
        guard verdict == nil else { return }        // the last choice is still being applied
        if markedHere.isEmpty { dismiss() } else { leaving = true }
    }

    private var cleaned: Bool { leaving && markedHere.isEmpty && library.busy == nil && library.report == nil }

    private func prepare() {
        guard duel == nil, let similar = library.lookalikes else { return }
        duel = Duel(Decks.duels(similar, open: { library.byID[$0].map(library.needsSorting) ?? false },
                                size: { library.byID[$0]?.size ?? 0 }))
    }

    private var markedHere: [String] { steps.flatMap(\.marked).filter { library.marked.contains($0) && library.byID[$0] != nil } }

    private var bar: some View {
        let freed = markedHere.compactMap { library.byID[$0] }.totalSize
        return GameBar(title: "This or That", subtitle: freed > 0 ? "\(freed.fileSize) to free" : "Tap the one to keep", close: close) {
            if let duel, !duel.groups.isEmpty {
                Text("\(min(duel.group + 1, duel.groups.count))/\(duel.groups.count)")
                    .accessibilityLabel("Group \(duel.group + 1) of \(duel.groups.count)")
            }
        }
    }

    private func side(_ id: String, top: Bool) -> some View {
        let size = library.byID[id]?.size ?? 0
        let kept = verdict == .keep(id)
        return FullBleed(asset: library.assets[id])
            .id(id)
            .overlay { if verdict != nil && !kept { Color.black.opacity(0.55) } }
            .overlay {
                if verdict != nil {
                    Image(systemName: kept ? "checkmark.circle.fill" : "trash.circle.fill")
                        .font(.system(size: 64))
                        .foregroundStyle(.white, kept ? Color.green : Color.red)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            // Facts sit by the dividing line, away from the bars.
            .overlay(alignment: top ? .bottomLeading : .topLeading) {
                Text(size.fileSize)
                    .font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.black.opacity(0.5), in: .capsule)
                    .padding(10)
            }
            .contentShape(Rectangle())
            .onTapGesture { pick(id) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(top ? "Top" : "Bottom") photo, \(size.fileSize), \(library.byID[id]?.date?.formatted() ?? "no date")")
            .accessibilityHint("Keeps this one and deletes the other")
            .accessibilityAddTraits(.isButton)
    }

    private var controls: some View {
        HStack(spacing: 2) {
            Button { undo() } label: {
                Image(systemName: "arrow.uturn.backward").font(.title3.weight(.semibold)).frame(width: 52, height: 56)
                    .contentShape(Capsule())
            }
            .disabled(steps.isEmpty)
            .accessibilityLabel("Undo")
            choice("Delete Both", .red) { deleteBoth() }
            choice("Keep Both", .green) { keepBoth() }
            choice("Skip", .primary) { skip() }
        }
        .buttonStyle(PressStyle())
        .foregroundStyle(.primary)
        .padding(6)
        .background(.black.opacity(0.5), in: .capsule)      // the colored labels stay readable over bright photos
        .glassBackground(Capsule(), interactive: true)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)        // four choices on one line
        .padding(.horizontal, 12)
        .padding(.bottom, 14)
        .disabled(verdict != nil)
    }

    private func choice(_ title: String, _ color: some ShapeStyle, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.headline).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.75)
                .padding(.horizontal, 10).frame(minHeight: 56).contentShape(Capsule())
        }
    }

    @ViewBuilder private var over: some View {
        let marked = markedHere
        if steps.isEmpty {
            GameOver(icon: "square.on.square", color: .indigo, title: "No Look-Alikes",
                     message: "Nothing left to compare. Similar photos show up here as soon as they're found.")
        } else {
            GameOver(icon: "checkmark.seal.fill", color: .indigo, title: "All Compared",
                     message: marked.isEmpty ? (steps.allSatisfy { $0.marked.isEmpty } ? "You kept everything." : "What you marked is gone.")
                        : "\(marked.count) \(marked.count == 1 ? "photo" : "photos") to delete, \(marked.compactMap { library.byID[$0] }.totalSize.fileSize).",
                     marked: marked,
                     undo: steps.last.map { $0.marked.allSatisfy { library.byID[$0] != nil } } == true ? { undo() } : nil)
        }
    }

    // MARK: Moves

    /// Shows the verdict for a moment, then the next challenger comes in.
    private func pick(_ id: String) {
        settle(.keep(id)) { before in
            var next = before
            let loser = next.keep(id)
            // The group is over: its last winner is a keeper.
            return (Step(before: before, marked: loser.map { [$0] } ?? [], kept: next.group != before.group ? [id] : []), next)
        }
    }

    private func deleteBoth() {
        settle(.neither) { before in
            var next = before
            return (Step(before: before, marked: next.deleteBoth(), kept: []), next)
        }
    }

    private func settle(_ v: Verdict, _ move: @escaping (Duel) -> (Step, Duel)) {
        guard verdict == nil, let before = duel else { return }
        haptic += 1
        withAnimation(.snappy(duration: 0.2)) { verdict = v }
        Task {
            try? await Task.sleep(for: .milliseconds(reduceMotion ? 150 : 380))
            var (step, next) = move(before)
            next.prune { library.byID[$0] != nil }      // something may have been deleted elsewhere meanwhile
            apply(step, next)
        }
    }

    private func keepBoth() {
        guard let before = duel, let pair = before.pair else { return }
        var next = before
        next.keepBoth()
        apply(Step(before: before, marked: [],
                   kept: [pair.challenger] + (next.group != before.group ? [pair.champion] : [])), next)
    }

    private func skip() {
        guard let before = duel else { return }
        var next = before
        next.skipGroup()
        apply(Step(before: before, marked: [], kept: []), next)
    }

    private func apply(_ step: Step, _ next: Duel) {
        library.marked.formUnion(step.marked)
        library.kept.formUnion(step.kept)
        steps.append(step)
        withAnimation(.easeOut(duration: 0.2)) {
            duel = next
            verdict = nil
        }
    }

    private func undo() {
        guard let step = steps.popLast() else { return }
        library.marked.subtract(step.marked)
        library.kept.subtract(step.kept)
        var before = step.before
        before.prune { library.byID[$0] != nil }
        withAnimation(.easeOut(duration: 0.2)) { duel = before }
    }
}
