import AppKit
import Observation

/// When the passes that make message history searchable may run: while Huddle isn't the app in
/// front, or nobody has used it for a minute. They take the Mac's time, and they load history
/// into the SDK's event cache, which every view of a room shares; so they wait while you're
/// using Huddle, as Spotlight and Photos do their work when you aren't. New messages are
/// indexed as they arrive all the same.
@MainActor @Observable
final class IndexingSchedule {
    static let shared = IndexingSchedule()

    private(set) var isIdle = false

    /// How long Huddle has to go untouched, while in front, before indexing goes on.
    private static let quietFor: TimeInterval = 60
    /// Brief grace period after leaving the app so quick Cmd-Tab switches don't immediately
    /// start background indexing and contend with SQLCipher/Tantivy.
    private static let backgroundGrace: TimeInterval = 15

    @ObservationIgnored private var lastUse = Date.distantPast
    @ObservationIgnored private var resignedAt: Date?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var scheduledCheck: DispatchWorkItem?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var idleWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    func start() {
        guard monitor == nil else { return }
        lastUse = Date()
        // Using Huddle: typing, clicking, scrolling in it. (Only its own events reach this.)
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] event in
            self?.used(isScroll: event.type == .scrollWheel)
            return event
        }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.resignedAt = nil
                    self?.used(isScroll: false)
                }
            },
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.resignedAt = Date()
                    self?.update()
                }
            },
        ]
        update()
    }

    private func used(isScroll: Bool) {
        let now = Date()
        // Throttle high-frequency 120 Hz scroll-wheel events to 1 Hz once already active & non-idle.
        if isScroll, !isIdle, now.timeIntervalSince(lastUse) < 1 { return }
        lastUse = now
        resignedAt = nil
        update()
    }

    private func update() {
        scheduledCheck?.cancel()
        scheduledCheck = nil

        let now = Date()
        let idle: Bool
        var nextCheckIn: TimeInterval?
        if let forced = DevHooks.indexingIdle {
            idle = forced
        } else if !NSApp.isActive {
            let elapsed = resignedAt.map { now.timeIntervalSince($0) } ?? Self.backgroundGrace
            if elapsed >= Self.backgroundGrace {
                idle = true
            } else {
                idle = false
                nextCheckIn = Self.backgroundGrace - elapsed
            }
        } else {
            let elapsed = now.timeIntervalSince(lastUse)
            if elapsed >= Self.quietFor {
                idle = true
            } else {
                idle = false
                nextCheckIn = Self.quietFor - elapsed
            }
        }

        if let delay = nextCheckIn {
            let work = DispatchWorkItem { [weak self] in self?.update() }
            scheduledCheck = work
            DispatchQueue.main.asyncAfter(deadline: .now() + max(delay, 0.05), execute: work)
        }

        if idle != isIdle {
            isIdle = idle
            if idle {
                let waiters = idleWaiters
                idleWaiters.removeAll()
                for continuation in waiters.values { continuation.resume() }
            }
            if AppEnvironment.isDev {
                print("DEV_INDEXING \(idle ? "may run" : "waits: Huddle is in use")")
                fflush(stdout)
            }
        }
    }

    /// Returns once indexing may go on (at once, if it may now).
    func waitUntilIdle() async {
        while !isIdle, !Task.isCancelled {
            let id = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    if isIdle || Task.isCancelled {
                        continuation.resume()
                    } else {
                        idleWaiters[id] = continuation
                    }
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.idleWaiters.removeValue(forKey: id)?.resume()
                }
            }
        }
    }
}
