import Foundation
import RemoteDeckCore

// Adapting the remote Mac's resolution (design: docs/superpowers/specs/2026-12-07-remote-resolution-
// design.md). Platform-free: the viewport comes in as a plain value (`RemoteResolution+macOS.swift`
// reads it from the screen), the remote work goes through `RemoteDisplayAdjusting`.

/// Why the resolution was not adapted (or not restored): the session's non-blocking notice. The view
/// picks the words (`message`).
enum RemoteResolutionFailure: Error, Equatable, Sendable {
    /// The Mac names no SSH machine, or it was deleted.
    case sshMachineMissing
    /// SSH to the named machine failed.
    case sshFailed(name: String, reason: SSHReason)
    /// The SSH machine's host key is not trusted yet (or changed): never asked here.
    case hostKeyNotTrusted(name: String)
    /// No `displayplacer` on the remote Mac (exit 127).
    case notInstalled(host: String)
    /// The main display stayed asleep, or no user session (no list, no main display).
    case displayDidNotWake
    /// The display the original mode belongs to is no longer connected to the remote Mac.
    case displayMissing
    /// `displayplacer` ran but the display is not in the mode asked.
    case refused(DisplayMode)
    /// The whole adaptation took longer than its budget (`RemoteResolutionCoordinator.adaptBudget`).
    case timedOut

    enum SSHReason: Equatable, Sendable {
        case unreachable, timedOut, authFailed, credentialsUnavailable, connectionClosed, other
    }

    /// A failure that will not go away on its own (the SSH machine deleted, no `displayplacer`,
    /// credentials or host key to fix, a mode refused with SSH up, the display gone): it counts toward
    /// dropping a restore. A Mac offline, asleep or slow never does.
    var isLasting: Bool {
        switch self {
        case .sshMachineMissing, .notInstalled, .hostKeyNotTrusted, .refused, .displayMissing: true
        case .sshFailed(_, let reason): reason == .credentialsUnavailable || reason == .authFailed
        case .displayDidNotWake, .timedOut: false
        }
    }
}

/// The session's notice line, under the toolbar.
enum RemoteResolutionNotice: Equatable, Sendable {
    case notAdapted(RemoteResolutionFailure)
    /// "Restore Resolution Now" failed (the restore at close only logs).
    case notRestored(RemoteResolutionFailure)
}

enum AdaptOutcome: Equatable, Sendable {
    /// The display is now in this mode (or already was, from an earlier adaptation not restored yet).
    case adapted(DisplayMode)
    /// The current mode is already the best fit: nothing changed, nothing to restore.
    case unchanged
    case failed(RemoteResolutionFailure)
}

enum RestoreOutcome: Equatable, Sendable {
    /// Back in the original mode (or found already in it); the ledger entry is gone.
    case restored
    /// No ledger entry: nothing was changed, so nothing to restore.
    case nothingToRestore
    /// The ledger keeps the job: retried at the next launch or the next connect.
    case failed(RemoteResolutionFailure)
    /// The ledger dropped the job: it can never succeed (the display is gone, its mode list no
    /// longer has the original, or it kept failing for good: `RemoteResolutionCoordinator.shouldDrop`).
    case abandoned(RemoteResolutionFailure)
}

/// The Machine Editor's Test of the resolution option (lists the modes, changes nothing).
enum ResolutionProbeOutcome: Equatable, Sendable {
    /// `displayplacer` found; the main display's current mode.
    case found(DisplayMode)
    case failed(RemoteResolutionFailure)
}

/// The remote side: `SSHRemoteDisplayAdjuster` in the app, `FakeRemoteDisplayAdjuster` in the hosted
/// tests and every `-LibraryDemo` mode.
@MainActor
protocol RemoteDisplayAdjusting: AnyObject {
    /// Wakes the remote display, picks the mode for `viewport`, records the original mode in the
    /// ledger (unless an entry is already there) and applies the pick.
    func adapt(machine: SessionTarget, viewport: ClientViewport) async -> AdaptOutcome
    /// Puts the display back in the mode the ledger holds for `machineID`, then forgets it.
    func restore(machineID: UUID) async -> RestoreOutcome
    /// The Machine Editor's Test: finds `displayplacer` and reads the main display, nothing more.
    func probe(sshMachineID: UUID) async -> ResolutionProbeOutcome
    /// The remote Mac an SSH machine reaches (`host:port`, host lowercased): the jobs of every Library
    /// entry on that Mac run one at a time. Nil: no such SSH machine.
    func endpoint(sshMachineID: UUID) -> String?
}

// MARK: - Ledger

/// The original mode of a Mac whose display RemoteDeck changed, until it is put back.
struct RemoteResolutionLedgerEntry: Codable, Equatable, Sendable {
    var original: DisplayMode
    /// The display's persistent id (checked: `DisplayPlacerList.isValidScreenID`).
    var screenID: String
    /// The SSH machine that changed it: the restore uses it whatever the Mac machine became since
    /// (option turned off, another SSH machine chosen, machine deleted).
    var sshMachineID: UUID
    /// Where that SSH machine reached the remote Mac when the entry was written (`host` lowercased):
    /// the jobs of that Mac run one at a time (`endpoint`).
    var sshHost: String
    var sshPort: Int
    /// Restores that failed for a lasting reason so far, and when the first of them did
    /// (`RemoteResolutionCoordinator.shouldDrop`).
    var failures = 0
    var firstFailureAt: Date?

    init(original: DisplayMode, screenID: String, sshMachineID: UUID, sshHost: String, sshPort: Int, failures: Int = 0) {
        self.original = original
        self.screenID = screenID
        self.sshMachineID = sshMachineID
        self.sshHost = sshHost.lowercased()
        self.sshPort = sshPort
        self.failures = failures
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        original = try container.decode(DisplayMode.self, forKey: .original)
        screenID = try container.decode(String.self, forKey: .screenID)
        sshMachineID = try container.decode(UUID.self, forKey: .sshMachineID)
        sshHost = try container.decode(String.self, forKey: .sshHost)
        sshPort = try container.decode(Int.self, forKey: .sshPort)
        failures = try container.decodeIfPresent(Int.self, forKey: .failures) ?? 0
        firstFailureAt = try container.decodeIfPresent(Date.self, forKey: .firstFailureAt)
    }

    /// The remote Mac (`RemoteDisplayAdjusting.endpoint`).
    var endpoint: String { "\(sshHost):\(sshPort)" }
}

/// The original modes not restored yet, per Mac machine, on this Mac only (never synced). Written
/// before the apply and kept if already there, so an automatic reconnect or a crash never takes a
/// lowered mode for the original; removed only once the display is back in it.
@MainActor
protocol RemoteResolutionLedger: AnyObject {
    func entry(for machineID: UUID) -> RemoteResolutionLedgerEntry?
    /// Records `entry` unless one is already there; returns the entry kept.
    @discardableResult
    func record(_ entry: RemoteResolutionLedgerEntry, for machineID: UUID) -> RemoteResolutionLedgerEntry
    /// Replaces the entry (the failure count).
    func update(_ entry: RemoteResolutionLedgerEntry, for machineID: UUID)
    func remove(_ machineID: UUID)
    /// Every Mac machine with a restore due.
    var machineIDs: [UUID] { get }
}

extension RemoteResolutionLedger {
    /// Another Mac machine's entry for the display `screenID` (two Library entries, one Mac, maybe by
    /// two host names). A persistent screen id is a UUID: it names one physical display.
    func entry(forDisplay screenID: String, excluding machineID: UUID) -> (machineID: UUID, entry: RemoteResolutionLedgerEntry)? {
        for id in machineIDs where id != machineID {
            if let entry = entry(for: id), entry.screenID == screenID { return (id, entry) }
        }
        return nil
    }

    /// Before an apply: `machineID`'s own entry if any; else a copy of another entry's for the same
    /// display, whose original is the true one (that display is lowered already); else `entry`.
    @discardableResult
    func recordAdaptation(_ entry: RemoteResolutionLedgerEntry, for machineID: UUID) -> RemoteResolutionLedgerEntry {
        if let own = self.entry(for: machineID) { return own }
        var recorded = entry
        if let other = self.entry(forDisplay: entry.screenID, excluding: machineID) {
            recorded.original = other.entry.original
        }
        return record(recorded, for: machineID)
    }
}

/// `remoteResolutionOriginal.<Machine.id>` = the entry as JSON, in UserDefaults.
@MainActor
final class UserDefaultsRemoteResolutionLedger: RemoteResolutionLedger {
    static let keyPrefix = "remoteResolutionOriginal."
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    static func key(_ machineID: UUID) -> String { keyPrefix + machineID.uuidString }

    func entry(for machineID: UUID) -> RemoteResolutionLedgerEntry? {
        defaults.data(forKey: Self.key(machineID)).flatMap { try? JSONDecoder().decode(RemoteResolutionLedgerEntry.self, from: $0) }
    }

    @discardableResult
    func record(_ entry: RemoteResolutionLedgerEntry, for machineID: UUID) -> RemoteResolutionLedgerEntry {
        if let existing = self.entry(for: machineID) { return existing }
        if let data = try? JSONEncoder().encode(entry) { defaults.set(data, forKey: Self.key(machineID)) }
        return entry
    }

    func update(_ entry: RemoteResolutionLedgerEntry, for machineID: UUID) {
        if let data = try? JSONEncoder().encode(entry) { defaults.set(data, forKey: Self.key(machineID)) }
    }

    func remove(_ machineID: UUID) {
        defaults.removeObject(forKey: Self.key(machineID))
    }

    var machineIDs: [UUID] {
        defaults.dictionaryRepresentation().keys
            .filter { $0.hasPrefix(Self.keyPrefix) }
            .compactMap { UUID(uuidString: String($0.dropFirst(Self.keyPrefix.count))) }
            .filter { entry(for: $0) != nil }
            .sorted { $0.uuidString < $1.uuidString }
    }
}

/// The hosted tests and every demo mode: nothing is written to the user's defaults.
@MainActor
final class InMemoryRemoteResolutionLedger: RemoteResolutionLedger {
    private(set) var entries: [UUID: RemoteResolutionLedgerEntry] = [:]

    init(entries: [UUID: RemoteResolutionLedgerEntry] = [:]) {
        self.entries = entries
    }

    func entry(for machineID: UUID) -> RemoteResolutionLedgerEntry? { entries[machineID] }

    @discardableResult
    func record(_ entry: RemoteResolutionLedgerEntry, for machineID: UUID) -> RemoteResolutionLedgerEntry {
        if let existing = entries[machineID] { return existing }
        entries[machineID] = entry
        return entry
    }

    func update(_ entry: RemoteResolutionLedgerEntry, for machineID: UUID) { entries[machineID] = entry }

    func remove(_ machineID: UUID) { entries[machineID] = nil }

    var machineIDs: [UUID] { entries.keys.sorted { $0.uuidString < $1.uuidString } }
}

// MARK: - Coordinator

/// An adaptation as a session sees it: `wait`, what the attempt waits for (nil if the attempt was
/// cancelled: sleep, close); `job`, the remote work itself, which always runs to its end.
struct ResolutionAdaptation {
    let wait: Task<AdaptOutcome?, Never>
    let job: Task<AdaptOutcome, Never>
}

/// One session window's claim on a lowered display, taken when an adaptation of that window succeeds
/// and given back by `release` at its close. Per window, not per machine: a window closed and
/// reopened at once on the same machine never loses the new window's claim to the old one's release.
struct ResolutionHold: Hashable, Sendable {
    let id = UUID()
    let machineID: UUID
}

/// Runs the adaptations and restores of every session, one remote job at a time per remote Mac (a
/// restore at close and the adapt of a reconnect right after never overlap, nor the jobs of two
/// Library entries for the same Mac), and the restores due at launch and at quit. `SessionManager`
/// owns one; each `SessionModel` of a Mac uses it.
@MainActor
final class RemoteResolutionCoordinator {
    /// The adaptation, from the moment its job starts (not while it waits behind the Mac's previous
    /// job), before the RFB connection opens (design › Where it runs).
    var adaptBudget: Duration = .seconds(20)
    /// ⌘Q waits at most this long for the restores (design › Goals).
    var quitBudget: Duration = .seconds(5)
    /// A restore is dropped once it failed this many times for a lasting reason
    /// (`RemoteResolutionFailure.isLasting`) and the first of them is `dropAfter` old: an SSH machine
    /// gone for good, `displayplacer` uninstalled, a display never plugged back would otherwise cost
    /// an SSH attempt at every launch and the quit budget at every ⌘Q. A Mac offline, however long,
    /// never loses its original.
    static let maxRestoreFailures = 5
    static let dropAfter: TimeInterval = 7 * 24 * 3600
    /// The date of a failure (a fixed one in the tests).
    var now: @MainActor () -> Date = { Date() }

    let adjuster: any RemoteDisplayAdjusting
    let ledger: any RemoteResolutionLedger
    /// The client viewport (`RemoteResolution+macOS.swift`: the screen's visible frame minus the
    /// session toolbar); nil changes nothing.
    private let viewport: @MainActor () -> ClientViewport?
    /// The last job queued per remote Mac (`endpoint`): the next one waits for it.
    private var jobs: [String: (token: Int, task: Task<Void, Never>)] = [:]
    private var nextToken = 0
    /// The queue each machine's last adaptation used: its restore follows it there.
    private var queues: [UUID: String] = [:]
    /// The open sessions that hold an adaptation (their display lowered for that window).
    private(set) var holds: Set<ResolutionHold> = []

    init(adjuster: any RemoteDisplayAdjusting, ledger: any RemoteResolutionLedger,
         viewport: @escaping @MainActor () -> ClientViewport?) {
        self.adjuster = adjuster
        self.ledger = ledger
        self.viewport = viewport
    }

    /// Adapts `target`'s display. The session waits at most `adaptBudget` from the moment the job
    /// starts, then gets `.failed(.timedOut)` and connects; the job itself runs to its end (its own
    /// SSH timeouts bound it), and the Mac's next job waits for it, so a restore never races it.
    func adapt(_ target: SessionTarget, hold: ResolutionHold? = nil) -> ResolutionAdaptation {
        guard let viewport = viewport() else {
            return ResolutionAdaptation(wait: Task { .unchanged }, job: Task { .unchanged })
        }
        let adjuster = self.adjuster
        let budget = adaptBudget
        let machineID = target.machineID
        let hold = hold ?? ResolutionHold(machineID: machineID)
        let queue = target.resolutionSSHMachineID.flatMap { adjuster.endpoint(sshMachineID: $0) } ?? machineID.uuidString
        queues[machineID] = queue
        let (started, startedContinuation) = AsyncStream.makeStream(of: Void.self)
        let job = enqueue(queue) { [weak self] in
            startedContinuation.finish()
            let outcome = await adjuster.adapt(machine: target, viewport: viewport)
            if case .adapted = outcome { self?.holds.insert(hold) }
            return outcome
        }
        let wait = Task { () -> AdaptOutcome? in
            for await _ in started {}   // ends when the job starts, or at once if this wait is cancelled
            if Task.isCancelled { return nil }
            return await Self.within(budget, fallback: .failed(.timedOut)) { await job.value }
        }
        return ResolutionAdaptation(wait: wait, job: job)
    }

    /// Restores `machineID`'s display after the jobs already queued for that Mac (Restore Now, launch,
    /// quit); no ledger entry, no SSH.
    @discardableResult
    func restore(_ machineID: UUID) -> Task<RestoreOutcome, Never> {
        enqueue(queue(for: machineID)) { [weak self] in
            await self?.runRestore(machineID, releasing: nil) ?? .nothingToRestore
        }
    }

    /// A session window closed (`SessionModel.beginClose`, queued at once so a window reopened right
    /// after queues its adapt behind it): `hold` is given back and the display goes back, unless
    /// another open session still holds it. Another window of the same machine keeps the entry as it
    /// is; another Library entry for the same display keeps its own entry (same original), and this one
    /// is dropped: the last window to close restores.
    @discardableResult
    func release(_ hold: ResolutionHold) -> Task<RestoreOutcome, Never> {
        enqueue(queue(for: hold.machineID)) { [weak self] in
            await self?.runRestore(hold.machineID, releasing: hold) ?? .nothingToRestore
        }
    }

    /// A restore is due for this machine (a ledger entry).
    func hasPendingRestore(_ machineID: UUID) -> Bool {
        ledger.entry(for: machineID) != nil
    }

    /// At launch: every machine left in the ledger and not in `openMachineIDs`, once each.
    func retryPendingRestores(excluding openMachineIDs: Set<UUID>) {
        for id in ledger.machineIDs where !openMachineIDs.contains(id) {
            restore(id)
        }
    }

    /// ⌘Q: every restore due, in parallel; the task ends when they all ended or after `quitBudget`.
    /// Nil when nothing is due (quit at once).
    func restoreAllBeforeQuit() -> Task<Void, Never>? {
        let ids = ledger.machineIDs
        guard !ids.isEmpty else { return nil }
        let restores = ids.map { restore($0) }
        let budget = quitBudget
        return Task {
            _ = await Self.within(budget, fallback: ()) {
                for restore in restores { _ = await restore.value }
            }
        }
    }

    private func runRestore(_ machineID: UUID, releasing hold: ResolutionHold?) async -> RestoreOutcome {
        if let hold { holds.remove(hold) }
        guard let entry = ledger.entry(for: machineID) else { return .nothingToRestore }
        if hold != nil {
            // Another window of this machine holds it: its entry, untouched.
            if holds.contains(where: { $0.machineID == machineID }) { return .nothingToRestore }
            // Another Library entry holds the same display: its entry has the same original.
            if holds.contains(where: { ledger.entry(for: $0.machineID)?.screenID == entry.screenID }) {
                ledger.remove(machineID)
                return .nothingToRestore
            }
        }
        let outcome = await adjuster.restore(machineID: machineID)
        guard case .failed(let failure) = outcome, failure.isLasting, var kept = ledger.entry(for: machineID) else {
            return outcome
        }
        let now = self.now()
        kept.failures += 1
        kept.firstFailureAt = kept.firstFailureAt ?? now
        if kept.failures >= Self.maxRestoreFailures, let first = kept.firstFailureAt,
           now.timeIntervalSince(first) >= Self.dropAfter {
            ledger.remove(machineID)
            return .abandoned(failure)
        }
        ledger.update(kept, for: machineID)
        return outcome
    }

    /// The queue of `machineID`'s jobs: its last adaptation's, else its ledger entry's Mac.
    private func queue(for machineID: UUID) -> String {
        queues[machineID] ?? ledger.entry(for: machineID)?.endpoint ?? machineID.uuidString
    }

    /// Chains `work` after the queue's previous job.
    private func enqueue<T: Sendable>(_ queue: String, _ work: @escaping @MainActor () async -> T) -> Task<T, Never> {
        let previous = jobs[queue]?.task
        nextToken += 1
        let token = nextToken
        let task = Task { @MainActor in
            await previous?.value
            return await work()
        }
        jobs[queue] = (token, Task { @MainActor [weak self] in
            _ = await task.value
            if self?.jobs[queue]?.token == token { self?.jobs[queue] = nil }
        })
        return task
    }

    /// `work`, `fallback` once `limit` passed, or nil if the caller was cancelled first (`work` is
    /// then cancelled; a cancellation is never taken for a timeout).
    private static func within<T: Sendable>(_ limit: Duration, fallback: T,
                                            _ work: @escaping @MainActor () async -> T) async -> T? {
        let (stream, continuation) = AsyncStream.makeStream(of: T.self)
        let worker = Task { @MainActor in continuation.yield(await work()) }
        let timer = Task {
            try? await Task.sleep(for: limit)
            if !Task.isCancelled { continuation.yield(fallback) }
        }
        var iterator = stream.makeAsyncIterator()
        let result = await iterator.next()
        timer.cancel()
        worker.cancel()
        continuation.finish()
        return Task.isCancelled ? nil : result
    }
}

// MARK: - Messages

extension RemoteResolutionFailure {
    /// The reason, after "Resolution not adapted: " (design › Errors shown).
    func detail(_ t: (String) -> String) -> String {
        func fill(_ key: String, _ value: String) -> String {
            t(key).replacingOccurrences(of: "%@", with: value)
        }
        switch self {
        case .sshMachineMissing: return t("resolution_err_ssh_missing")
        case .sshFailed(let name, let reason): return fill("resolution_err_ssh_failed", name) + " (\(t(reason.key)))"
        case .hostKeyNotTrusted(let name): return fill("resolution_err_host_key", name)
        case .notInstalled(let host): return fill("resolution_err_not_installed", host)
        case .displayDidNotWake: return t("resolution_err_no_wake")
        case .displayMissing: return t("resolution_err_display_missing")
        case .refused(let mode): return fill("resolution_err_refused", mode.sizeText)
        case .timedOut: return t("resolution_err_timeout")
        }
    }
}

extension RemoteResolutionFailure.SSHReason {
    var key: String {
        switch self {
        case .unreachable: "resolution_reason_unreachable"
        case .timedOut: "resolution_reason_timed_out"
        case .authFailed: "resolution_reason_auth"
        case .credentialsUnavailable: "resolution_reason_credentials"
        case .connectionClosed: "resolution_reason_closed"
        case .other: "resolution_reason_other"
        }
    }
}

extension RemoteResolutionNotice {
    func message(_ t: (String) -> String) -> String {
        switch self {
        case .notAdapted(let failure): t("resolution_not_adapted").replacingOccurrences(of: "%@", with: failure.detail(t))
        case .notRestored(let failure): t("resolution_not_restored").replacingOccurrences(of: "%@", with: failure.detail(t))
        }
    }
}
