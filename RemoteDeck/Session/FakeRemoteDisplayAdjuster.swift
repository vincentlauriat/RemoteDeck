import Foundation
import RemoteDeckCore

/// A scripted `RemoteDisplayAdjusting` for the hosted tests and every `-LibraryDemo` mode: never a
/// socket. It keeps the ledger as the real adjuster does (an entry recorded before an adaptation
/// that changes the mode, kept if already there; removed by a restore that succeeds).
@MainActor
final class FakeRemoteDisplayAdjuster: RemoteDisplayAdjusting {
    enum Call: Equatable {
        case adapt(UUID, ClientViewport)
        case restore(UUID)
        case probe(UUID)
    }

    /// The original mode the fake "finds" on the remote display (minim6's).
    static let original = DisplayMode(width: 5120, height: 1440, hz: 60, colorDepth: 8, scaling: false)
    nonisolated static let screenID = "B72ACBFC-539A-4DE8-882B-F78E90E27160"

    var adaptOutcome: AdaptOutcome = .adapted(DisplayMode(width: 1280, height: 800, hz: 60, colorDepth: 8))
    var restoreOutcome: RestoreOutcome = .restored
    var probeOutcome: ResolutionProbeOutcome = .found(FakeRemoteDisplayAdjuster.original)
    /// Per machine, in place of `adaptOutcome` (the demo: one Mac adapts, another fails).
    var adaptOutcomeFor: (@MainActor (SessionTarget) -> AdaptOutcome)?
    /// How long each call takes (the demo shows "Adapting the resolution…" for a moment).
    var delay: Duration = .zero
    /// When true, `adapt` waits for `releaseAdapt()` (a test checks what happens meanwhile).
    var holdsAdapt = false
    private(set) var calls: [Call] = []
    let ledger: any RemoteResolutionLedger
    private var held: [CheckedContinuation<Void, Never>] = []

    init(ledger: any RemoteResolutionLedger = InMemoryRemoteResolutionLedger()) {
        self.ledger = ledger
    }

    var adaptCount: Int { calls.filter { if case .adapt = $0 { true } else { false } }.count }
    var restoreCount: Int { calls.filter { if case .restore = $0 { true } else { false } }.count }

    func releaseAdapt() {
        holdsAdapt = false
        let waiting = held
        held = []
        waiting.forEach { $0.resume() }
    }

    func adapt(machine: SessionTarget, viewport: ClientViewport) async -> AdaptOutcome {
        calls.append(.adapt(machine.machineID, viewport))
        if holdsAdapt { await withCheckedContinuation { held.append($0) } }
        if delay > .zero { try? await Task.sleep(for: delay) }
        guard let sshID = machine.resolutionSSHMachineID else { return .failed(.sshMachineMissing) }
        let outcome = adaptOutcomeFor?(machine) ?? adaptOutcome
        if case .adapted = outcome { ledger.recordAdaptation(entry(sshMachineID: sshID), for: machine.machineID) }
        return outcome
    }

    func restore(machineID: UUID) async -> RestoreOutcome {
        calls.append(.restore(machineID))
        if delay > .zero { try? await Task.sleep(for: delay) }
        guard ledger.entry(for: machineID) != nil else { return .nothingToRestore }
        switch restoreOutcome {
        case .restored, .abandoned: ledger.remove(machineID)
        case .nothingToRestore, .failed: break
        }
        return restoreOutcome
    }

    /// The remote Mac of each SSH machine; by default one Mac per SSH machine.
    var endpoints: [UUID: String] = [:]

    func endpoint(sshMachineID: UUID) -> String? {
        endpoints[sshMachineID] ?? "fake-\(sshMachineID.uuidString.lowercased()):22"
    }

    /// The entry the real adjuster would write for `sshMachineID`'s Mac (original `original`).
    func entry(sshMachineID: UUID, original: DisplayMode = FakeRemoteDisplayAdjuster.original) -> RemoteResolutionLedgerEntry {
        let endpoint = endpoint(sshMachineID: sshMachineID) ?? ""
        let host = endpoint.split(separator: ":").first.map(String.init) ?? ""
        return RemoteResolutionLedgerEntry(original: original, screenID: Self.screenID, sshMachineID: sshMachineID,
                                           sshHost: host, sshPort: 22)
    }

    func probe(sshMachineID: UUID) async -> ResolutionProbeOutcome {
        calls.append(.probe(sshMachineID))
        return probeOutcome
    }
}
