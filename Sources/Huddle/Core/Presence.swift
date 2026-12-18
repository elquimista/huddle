import AppKit
import Foundation
import MatrixRustSDK
import Perception

/// Whether someone is around, as their homeserver last told us.
struct PresenceInfo: Equatable {
    enum State: Equatable {
        case online
        /// Signed in but idle, or away from the app.
        case away
        case offline
    }

    var state: State
    /// When they were last active, if the server says.
    var lastActive: Date?
    var statusMessage: String?

    /// "Online", "Away", "Last seen 5 min ago". Nil when there is nothing worth saying, which is
    /// also what a server with presence switched off gives: everyone offline, with no times.
    var description: String? {
        let base: String?
        switch state {
        case .online: base = "Online"
        case .away: base = lastActive.map { "Away · last active \(Self.ago($0))" } ?? "Away"
        case .offline: base = lastActive.map { "Last seen \(Self.ago($0))" }
        }
        let status = statusMessage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch (base, status.isEmpty) {
        case (let base?, false): return "\(base) · \(status)"
        case (let base?, true): return base
        case (nil, false): return status
        case (nil, true): return nil
        }
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .named
        return formatter
    }()

    private static func ago(_ date: Date) -> String {
        let seconds = Date().timeIntervalSince(date)
        if seconds < 60 { return "just now" }
        if seconds < 7 * 24 * 3600 {
            // Words in full ("5 minutes ago"); the abbreviations come with full stops.
            return relativeFormatter.localizedString(for: date, relativeTo: Date())
        }
        return "on " + date.formatted(date: .abbreviated, time: .omitted)
    }
}

/// Keeps track of the presence of the people Huddle is showing: the other person in each
/// direct chat on screen, and more closely the one whose chat is open.
///
/// Sliding sync doesn't carry presence, so it is asked for, person by person, and only while
/// the app is in front: about every 90 seconds for the room list, every 30 for the open chat.
///
/// Only while the user shares their own, as in most messaging apps: someone who doesn't share
/// whether they're online doesn't see whether others are. Nothing is asked for then, and what was
/// known is forgotten.
/// One person's latest presence, observed on its own so updating one chat doesn't redraw every
/// other direct-chat row and kept-drawn room.
@MainActor @Perceptible
final class PresenceSlot {
    var value: PresenceInfo?
    init(_ value: PresenceInfo?) { self.value = value }
}

@MainActor @Perceptible
final class PresenceTracker {
    private(set) var people: [String: PresenceInfo] = [:]
    @PerceptionIgnored private var slots: [String: PresenceSlot] = [:]

    @PerceptionIgnored private let client: Client
    @PerceptionIgnored private var watched: Set<String> = []
    @PerceptionIgnored private var focused: String?
    @PerceptionIgnored private var fetchedAt: [String: Date] = [:]
    @PerceptionIgnored private var inFlight: Set<String> = []
    @PerceptionIgnored private var loop: Task<Void, Never>?
    @PerceptionIgnored private var observers: [NSObjectProtocol] = []
    /// Set when the server says it doesn't do presence; nothing more is asked then.
    @PerceptionIgnored private var isUnsupported = false
    @PerceptionIgnored private var isShown = OwnPresence.isSharing

    private static let listInterval: TimeInterval = DevHooks.presenceInterval ?? 90
    private static let focusedInterval: TimeInterval = DevHooks.presenceInterval ?? 30
    private static let mostAtOnce = 4

    init(client: Client) {
        self.client = client
    }

    /// One person's presence, observed for that person alone.
    func info(for user: String) -> PresenceInfo? {
        if let slot = slots[user] { return slot.value }
        let slot = PresenceSlot(_people[user])
        slots[user] = slot
        return slot.value
    }

    /// The people to keep up to date, and the one to watch most closely.
    func watch(_ users: Set<String>, focus: String?) {
        let refocused = focus != focused
        watched = users.union(focus.map { [$0] } ?? [])
        focused = focus
        if refocused, let focus { fetchedAt[focus] = nil }       // the chat just opened: ask now
        poll()
    }

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.poll()
                try? await Task.sleep(seconds: min(5, DevHooks.presenceInterval ?? 5))
            }
        }
        let center = NotificationCenter.default
        observers = [
            // Coming back to the app, see who is around now rather than as of when it was left.
            center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.fetchedAt.removeAll()
                    self?.poll()
                }
            },
            center.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.sharingMayHaveChanged() }
            },
        ]
        isShown = OwnPresence.isSharing
    }

    /// Sharing turned off: everyone's status goes. Turned on: it's asked for again, now.
    private func sharingMayHaveChanged() {
        guard OwnPresence.isSharing != isShown else { return }
        isShown = OwnPresence.isSharing
        if isShown {
            fetchedAt.removeAll()
            poll()
        } else {
            people = [:]
            for slot in slots.values where slot.value != nil { slot.value = nil }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    private func poll() {
        guard !isUnsupported, isShown, NSApp.isActive || DevHooks.assumesActive else { return }
        let now = Date()
        let due = watched.filter { user in
            guard !inFlight.contains(user) else { return false }
            let interval = user == focused ? Self.focusedInterval : Self.listInterval
            return now.timeIntervalSince(fetchedAt[user] ?? .distantPast) >= interval
        }
        // The open chat first; then whoever has waited longest.
        let ordered = due.sorted { a, b in
            if a == focused { return true }
            if b == focused { return false }
            return (fetchedAt[a] ?? .distantPast) < (fetchedAt[b] ?? .distantPast)
        }
        for user in ordered.prefix(max(0, Self.mostAtOnce - inFlight.count)) { ask(about: user) }
    }

    /// Someone's presence, asked for now (their card is open), unless it was a moment ago: kept
    /// with the rest, and as they are, only while you share yours.
    func lookUp(_ user: String) {
        guard !isUnsupported, isShown, !inFlight.contains(user),
              Date().timeIntervalSince(fetchedAt[user] ?? .distantPast) > 10 else { return }
        ask(about: user)
    }

    private func ask(about user: String) {
        inFlight.insert(user)
        Task { [weak self] in
            guard let self else { return }
            let result = await self.fetch(user)
            self.inFlight.remove(user)
            self.fetchedAt[user] = Date()
            switch result {
            case .info(let info):
                if self.isShown, self.people[user] != info {
                    self.people[user] = info
                    self.slots[user]?.value = info
                }
            case .unsupported: self.isUnsupported = true
            case .failed: break
            }
        }
    }

    private enum FetchResult {
        case info(PresenceInfo)
        case unsupported
        case failed
    }

    /// `GET /presence/{userId}/status`, made directly: the SDK has no call for reading it.
    private func fetch(_ user: String) async -> FetchResult {
        guard let session = try? client.session(), let base = URL(string: session.homeserverUrl) else { return .failed }
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        guard let encoded = user.addingPercentEncoding(withAllowedCharacters: allowed),
              let url = URL(string: base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/_matrix/client/v3/presence/\(encoded)/status") else { return .failed }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 20
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode else { return .failed }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard status == 200 else {
            // Servers that don't do presence say so with one of these.
            let code = body["errcode"] as? String
            return status == 403 && code == "M_FORBIDDEN" || code == "M_UNRECOGNIZED" ? .unsupported : .failed
        }
        let state: PresenceInfo.State
        switch body["presence"] as? String {
        case "online": state = (body["currently_active"] as? Bool) == false ? .away : .online
        case "unavailable": state = .away
        default: state = .offline
        }
        let ago = (body["last_active_ago"] as? NSNumber)?.doubleValue
        // To the minute, as it is shown: worked out from "how long ago", it shifts by however
        // long each answer took, so it would never come out the same twice, and every check
        // would count as a change and redraw what shows it.
        let lastActive = ago.map { Date().addingTimeInterval(-$0 / 1000) }
            .map { Date(timeIntervalSince1970: ($0.timeIntervalSince1970 / 60).rounded() * 60) }
        return .info(PresenceInfo(state: state, lastActive: lastActive, statusMessage: body["status_msg"] as? String))
    }
}

/// Tells the server whether this account is around: online while Huddle is in front, away a
/// couple of minutes after it isn't (or while the user has set themself away), and nothing at
/// all if the user has chosen not to share it.
///
/// Told again every 20 seconds while Huddle runs. Synapse holds a device's presence only while
/// it hears from the device: a sync, or a presence update. Sliding sync, which Huddle uses, isn't
/// counted, so it took Huddle to be offline half a minute after its last update, online or away
/// (away was never seen at all). Told again, unchanged, it goes no further than the server: those
/// it's shared with hear of a repeated "online" once a minute at most, of "away" not again. Once
/// Huddle quits, the server stops hearing, and after half a minute it's offline.
@MainActor
final class OwnPresence {
    static let sharingKey = "sharesPresence"

    private let client: Client
    private var observers: [NSObjectProtocol] = []
    private var awayTask: Task<Void, Never>?
    /// What the server was last told, told again every so often (`heartbeat`).
    private var current: PresenceState?
    private var heartbeat: Task<Void, Never>?
    /// The last update on its way: each waits for the one before, so one told again can't land
    /// after a change.
    private var sending: Task<Void, Never>?
    /// Status message last read from the server on a state transition, reused across `.online`
    /// heartbeats so each 20s tick does one `PUT` rather than `GET` + `PUT`.
    private let cachedStatusMessage = Locked<String?>(nil)
    /// Within Synapse's half a minute (SYNC_ONLINE_TIMEOUT), its timers being coarse.
    private static let heartbeatInterval: TimeInterval = 20
    /// Away as the user set it (AccountSession.isAway): told the server whatever else happens.
    var isAway = false {
        didSet { if isAway != oldValue, !observers.isEmpty { update() } }
    }

    init(client: Client) {
        self.client = client
    }

    static var isSharing: Bool {
        UserDefaults.standard.object(forKey: sharingKey) as? Bool ?? true
    }

    func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.update() }
            },
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.update() }
            },
            center.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.sharingMayHaveChanged() }
            },
        ]
        lastSharing = Self.isSharing
        update()
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        awayTask?.cancel()
        heartbeat?.cancel()
        current = nil
    }

    private var lastSharing = true

    private func sharingMayHaveChanged() {
        guard Self.isSharing != lastSharing else { return }
        lastSharing = Self.isSharing
        update()
    }

    private func update() {
        awayTask?.cancel()
        guard Self.isSharing else { return set(.offline) }
        if isAway {
            set(.unavailable)
        } else if NSApp.isActive || DevHooks.assumesActive {
            set(.online)
        } else {
            // Not straight away: switching to another app for a moment isn't being away.
            awayTask = Task { [weak self] in
                try? await Task.sleep(seconds: 120)
                guard !Task.isCancelled else { return }
                self?.set(.unavailable)
            }
        }
    }

    /// Tells the SDK, which sends it with every sync from now on, and the server straight away,
    /// then again every so often while `.online` (not `.offline` or `.unavailable`, which need no
    /// background HTTP heartbeats while Huddle is inactive).
    private func set(_ state: PresenceState) {
        current = state
        send(state, toSDK: true)
        heartbeat?.cancel()
        heartbeat = nil
        guard state == .online else { return }
        heartbeat = Task { [weak self] in
            while true {
                try? await Task.sleep(seconds: DevHooks.presenceHeartbeat ?? Self.heartbeatInterval)
                guard !Task.isCancelled, let self, self.current == state else { return }
                self.send(state, toSDK: false)
            }
        }
    }

    /// The SDK's own "straight away" would also wipe any status message set elsewhere (it has no
    /// way to pass one), so the server is told here instead, keeping the message as it is.
    private func send(_ state: PresenceState, toSDK: Bool) {
        let client = client
        let previous = sending
        let cachedStatusMessage = cachedStatusMessage
        sending = Task.detached {
            await previous?.value
            if toSDK { try? await client.setPresence(presence: state, immediate: false) }
            if DevHooks.logsPresence {
                print("DEV_PRESENCE \(Self.wireName(state))\(toSDK ? "" : " again")")
                fflush(stdout)
            }
            guard let session = try? client.session(), let base = URL(string: session.homeserverUrl) else { return }
            var allowed = CharacterSet.urlPathAllowed
            allowed.remove(charactersIn: "/?#")
            guard let user = session.userId.addingPercentEncoding(withAllowedCharacters: allowed),
                  let url = URL(string: base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/_matrix/client/v3/presence/\(user)/status") else { return }
            func request(_ method: String, _ body: [String: Any]? = nil) -> URLRequest {
                var request = URLRequest(url: url)
                request.httpMethod = method
                request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
                request.timeoutInterval = 20
                if let body {
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.httpBody = try? JSONSerialization.data(withJSONObject: body)
                }
                return request
            }
            var body: [String: Any] = ["presence": Self.wireName(state)]
            if toSDK {
                if let (data, _) = try? await URLSession.shared.data(for: request("GET")),
                   let current = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                    let message = current["status_msg"] as? String
                    cachedStatusMessage.value = message
                    if let message { body["status_msg"] = message }
                }
            } else if let message = cachedStatusMessage.value {
                body["status_msg"] = message
            }
            _ = try? await URLSession.shared.data(for: request("PUT", body))
        }
    }

    private nonisolated static func wireName(_ state: PresenceState) -> String {
        switch state {
        case .online: "online"
        case .unavailable: "unavailable"
        case .offline: "offline"
        }
    }
}
