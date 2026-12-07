import Foundation
import RemoteDeckCore

/// One SSH machine of the Library, as the Machine Editor's "Remote resolution" picker lists it.
struct SSHMachineChoice: Identifiable, Hashable, Sendable {
    let id: UUID
    let name: String
    let host: String
}

/// The probe the Test runs for a Mac whose remote resolution adapts.
enum ResolutionProbeState: Equatable {
    case idle
    case probing
    case finished(ResolutionProbeOutcome)
}

/// Machine Editor › "Remote resolution" (Mac (ARD) only, design 2026-12-07 › Machine Editor and data).
extension MachineEditorModel {
    /// The section shows for a Mac only.
    var showsResolutionSettings: Bool { kind == .macARD }

    /// The SSH machine at the same host as this Mac, if any (case-insensitive).
    var matchingSSHMachineID: UUID? {
        let host = trimmedHost.lowercased()
        guard !host.isEmpty else { return nil }
        return sshMachineChoices.first { $0.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == host }?.id
    }

    /// With the option on and an SSH machine chosen, the Test also probes it (nothing changes on the
    /// remote Mac): "displayplacer found, display 5120×1440", or why not.
    func startResolutionProbe(generation: Int) {
        probeTask?.cancel()
        probeTask = nil
        resolutionProbe = .idle
        guard kind == .macARD, adaptsRemoteResolution, let sshID = resolutionSSHMachineID,
              let remoteDisplay else { return }
        resolutionProbe = .probing
        probeTask = Task { [weak self] in
            let outcome = await remoteDisplay.probe(sshMachineID: sshID)
            guard let self, !Task.isCancelled, generation == self.testGeneration else { return }
            self.resolutionProbe = .finished(outcome)
            self.probeTask = nil
        }
    }
}
