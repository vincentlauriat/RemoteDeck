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
    /// `displayplacer` ran but the display is not in the mode asked.
    case refused(DisplayMode)
    /// The whole adaptation took longer than its budget (`RemoteResolutionCoordinator.adaptBudget`).
    case timedOut

    enum SSHReason: Equatable, Sendable {
        case unreachable, timedOut, authFailed, credentialsUnavailable, connectionClosed, other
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
    func remove(_ machineID: UUID)
    /// Every Mac machine with a restore due.
    var machineIDs: [UUID] { get }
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

    func remove(_ machineID: UUID) { entries[machineID] = nil }

    var machineIDs: [UUID] { entries.keys.sorted { $0.uuidString < $1.uuidString } }
}

// MARK: - Coordinator

/// Runs the adaptations and restores of every session, one remote job at a time per machine (a
/// restore at close and the adapt of a reconnect right after never overlap), and the restores due at
/// launch and at quit. `SessionManager` owns one; each `SessionModel` of a Mac uses it.
@MainActor
final class RemoteResolutionCoordinator {
    /// The whole adaptation, before the RFB connection opens (design › Where it runs).
    var adaptBudget: Duration = .seconds(20)
    /// ⌘Q waits at most this long for the restores (design › Goals).
    var quitBudget: Duration = .seconds(5)

    let adjuster: any RemoteDisplayAdjusting
    let ledger: any RemoteResolutionLedger
    /// The client viewport (`RemoteResolution+macOS.swift`: the screen's visible frame minus the
    /// session toolbar); nil changes nothing.
    private let viewport: @MainActor () -> ClientViewport?
    /// The last job queued per machine: the next one waits for it.
    private var jobs: [UUID: (token: Int, task: Task<Void, Never>)] = [:]
    private var nextToken = 0

    init(adjuster: any RemoteDisplayAdjusting, ledger: any RemoteResolutionLedger,
         viewport: @escaping @MainActor () -> ClientViewport?) {
        self.adjuster = adjuster
        self.ledger = ledger
        self.viewport = viewport
    }

    /// Adapts `target`'s display; the session waits at most `adaptBudget`, then gets
    /// `.failed(.timedOut)` and connects. The remote job itself runs to its end (its own SSH timeouts
    /// bound it) and the machine's next job waits for it, so a restore never races it.
    func adapt(_ target: SessionTarget) -> Task<AdaptOutcome, Never> {
        let adjuster = self.adjuster
        let budget = adaptBudget
        guard let viewport = viewport() else { return Task { .unchanged } }
        let job = enqueue(target.machineID) { await adjuster.adapt(machine: target, viewport: viewport) }
        return Task { await Self.within(budget, fallback: .failed(.timedOut)) { await job.value } }
    }

    /// Restores `machineID`'s display after the jobs already queued for it; no ledger entry, no SSH.
    @discardableResult
    func restore(_ machineID: UUID) -> Task<RestoreOutcome, Never> {
        let adjuster = self.adjuster
        let ledger = self.ledger
        return enqueue(machineID) {
            guard ledger.entry(for: machineID) != nil else { return .nothingToRestore }
            return await adjuster.restore(machineID: machineID)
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
            await Self.within(budget, fallback: ()) {
                for restore in restores { _ = await restore.value }
            }
        }
    }

    /// Chains `work` after the machine's previous job.
    private func enqueue<T: Sendable>(_ machineID: UUID, _ work: @escaping @MainActor () async -> T) -> Task<T, Never> {
        let previous = jobs[machineID]?.task
        nextToken += 1
        let token = nextToken
        let task = Task { @MainActor in
            await previous?.value
            return await work()
        }
        jobs[machineID] = (token, Task { @MainActor [weak self] in
            _ = await task.value
            if self?.jobs[machineID]?.token == token { self?.jobs[machineID] = nil }
        })
        return task
    }

    /// `work`, or `fallback` once `limit` passed (`work` is then cancelled).
    private static func within<T: Sendable>(_ limit: Duration, fallback: T,
                                            _ work: @escaping @MainActor () async -> T) async -> T {
        let (stream, continuation) = AsyncStream.makeStream(of: T.self)
        let worker = Task { @MainActor in continuation.yield(await work()) }
        let timer = Task {
            try? await Task.sleep(for: limit)
            continuation.yield(fallback)
        }
        var iterator = stream.makeAsyncIterator()
        let result = await iterator.next() ?? fallback
        timer.cancel()
        worker.cancel()
        continuation.finish()
        return result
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
