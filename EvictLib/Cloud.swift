import Foundation
import Network
import Observation
import os
import Photos

/// Whether iCloud originals can be fetched. Everything else in EvictLib works offline.
@Observable
final class Connection: @unchecked Sendable {
    static let shared = Connection()

    /// For views, changed on the main thread.
    private(set) var online = true

    private struct State { var path = true; var metered = false; var stalledUntil = Date.distantPast }
    @ObservationIgnored private let state = OSAllocatedUnfairLock(initialState: State())
    @ObservationIgnored private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let online = path.status == .satisfied
            state.withLock { $0 = State(path: online, metered: path.isExpensive || path.isConstrained) }
            trace("network: \(online ? "online" : "offline")")
            Task { @MainActor in self.online = online }
        }
        monitor.start(queue: DispatchQueue(label: "com.vassilidev.evictlib.network"))
    }

    /// Readable from any thread. False too for a minute after a download went silent: Wi-Fi without internet
    /// (planes, hotels) looks connected, and each item would otherwise wait for its own timeout.
    static var isOnline: Bool { shared.state.withLock { $0.path && $0.stalledUntil < .now } }

    /// Good enough to download ahead of what is on screen: not cellular, a hotspot or Low Data Mode.
    static var isGenerous: Bool { isOnline && shared.state.withLock { !$0.metered } }

    static func stalled() { shared.state.withLock { $0.stalledUntil = .now.addingTimeInterval(60) } }
}

enum Cloud {
    /// Its own queue: a busy shared pool would delay the timeouts.
    private static let watchdog = DispatchQueue(label: "com.vassilidev.evictlib.watchdog", qos: .userInitiated)

    /// Runs one cancellable PhotoKit request. `start` gets a progress and a finish callback, and returns how to cancel.
    /// With a `stall` delay, the request fails as offline when nothing arrives for that long.
    static func request<T>(stall: TimeInterval? = nil,
                           _ start: (_ progress: @escaping (Double) -> Void,
                                     _ finish: @escaping (Result<T, Error>) -> Void) -> () -> Void) async throws -> T {
        let job = Job<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                job.begin(c)
                job.cancellable(start({ job.moved($0) }, { job.end($0) }))
                if let stall { job.watch(stall) }
            }
        } onCancel: { job.end(.failure(CancellationError()), cancelling: true) }
    }

    /// The error of a request that could only succeed with a connection.
    static func needsNetwork(_ error: Error) -> Bool {
        if case Transformer.Failure.offline = error { return true }
        let e = error as NSError
        if e.domain == PHPhotosErrorDomain,
           [PHPhotosError.networkAccessRequired.rawValue, PHPhotosError.networkError.rawValue].contains(e.code) { return true }
        if ["CKErrorDomain", "CloudPhotoLibraryErrorDomain"].contains(e.domain) { return true }
        if e.domain == NSURLErrorDomain { return e.code != NSURLErrorCancelled }
        return (e.userInfo[NSUnderlyingErrorKey] as? Error).map(needsNetwork) ?? false
    }

    private final class Job<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Error>?
        private var early: Result<T, Error>?        // ended before the continuation existed
        private var done = false, cancelled = false
        private var cancel: (() -> Void)?
        private var silence: TimeInterval = 0       // counted in ticks: time spent suspended in background is no stall
        private var complete = false                // fully downloaded: what follows is local work

        func begin(_ c: CheckedContinuation<T, Error>) {
            lock.lock()
            let result = early
            if result == nil { continuation = c }
            lock.unlock()
            if let result { c.resume(with: result) }
        }

        func cancellable(_ cancel: @escaping () -> Void) {
            lock.lock()
            let late = cancelled
            if !done { self.cancel = cancel }
            lock.unlock()
            if late { cancel() }
        }

        func moved(_ p: Double) {
            lock.lock()
            silence = 0
            if p >= 1 { complete = true }
            lock.unlock()
        }

        func end(_ result: Result<T, Error>, cancelling: Bool = false) {
            lock.lock()
            guard !done else { lock.unlock(); return }
            done = true
            cancelled = cancelling
            let c = continuation, stop = cancel
            if c == nil { early = result }
            continuation = nil
            cancel = nil
            lock.unlock()
            c?.resume(with: result)
            if cancelling { stop?() }
        }

        func watch(_ stall: TimeInterval) {
            let tick = min(stall, 2)
            Cloud.watchdog.asyncAfter(deadline: .now() + tick) { [self] in
                lock.lock()
                silence += tick
                let over = done || complete, silent = silence >= stall
                lock.unlock()
                if over { return }
                if silent {
                    trace("network: a download went silent")
                    Connection.stalled()
                    end(.failure(Transformer.Failure.offline), cancelling: true)
                } else { watch(stall) }
            }
        }
    }
}
