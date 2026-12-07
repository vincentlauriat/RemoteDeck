#if DEBUG
import Foundation
import RemoteDeckCore

/// `-LibraryDemo resolution`: "Mac mini" and "Build server" adapt their remote resolution through the
/// SSH machine "Mac mini (SSH)", both connected at launch. "Mac mini" shows "Adapting the
/// resolution…" for a second, then the test pattern and the "1280×800" toolbar badge (its menu has
/// "Restore Resolution Now"); "Build server" connects at its current resolution with the notice
/// "displayplacer is not installed". The adjuster is `FakeRemoteDisplayAdjuster`, as in every demo
/// mode: never SSH, never the user's defaults.
extension LibraryDemo {
    static var showsResolution: Bool { mode == "resolution" }
    static let resolutionMachineNames = ["Mac mini", "Build server"]
    static let resolutionSSHMachineName = "Mac mini (SSH)"

    /// The SSH machine the Macs name, and the option turned on for both.
    static func seedResolution(_ machines: inout [Machine]) {
        let ssh = Machine(name: resolutionSSHMachineName, kind: .ssh, host: "mini.local", port: 22, username: "vincent",
                          sshAuthMethod: .keyInSSHFolder, sshKeyFileName: "id_ed25519")
        machines.append(ssh)
        for machine in machines where resolutionMachineNames.contains(machine.name) {
            machine.adaptsRemoteResolution = true
            machine.resolutionSSHMachineID = ssh.id
        }
    }

    /// Every demo mode's adjuster: "Build server" fails, the other Macs adapt to 1280×800.
    @MainActor
    static func resolutionAdjuster(ledger: any RemoteResolutionLedger) -> FakeRemoteDisplayAdjuster {
        let adjuster = FakeRemoteDisplayAdjuster(ledger: ledger)
        adjuster.delay = .seconds(1)
        adjuster.adaptOutcomeFor = { target in
            target.name == "Build server"
                ? .failed(.notInstalled(host: target.host))
                : .adapted(DisplayMode(width: 1280, height: 800, hz: 60, colorDepth: 8))
        }
        return adjuster
    }
}
#endif
